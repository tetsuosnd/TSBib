import Foundation

public struct Query: Equatable, Sendable {
    public struct Term: Equatable, Sendable {
        public enum Scope: Sendable { case anywhere, author, title }
        public var text: String
        public var scope: Scope = .anywhere
        public var prefix = false
        public var excluded = false
    }
    public var terms: [Term] = []
    public var years: ClosedRange<Int>?

    /// `words "a phrase" pre* -without author:name title:word year:2010-2015`
    public init(_ input: String) throws {
        var rest = Substring(input.replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\""))
        while true {
            rest = rest.drop { $0.isWhitespace }
            guard !rest.isEmpty else { break }
            var t = Term(text: "")
            if rest.hasPrefix("-") { t.excluded = true; rest = rest.dropFirst() }
            var isYear = false
            for (key, scope) in [("author:", Term.Scope.author), ("title:", .title)] where rest.lowercased().hasPrefix(key) {
                t.scope = scope
                rest = rest.dropFirst(key.count)
            }
            if t.scope == .anywhere, rest.lowercased().hasPrefix("year:") { isYear = true; rest = rest.dropFirst(5) }
            if rest.hasPrefix("\"") {
                rest = rest.dropFirst()
                t.text = String(rest.prefix { $0 != "\"" })
                rest = rest.dropFirst(t.text.count).dropFirst()
            } else {
                t.text = String(rest.prefix { !$0.isWhitespace && $0 != "\"" })
                rest = rest.dropFirst(t.text.count)
            }
            if rest.hasPrefix("*") { t.prefix = true; rest = rest.dropFirst() }
            if t.text.hasSuffix("*") { t.prefix = true; t.text.removeLast() }
            if isYear {
                let ends = t.text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
                let lo = ends[0].isEmpty ? 0 : Int(ends[0]), hi = ends.last!.isEmpty ? 9999 : Int(ends.last!)
                guard ends.count <= 2, !t.excluded, let lo, let hi, lo <= hi, t.text != "", t.text != "-" else {
                    throw TSBibError("年の指定が読めません: year:\(t.text)（例: year:2012、year:2010-2015、year:2020-）")
                }
                years = lo...hi
            } else if SearchText.matchExpression(t.text, prefix: t.prefix) != nil {
                terms.append(t)
            }
        }
        guard terms.contains(where: { !$0.excluded }) || (years != nil && terms.isEmpty) else {
            throw TSBibError("検索語がありません")
        }
    }
}

public struct SearchHit: Sendable {
    public var itemID: String
    public var title: String
    public var authors: [String]
    public var year: Int?
    public var score: Double
    /// Best matching page (1-based) of a PDF, if the text matched.
    public var page: Int?
    public var path: String?
    public var snippet: String?
    /// The page text comes from OCR and may contain misread characters.
    public var recognized = false
    /// Other records of the same work (same DOI or same PDF content).
    public var duplicates: [String]
}

public struct Searcher {
    let index: SQLiteDB
    let fullText: SQLiteDB

    public init(index: Index, fullText: FullText) {
        self.index = index.db
        self.fullText = fullText.db
    }

    private struct Match { var score: Double; var row: Int? }

    /// A record matches if every term occurs somewhere in it: bibliographic data, notes, or any page.
    public func search(_ query: Query) throws -> [SearchHit] {
        var docItems: [Int: Set<String>] = [:]
        let paths = Dictionary(grouping: try index.query(
            "SELECT textKey, itemID FROM attachments WHERE textKey IS NOT NULL") { ($0.text(0)!, $0.text(1)!) },
            by: \.0)
        var itemDocs: [String: Set<Int>] = [:]
        _ = try fullText.query("SELECT path, docID FROM files") { r in
            for (_, item) in paths[r.text(0)!] ?? [] {
                docItems[r.int(1)!, default: []].insert(item)
                itemDocs[item, default: []].insert(r.int(1)!)
            }
        }

        var result: [String: Match]?
        for term in query.terms.sorted(by: { !$0.excluded && $1.excluded }) {
            let found = try matches(term, docItems)
            if term.excluded {
                result = result?.filter { found[$0.key] == nil }
            } else if let r = result {
                result = r.reduce(into: [:]) { out, e in
                    guard let f = found[e.key] else { return }
                    let betterPage = e.value.row == nil || (f.row != nil && f.score > e.value.score)
                    out[e.key] = Match(score: e.value.score + f.score, row: betterPage ? f.row : e.value.row)
                }
            } else {
                result = found
            }
        }

        var hits: [SearchHit] = []
        var groups: [String: Int] = [:]
        let info = Dictionary(uniqueKeysWithValues: try index.query("SELECT id,title,year,doi FROM items") {
            ($0.text(0)!, (title: $0.text(1) ?? "（題名なし）", year: $0.int(2), doi: $0.text(3)))
        })
        let matched = result ?? info.mapValues { Match(score: Double($0.year ?? 0), row: nil) }
        for (id, m) in matched.sorted(by: { ($0.value.score, $1.key) > ($1.value.score, $0.key) }) {
            guard let i = info[id] else { continue }
            if let years = query.years, !(i.year.map(years.contains) ?? false) { continue }
            let keys = (i.doi.map { ["doi:" + $0] } ?? []) + (itemDocs[id] ?? []).map { "doc:\($0)" }
            if let g = keys.lazy.compactMap({ groups[$0] }).first {
                hits[g].duplicates.append(id)
                for k in keys where groups[k] == nil { groups[k] = g }
                continue
            }
            for k in keys { groups[k] = hits.count }
            hits.append(SearchHit(itemID: id, title: i.title, authors: [], year: i.year, score: m.score,
                                  page: m.row.map { $0 & (1 << FullText.pageBits - 1) + 1 },
                                  path: nil, snippet: m.row.map(String.init), duplicates: []))
        }
        return hits
    }

