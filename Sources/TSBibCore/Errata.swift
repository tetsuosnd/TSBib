import Foundation

/// Errata, addenda and publisher's notes belong to the paper they are about, as in INSPIRE.
enum Errata {
    static let label = "正誤表"
    private static func matches(_ s: String, atStart: Bool) -> Bool {
        let r = s.range(of: #"(?i)\b(errat(um|a)|corrigend(um|a)|addend(um|a)|publisher.?s note|editorial note)\b"#, options: .regularExpression)
        return atStart ? r.map { s[..<$0.lowerBound].allSatisfy { !$0.isLetter } } ?? false : r != nil
    }
    static func isNotice(title: String?) -> Bool { title.map { matches(SearchText.plainTitle($0), atStart: true) } ?? false }
    /// Short, and announced at the head of the first page. A corrected version of a whole paper is longer.
    static func isNotice(firstPage: String, pages: Int) -> Bool { pages <= 10 && matches(String(firstPage.prefix(600)), atStart: false) }
}

extension Library {
    public struct ErratumGroup: Sendable {
        public var primary: String
        public var title: String
        /// Records that become part of the primary one, with their titles.
        public var joined: [(id: String, title: String)] = []
        /// Files that are recognized as an erratum.
        public var files: [String] = []
        /// No record has the paper's data, so the shown one gets them.
        public var describesPaper = false
        /// There is a file besides the erratum.
        public var hasPaperFile = false
        /// It was shown under the erratum's data so far.
        public var primaryChanged = false
        var changes: [(before: Overlay, after: Overlay)] = []
    }

    private func firstPage(_ a: Attachment, _ text: FullText) throws -> (String, Int)? {
        guard let key = a.textKey else { return nil }
        return try text.db.query("""
            SELECT p.text, d.pages FROM files f JOIN docs d ON d.id=f.docID JOIN pageText p ON p.id=(d.id<<\(FullText.pageBits)) WHERE f.path=?
            """, [.text(key)]) { ($0.text(0) ?? "", $0.int(1) ?? 0) }.first
    }

    /// Names of the files labelled in `o`, which gets the labels.
    private func label(_ item: Item, _ o: inout Overlay, _ text: FullText) throws -> [String] {
        var out: [String] = []
        for a in LibraryStore.files(item, o) where a.kind == .file && a.label == nil {
            guard let (page, pages) = try firstPage(a, text), Errata.isNotice(firstPage: page, pages: pages) else { continue }
            o.labels = (o.labels ?? [:]).merging([a.id: Errata.label]) { $1 }
            out.append(a.fileName)
        }
        return out
    }

    /// What `joinErrata` would do. Papers are recognized by their INSPIRE number.
    public func errata() throws -> [ErratumGroup] {
        let items = Dictionary(uniqueKeysWithValues: try store.loadAllItems().records.map { ($0.id, $0) })
        let overlays = Dictionary(uniqueKeysWithValues: try store.loadOverlays().records.map { ($0.id, $0) })
        let remotes = Dictionary(uniqueKeysWithValues: try store.loadRemotes().records.map { ($0.id, $0) })
        guard remotes.values.contains(where: { $0.record != nil }) else { throw TSBibError("INSPIRE の書誌がまだありません。先に「tsbib inspire」を実行してください。") }
        let text = try fullText()

        var byPaper: [Int: [Entry]] = [:]
        for e in try store.loadEntries().entries { if let n = e.remote?.recid { byPaper[n, default: []].append(e) } }
        /// Known to INSPIRE, but as something other than this record says.
        func isErratum(_ id: String) -> Bool {
            guard let r = LibraryStore.applicable(remotes[id], items[id]!, overlays[id]), r.recid != nil, overlays[id]?.ownData != true else { return false }
            return r.record == nil || overlays[id]?.describesPaper == true
        }
        func isPaper(_ id: String, _ n: Int) -> Bool {
            !isErratum(id) && LibraryStore.applicable(remotes[id], items[id]!, overlays[id])?.recid == n && remotes[id]?.record != nil
        }
        var groups: [ErratumGroup] = []
        for (n, entries) in byPaper {
            let ids = entries.flatMap { [$0.item.id] + $0.merged }
            guard ids.contains(where: isErratum) else { continue }
            func best(_ some: [Entry]) -> String? { some.max { (Index.quality($0), $1.item.id) < (Index.quality($1), $0.item.id) }?.item.id }
            let shown = Set(entries.map(\.item.id))
            let hidden = try ids.filter { !shown.contains($0) && isPaper($0, n) }.map { try store.entry($0, merged: []) }
            let paper = best(entries.filter { isPaper($0.item.id, n) }) ?? best(hidden)
            guard let primary = paper ?? best(entries) else { continue }
            let title = remotes[primary]?.record?.fields["title"] ?? items[primary]!.title ?? ""
            var g = ErratumGroup(primary: primary, title: SearchText.plainTitle(title), describesPaper: paper == nil, primaryChanged: !shown.contains(primary))
            var after: [String: Overlay] = [:]
            for id in ids {
                var o = overlays[id] ?? Overlay(id: id)
                let others = (o.distinctFrom ?? []).filter { !ids.contains($0) }
                o.distinctFrom = others.isEmpty ? nil : others
                if id == primary {
                    o.mergedInto = nil
                    if paper == nil { o.describesPaper = true }
                } else {
                    if o.mergedInto != primary, shown.contains(id) { g.joined.append((id, SearchText.plainTitle(items[id]!.title ?? ""))) }
                    o.mergedInto = primary
                }
                g.files += try label(items[id]!, &o, text)
                after[id] = o
            }
            // The paper opens first.
            let files = LibraryStore.combine(([primary] + ids.filter { $0 != primary }.sorted()).map { (items[$0]!, after[$0], remotes[$0]) }).item.attachments.filter { $0.kind == .file }
            if after[primary]!.mainFile == nil, files.first?.label == Errata.label, let first = files.first(where: { $0.label != Errata.label }) { after[primary]!.mainFile = first.id }
            g.hasPaperFile = files.contains { $0.label != Errata.label }
            g.changes = ids.compactMap { id in
                let before = overlays[id] ?? Overlay(id: id)
                return before == after[id]! ? nil : (before, after[id]!)
            }
            if !g.changes.isEmpty || (paper == nil && remotes[primary]?.record == nil) { groups.append(g) }
        }
        return groups.sorted { ($0.describesPaper ? 1 : 0, $0.title, $0.primary) < ($1.describesPaper ? 1 : 0, $1.title, $1.primary) }
    }

