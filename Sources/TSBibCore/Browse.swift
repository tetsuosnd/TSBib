import Foundation

/// One line of the item list.
public struct ItemRow: Identifiable, Hashable, Sendable {
    public var id: String
    public var type: String
    public var title: String
    public var authors: String
    public var year: Int
    public var venue: String
    public var dateAdded: String
    public var hasFile: Bool
}

public struct CollectionNode: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var count: Int
    public var children: [CollectionNode]?
}

/// A page on which the query occurs.
public struct PageMatch: Hashable, Sendable {
    public var path: String
    public var page: Int          // 1-based
    public var recognized: Bool
}

extension Index {
    public func rows() throws -> [ItemRow] {
        var authors: [String: [String]] = [:]
        _ = try db.query("""
            SELECT itemID, last, first FROM creators WHERE role NOT IN ('translator','editor','seriesEditor')
              OR itemID NOT IN (SELECT itemID FROM creators WHERE role NOT IN ('translator','editor','seriesEditor'))
            ORDER BY itemID, position
            """) { authors[$0.text(0)!, default: []].append(Creator(role: "", first: $0.text(2), last: $0.text(1)!).shortName) }
        return try db.query("""
            SELECT id, type, title, year, venue, dateAdded,
              EXISTS(SELECT 1 FROM attachments a WHERE a.itemID=items.id AND a.kind='file') FROM items
            """) {
            ItemRow(id: $0.text(0)!, type: $0.text(1)!, title: SearchText.plainTitle($0.text(2) ?? "（題名なし）"),
                    authors: Self.short(authors[$0.text(0)!] ?? []), year: $0.int(3) ?? 0, venue: $0.text(4) ?? "",
                    dateAdded: $0.text(5)!, hasFile: $0.int(6) == 1)
        }
    }

    static func short(_ names: [String]) -> String {
        names.count > 3 ? names[0] + " ほか" : names.joined(separator: ", ")
    }

    public func members() throws -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        _ = try db.query("SELECT collectionID, itemID FROM collectionItems") { out[$0.text(0)!, default: []].insert($0.text(1)!) }
        return out
    }

    public func collectionTree() throws -> [CollectionNode] {
        let all = try db.query("""
            SELECT id, name, parent, (SELECT count(*) FROM collectionItems WHERE collectionID=collections.id) FROM collections
            """) { (id: $0.text(0)!, name: $0.text(1)!, parent: $0.text(2), count: $0.int(3)!) }
        let ids = Set(all.map(\.id))
        func level(_ parent: String?) -> [CollectionNode] {
            all.filter { ($0.parent.flatMap { ids.contains($0) ? $0 : nil }) == parent }
                .map { c in
                    let children = level(c.id)
                    return CollectionNode(id: c.id, name: c.name, count: c.count, children: children.isEmpty ? nil : children)
                }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return level(nil)
    }
}


extension Searcher {
    /// All pages of the given files on which any of the query's words occur, in reading order.
    public func pages(paths: [String], query: Query) throws -> [PageMatch] {
        let terms = query.terms.filter { !$0.excluded && $0.scope == .anywhere }
            .compactMap { SearchText.matchExpression($0.text, prefix: $0.prefix) }
        guard !terms.isEmpty else { return [] }
        var out: [PageMatch] = []
        var seen = Set<Int>()      // identical copies of a PDF share one docID
        for path in paths {
            guard let doc = try fullText.query("SELECT docID FROM files WHERE path=?", [.text(path)], { $0.int(0)! }).first
            else { continue }
            guard seen.insert(doc).inserted else { continue }
            let lo = doc << FullText.pageBits
            out += try fullText.query("""
                SELECT rowid, EXISTS(SELECT 1 FROM ocr WHERE ocr.id=pages.rowid AND chars>0) FROM pages
                WHERE pages MATCH ? AND rowid BETWEEN ? AND ? ORDER BY rowid
                """, [.text(terms.joined(separator: " OR ")), .int(lo), .int(lo | (1 << FullText.pageBits - 1))]) {
                PageMatch(path: path, page: $0.int(0)! - lo + 1, recognized: $0.int(1) == 1)
            }
        }
        return out
    }
}

extension SearchText {
    /// Title without the HTML markup Zotero allows (<i>, <sub>, …).
    public static func plainTitle(_ s: String) -> String {
        s.replacingOccurrences(of: #"</?(i|b|sub|sup|span|sc)\b[^>]*>"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Note HTML as readable text, keeping paragraphs.
    public static func readableNote(_ html: String) -> String {
        let lines = html.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)<br\s*/?>|</(p|div|li|h[1-6]|tr|blockquote)>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        return plainText(html: lines).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Finds `term` in text as PDFKit returns it: with line breaks, hyphenation and ligatures.
    public static func highlightPattern(_ term: Query.Term) -> NSRegularExpression? {
        guard matchExpression(term.text, prefix: term.prefix) != nil else { return nil }
        var pattern = "", word: [Character] = []
        let text = Array(clean(term.text))
        func flush(last: Bool) {
            guard !word.isEmpty else { return }
            // The index matches English words by stem; drop the usual endings and allow any other.
            var stem = String(word).lowercased()
            let isWord = stem.allSatisfy { $0.isLetter }
            if isWord, !(last && term.prefix) {
                for ending in ["ations", "ation", "ies", "ing", "ed", "es", "ion", "ions", "s", "y", "e"]
                where stem.hasSuffix(ending) && stem.count - ending.count >= 4 {
                    stem.removeLast(ending.count)
                    break
                }
            }
            pattern += "\\b"
            var i = stem.startIndex
            while i < stem.endIndex {
                let rest = stem[i...]
                if i != stem.startIndex { pattern += "(?:-\\s+)?" }
                if let (plain, ligature) = [("ffi", "ﬃ"), ("ffl", "ﬄ"), ("ff", "ﬀ"), ("fi", "ﬁ"), ("fl", "ﬂ")]
                    .first(where: { rest.hasPrefix($0.0) }) {
                    pattern += "(?:\(plain)|\(ligature))"
                    i = stem.index(i, offsetBy: plain.count)
                } else {
                    pattern += NSRegularExpression.escapedPattern(for: String(stem[i]))
                    i = stem.index(after: i)
                }
            }
            pattern += isWord || term.prefix ? "\\w*" : "\\b"
            word = []
        }
        for (n, c) in text.enumerated() {
            if c.unicodeScalars.allSatisfy(isCJK) {
                flush(last: false)
                pattern += (pattern.isEmpty ? "" : "\\s*") + NSRegularExpression.escapedPattern(for: String(c))
            } else if c.isLetter || c.isNumber {
                word.append(c)
                if n == text.count - 1 { flush(last: true) }
            } else {
                flush(last: n == text.count - 1)
                if !pattern.isEmpty, n < text.count - 1, !pattern.hasSuffix("[\\W_]*") { pattern += "[\\W_]*" }
            }
        }
        flush(last: true)
        return try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }
}

extension Index {
    /// Records for which INSPIRE has a journal reference that they lack.
    public func publicationUpdates() throws -> Set<String> {
        Set(try db.query("SELECT id FROM items WHERE publicationUpdate=1") { $0.text(0)! })
    }
}