    /// Fills in authors, file and excerpt; separate from `search` so only shown hits pay for it.
    public func detail(_ hit: SearchHit, query: Query) throws -> SearchHit {
        var h = hit
        h.authors = try index.query("SELECT last, first FROM creators WHERE itemID=? ORDER BY position", [.text(h.itemID)]) {
            Creator(role: "", first: $0.text(1), last: $0.text(0)!).shortName
        }
        guard let row = h.snippet.flatMap(Int.init) else { h.snippet = nil; return h }
        let own = Set(try index.query("SELECT textKey FROM attachments WHERE itemID=? AND textKey IS NOT NULL",
                                      [.text(h.itemID)]) { $0.text(0)! })
        h.path = try fullText.query("SELECT path FROM files WHERE docID=? ORDER BY path",
                                    [.int(row >> FullText.pageBits)]) { $0.text(0)! }.first(where: own.contains)
        let text = try fullText.query("SELECT text FROM pageText WHERE id=?", [.int(row)]) { $0.text(0)! }.first ?? ""
        let alternative = try fullText.query("SELECT alternative FROM ocr WHERE id=? AND chars>0", [.int(row)]) { $0.text(0)! }.first
        h.recognized = alternative != nil
        let needles = query.terms.filter { !$0.excluded && $0.scope == .anywhere }.map { SearchText.clean($0.text) }
        func hasNeedle(_ t: String) -> Bool { needles.contains { t.range(of: $0, options: .caseInsensitive) != nil } }
        let source = alternative.flatMap { !hasNeedle(text) && hasNeedle($0) ? $0 : nil } ?? text
        h.snippet = SearchText.snippet(source, needles: needles)
        return h
    }

    private func matches(_ term: Query.Term, _ docItems: [Int: Set<String>]) throws -> [String: Match] {
        guard let e = SearchText.matchExpression(term.text, prefix: term.prefix) else { return [:] }
        var out: [String: Match] = [:]
        let scoped = switch term.scope {
        case .anywhere: e
        case .author: "creators : " + e
        case .title: "title : " + e
        }
        // bm25 is negative, smaller is better. Weights: title, creators, abstract, venue, tags, notes, identifiers.
        _ = try index.query("""
            SELECT m.id, bm25(meta, 10, 8, 4, 2, 5, 2, 10) FROM meta JOIN metaRows m ON m.n=meta.rowid WHERE meta MATCH ?
            """, [.text(scoped)]) { out[$0.text(0)!] = Match(score: -$0.double(1), row: nil) }
        guard term.scope == .anywhere else { return out }
        var base: [String: Double] = [:]      // metadata score of records that also match in a page
        _ = try fullText.query("SELECT rowid, bm25(pages) FROM pages WHERE pages MATCH ?", [.text(e)]) { r in
            let row = r.int(0)!, score = -r.double(1)
            for item in docItems[row >> FullText.pageBits] ?? [] {
                if let m = out[item] {
                    // Metadata hits add to the page score; between pages, keep the best one.
                    if m.row == nil { out[item] = Match(score: m.score + score, row: row); base[item] = m.score }
                    else if score + (base[item] ?? 0) > m.score { out[item] = Match(score: score + (base[item] ?? 0), row: row) }
                } else {
                    out[item] = Match(score: score, row: row)
                }
            }
        }
        return out
    }
}
