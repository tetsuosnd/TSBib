import Foundation

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public enum Evidence: Int, CaseIterable, Comparable, Sendable {
        case inspire, doi, arxiv, file, title, erratum
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .inspire: "INSPIRE で同じ文献"
            case .doi: "同じ DOI"
            case .arxiv: "同じ arXiv 番号"
            case .file: "同じ PDF"
            case .title: "題名・著者・年が一致"
            case .erratum: "正誤表"
            }
        }
    }
    /// Suggested record to keep first.
    public var ids: [String]
    public var evidence: [Evidence]
    /// Same identifier for all members and the same title: safe to merge without looking.
    public var certain: Bool
    public var title: String
    public var id: String { ids.sorted().joined(separator: "+") }
}

public enum Duplicates {
    struct Candidate {
        var id, type: String
        var title: String?
        var author: String?
        var year: Int?
        var doi, arxiv: String?
        var recid: Int?
        var documents: Set<Int>
        /// How complete the record is; the best one is suggested as the one to keep.
        var quality: Int
        var dateAdded: String
    }

    /// Letters and digits only, without markup and LaTeX commands.
    static func titleKey(_ s: String) -> String {
        let t = SearchText.plainTitle(s).replacingOccurrences(of: #"\\[A-Za-z]+"#, with: "", options: .regularExpression)
        return String(t.precomposedStringWithCompatibilityMapping.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func groups(_ items: [Candidate], distinct: Set<Set<String>>) -> [DuplicateGroup] {
        var parent = Array(items.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        let keys = items.map { titleKey($0.title ?? "") }
        var links: [(Int, DuplicateGroup.Evidence)] = []
        func link(_ evidence: DuplicateGroup.Evidence, _ key: (Int) -> [String]) {
            var buckets: [String: [Int]] = [:]
            for i in items.indices { for k in key(i) { buckets[k, default: []].append(i) } }
            for b in buckets.values where b.count > 1 {
                for (n, i) in b.enumerated() {
                    for j in b[(n + 1)...] where !distinct.contains([items[i].id, items[j].id]) {
                        parent[root(i)] = root(j)
                        links.append((i, evidence))
                    }
                }
            }
        }
        link(.inspire) { items[$0].recid.map { ["\($0)"] } ?? [] }
        link(.doi) { items[$0].doi.map { [$0] } ?? [] }
        link(.arxiv) { items[$0].arxiv.map { [$0] } ?? [] }
        link(.file) { items[$0].documents.map(String.init) }
        link(.title) { i in
            // Short titles ("Dark matter") repeat across different works.
            guard keys[i].count >= 12, let a = items[i].author, let y = items[i].year else { return [] }
            return ["\(keys[i])|\(titleKey(a))|\(y)"]
        }

        var members: [Int: [Int]] = [:]
        for i in items.indices { members[root(i), default: []].append(i) }
        var evidence: [Int: Set<DuplicateGroup.Evidence>] = [:]
        for (i, e) in links { evidence[root(i), default: []].insert(e) }
        return members.filter { $0.value.count > 1 }.map { r, m in
            let notices = Set(m.filter { Errata.isNotice(title: items[$0].title) })
            let sorted = m.sorted {
                (notices.contains($0) ? 1 : 0, -items[$0].quality, items[$0].dateAdded, items[$0].id)
                    < (notices.contains($1) ? 1 : 0, -items[$1].quality, items[$1].dateAdded, items[$1].id)
            }
            func same<T: Equatable>(_ f: (Candidate) -> T?) -> Bool {
                let first = f(items[m[0]])
                return first != nil && m.allSatisfy { f(items[$0]) == first }
            }
            let undisputed = !m.contains { i in m.contains { j in distinct.contains([items[i].id, items[j].id]) } }
            return DuplicateGroup(
                ids: sorted.map { items[$0].id }, evidence: (evidence[r] ?? []).union(notices.isEmpty ? [] : [.erratum]).sorted(),
                certain: (same(\.recid) || same(\.doi) || same(\.arxiv)) && Set(m.map { keys[$0] }).count == 1
                    && !keys[m[0]].isEmpty && undisputed,
                title: SearchText.plainTitle(items[sorted[0]].title ?? "（題名なし）"))
        }
        .sorted { ($0.certain ? 0 : 1, $0.title, $0.id) < ($1.certain ? 0 : 1, $1.title, $1.id) }
    }
}

extension Searcher {
    public func duplicates(distinct: Set<Set<String>>) throws -> [DuplicateGroup] {
        var docs: [String: Int] = [:]
        _ = try fullText.query("SELECT f.path, f.docID FROM files f JOIN docs d ON d.id=f.docID WHERE d.pages>0") { docs[$0.text(0)!] = $0.int(1)! }
        var itemDocs: [String: Set<Int>] = [:]
        _ = try index.query("SELECT itemID, textKey FROM attachments WHERE textKey IS NOT NULL") { r in
            if let d = docs[r.text(1)!] { itemDocs[r.text(0)!, default: []].insert(d) }
        }
        let candidates = try index.query("""
            SELECT id, type, title, (SELECT last FROM creators c WHERE c.itemID=items.id ORDER BY position LIMIT 1),
              year, doi, arxiv, recid, quality, dateAdded FROM items
            """) { r in
            Duplicates.Candidate(id: r.text(0)!, type: r.text(1)!, title: r.text(2), author: r.text(3), year: r.int(4),
                                 doi: r.text(5), arxiv: r.text(6), recid: r.int(7), documents: itemDocs[r.text(0)!] ?? [],
                                 quality: r.int(8)!, dateAdded: r.text(9)!)
        }
        return Duplicates.groups(candidates, distinct: distinct)
    }
}