    private var errataUndo: URL { support.appending(path: "errata-undo.json") }
    public var canSeparateErrata: Bool { FileManager.default.fileExists(atPath: errataUndo.path) }

    /// Shows errata as part of their papers. Nothing is deleted; `separateErrata` takes it back.
    public func joinErrata(_ lookup: Lookup = Lookup()) async throws -> [ErratumGroup] {
        let groups: [ErratumGroup] = try exclusively {
            let groups = try errata()
            let old = canSeparateErrata ? try JSONDecoder().decode([Overlay].self, from: Data(contentsOf: errataUndo)) : []
            let known = Set(old.map(\.id)), changes = groups.flatMap(\.changes)
            try LibraryStore.encode(old + changes.map(\.before).filter { !known.contains($0.id) }).write(to: errataUndo, options: .atomic)
            for c in changes { try store.save(c.after) }
            _ = try rebuildIndex()
            return groups
        }
        let papers = Set(groups.filter(\.describesPaper).map(\.primary))
        if !papers.isEmpty { _ = try await adoptInspire(lookup, only: papers) { _, _ in } }
        return groups
    }

    /// Back to the state before `joinErrata`; what was changed otherwise since then stays.
    public func separateErrata() throws -> Int {
        try exclusively {
            guard canSeparateErrata else { throw TSBibError("この Mac には、元に戻すための記録がありません。") }
            let before = try JSONDecoder().decode([Overlay].self, from: Data(contentsOf: errataUndo))
            for b in before {
                var o = try store.overlay(b.id)
                o.mergedInto = b.mergedInto; o.distinctFrom = b.distinctFrom; o.mainFile = b.mainFile
                let labels = (o.labels ?? [:]).filter { $0.value != Errata.label || b.labels?[$0.key] != nil }
                o.labels = labels.isEmpty ? nil : labels
                if o.describesPaper != b.describesPaper {
                    o.describesPaper = b.describesPaper
                    if var r = try store.remote(b.id) { r.record = nil; try store.save(r) }
                }
                try store.save(o)
            }
            try FileManager.default.removeItem(at: errataUndo)
            _ = try rebuildIndex()
            return before.count
        }
    }

    /// Order for merging records the user has picked: the one to keep comes first.
    public func mergeOrder(_ ids: [String]) throws -> [String] {
        try ids.map { try entry($0) }.sorted {
            (Errata.isNotice(title: $0.item.title) ? 1 : 0, -Index.quality($0), $0.item.id) < (Errata.isNotice(title: $1.item.title) ? 1 : 0, -Index.quality($1), $1.item.id)
        }.map(\.item.id)
    }

    /// Labels the errata among the files of records that are being merged, if one of them is an erratum's.
    public func labelErrata(_ ids: [String]) throws {
        guard try ids.contains(where: { Errata.isNotice(title: try store.item($0).title) }) else { return }
        let text = try fullText()
        try exclusively {
            for id in ids {
                var o = try store.overlay(id)
                if try !label(store.item(id), &o, text).isEmpty { try store.save(o) }
            }
        }
    }
}
