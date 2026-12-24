import Foundation

/// TSBib's own decisions about one record: `local/items/<id>.json`. Never touched by an import.
public struct Overlay: Codable, Equatable, Sendable {
    public var id: String
    /// This record is a duplicate of that one and is shown as part of it.
    public var mergedInto: String?
    /// Records the user has declared to be different works.
    public var distinctFrom: [String]?
    /// Field values that replace Zotero's; an empty one clears the field.
    public var fields: [String: String]?
    public var type: String?
    public var creators: [Creator]?
    /// Files added in TSBib.
    public var files: [Attachment]?
    /// Attachments from Zotero that are not shown any more; the files themselves are left alone.
    public var removedFiles: [String]?
    /// Attachment id -> attachment with the same content. Not shown while both belong to one record.
    public var identicalTo: [String: String]?
    /// Attachment from Zotero -> its copy in the `papers` folder, as `<year>/<name>`.
    public var organized: [String: String]?
    /// Show the record's own bibliographic data, not INSPIRE's.
    public var ownData: Bool?
    /// INSPIRE's number of the paper this is, chosen by the user; the record's identifiers do not count then.
    public var inspire: Int?
    /// The record came as an erratum, without the paper itself: show the paper's data.
    public var describesPaper: Bool?
    /// Collection id, or tag, -> whether the record has it, where that differs from its own data.
    public var collectionChanges: [String: Bool]?
    public var tagChanges: [String: Bool]?
    /// Notes added in TSBib, and changed ones in place of the original with the same id.
    public var notes: [Note]?
    public var removedNotes: [String]?
    /// Not in the library any more, together with the records merged into it.
    public var deleted: Bool?
    /// Attachment id -> what the file is.
    public var labels: [String: String]?
    /// Attachment to open first.
    public var mainFile: String?

    public init(id: String) { self.id = id }
    var isEmpty: Bool { self == Overlay(id: id) }
}

/// What doi.org and INSPIRE say about one record: `remote/items/<id>.json`. Can be fetched again.
public struct Remote: Codable, Equatable, Sendable {
    public var id: String
    /// Identifiers the lookup was made with; when they change, the record is looked up again.
    public var query: String
    /// Full DOI, with short DOIs resolved.
    public var doi: String?
    public var recid: Int?
    public var texkey: String?
    public var arxiv: String?
    public var journal: Journal?
    public var bibtex: String?
    /// Bibliographic data shown instead of the record's own.
    public var record: Record?

    public struct Journal: Codable, Equatable, Sendable {
        public var title: String
        public var volume, issue, pages: String?
        public var year: Int?
        public var doi: String?
        public var text: String {
            [title, volume, year.map { "(\($0))" }, pages].compactMap { $0 }.joined(separator: " ")
        }
    }
}

/// A record as shown to the user: Zotero's data, the user's changes and merged duplicates combined.
public struct Entry: Sendable {
    public var item: Item
    public var remote: Remote?
    /// Ids of the duplicates folded into this record.
    public var merged: [String]
    /// The user changed bibliographic data of this record.
    public var edited = false
    /// Attachment or note id -> record it belongs to (this one or a merged one).
    public var owners: [String: String] = [:]
    /// Files that are not shown: removed in TSBib, or identical to one that is.
    public var removedFiles: [Attachment] = []
    /// The bibliographic data are INSPIRE's.
    public var fromInspire = false
    /// INSPIRE's paper was chosen by the user.
    public var chosen: Int?
    /// Title and journal before INSPIRE's were taken over; still found by a search.
    public var former: [String: String] = [:]

    public var doi: String? { remote?.doi ?? item.doi }
    public var arxivID: String? { item.arxivID ?? remote?.arxiv }

    /// INSPIRE knows a journal reference and the record does not have one yet.
    public var publicationUpdate: Remote.Journal? {
        guard let j = remote?.journal, ["journalArticle", "preprint", "manuscript"].contains(item.type),
              (item.fields["volume"] ?? "").isEmpty else { return nil }
        let venue = (item.fields["publicationTitle"] ?? "").lowercased()
        return venue.isEmpty || venue.contains("arxiv") || item.type == "preprint" ? j : nil
    }
}

extension LibraryStore {
    var overlaysURL: URL { url.appending(path: "local/items") }
    /// Files added in TSBib before there was a `papers` folder: `<attachment id>/<file name>`.
    public var filesURL: URL { url.appending(path: "files") }
    var removedFilesURL: URL { url.appending(path: "files-removed") }
    var remotesURL: URL { url.appending(path: "remote/items") }

    public func overlay(_ id: String) throws -> Overlay { try read(overlaysURL, id) ?? Overlay(id: id) }
    public func remote(_ id: String) throws -> Remote? { try read(remotesURL, id) }

    private func read<T: Decodable>(_ dir: URL, _ id: String) throws -> T? {
        let file = dir.appending(path: id + ".json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: file))
    }

    func save(_ o: Overlay) throws {
        let file = overlaysURL.appending(path: o.id + ".json")
        if o.isEmpty { if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }
        else { try Self.encode(o).write(to: file, options: .atomic) }
    }

    func save(_ r: Remote) throws {
        try Self.encode(r).write(to: remotesURL.appending(path: r.id + ".json"), options: .atomic)
    }

    public func loadOverlays() throws -> Loaded<Overlay> { try load(overlaysURL, id: \.id) }
    public func loadRemotes() throws -> Loaded<Remote> { try load(remotesURL, id: \.id) }

    /// All records with every layer applied; with `deleted`, those deleted in TSBib instead.
    public func loadEntries(deleted: Bool = false) throws -> (entries: [Entry], strayFiles: [String]) {
        let items = try loadAllItems(), overlays = try loadOverlays(), remotes = try loadRemotes()
        let byID = Dictionary(uniqueKeysWithValues: items.records.map { ($0.id, $0) })
        let overlay = Dictionary(uniqueKeysWithValues: overlays.records.map { ($0.id, $0) })
        let remote = Dictionary(uniqueKeysWithValues: remotes.records.map { ($0.id, $0) })
        /// Follows merges to the record that is shown; broken links and loops leave a record on its own.
        func primary(of id: String) -> String {
            var current = id, seen: Set<String> = [id]
            while let next = overlay[current]?.mergedInto, byID[next] != nil {
                guard seen.insert(next).inserted else { return id }
                current = next
            }
            return current
        }
        var members: [String: [String]] = [:]
        for i in items.records {
            let p = primary(of: i.id)
            if p != i.id { members[p, default: []].append(i.id) }
        }
        let folded = Set(members.values.joined())
        let entries = items.records.filter { !folded.contains($0.id) && (overlay[$0.id]?.deleted == true) == deleted }.map { i in
            let merged = (members[i.id] ?? []).sorted()
            return Self.combine(([i] + merged.map { byID[$0]! }).map { ($0, overlay[$0.id], remote[$0.id]) })
        }
        return (entries, items.strayFiles + overlays.strayFiles + remotes.strayFiles)
    }

    public func entry(_ id: String, merged: [String], ignoringEdits: Bool = false) throws -> Entry {
        try Self.combine(([id] + merged).map { n in
            var o = try overlay(n)
            if ignoringEdits, n == id { o.takeEdits(from: Overlay(id: n)) }
            return (try item(n), o, try remote(n))
        })
    }

    /// The record with the user's changes. Cleared fields are removed, except `arXiv`, whose empty
    /// value says that a number found elsewhere in the record is wrong.
    static func edited(_ item: Item, _ overlay: Overlay?) -> Item {
        guard let overlay, overlay.hasEdits else { return item }
        var i = item
        let changes = overlay.fields ?? [:]
        i.fields.merge(changes) { $1 }
        for (key, value) in changes where value.isEmpty && key != "arXiv" { i.fields[key] = nil }
        if let date = changes["date"] { i.sortDate = Dates.sortable(date) }
        i.type = overlay.type ?? i.type
        i.creators = overlay.creators ?? i.creators
        return i
    }

    /// The record's files, including those added in TSBib, with their labels.
    static func files(_ item: Item, _ overlay: Overlay?) -> [Attachment] {
        (item.attachments + (overlay?.files ?? [])).map { a in
            var a = a
            a.label = overlay?.labels?[a.id]
            if let p = overlay?.organized?[a.id] {
                a.original = .init(root: a.root, path: a.path)
                a.root = FileRoot.organized
                a.path = p
            }
            return a
        }
    }

    static func signature(_ i: Item) -> String { "\(i.doi ?? "-") \(i.arxivID ?? "-")" }

    /// What was looked up, if it still belongs to the record now that identifiers may have been edited.
    static func applicable(_ remote: Remote?, _ item: Item, _ overlay: Overlay?) -> Remote? {
        guard var r = remote else { return nil }
        if let n = overlay?.inspire { return r.recid == n && r.query == Remote.chosenQuery(n) ? r : nil }
        let e = edited(item, overlay), arxivEdited = overlay?.fields?["arXiv"] != nil
        if r.query != signature(e) {
            // Taking over the DOI of the published version does not make it a different paper.
            guard r.query == signature(item), let d = e.doi, d == r.journal?.doi?.lowercased(),
                  !arxivEdited || e.arxivID == item.arxivID else { return nil }
            r.doi = d
        }
        if arxivEdited { r.arxiv = e.arxivID }
        return r
    }

    /// The first record wins; the others fill gaps and contribute files, notes, tags and collections.
    static func combine(_ parts: [(item: Item, overlay: Overlay?, remote: Remote?)]) -> Entry {
        let first = parts[0]
        var i = first.item
        first.overlay?.applyCuration(to: &i)
        i.notes = first.overlay?.applyNotes(to: i.notes) ?? i.notes
        var owners: [String: String] = [:]
        for n in i.notes { owners[n.id] = i.id }
        for part in parts.dropFirst() {
            var other = edited(part.item, part.overlay)
            part.overlay?.applyCuration(to: &other)
            other.notes = part.overlay?.applyNotes(to: other.notes) ?? other.notes
            for n in other.notes { owners[n.id] = other.id }
            i.fields.merge(other.fields.filter { !$0.value.isEmpty }) { mine, theirs in mine.isEmpty ? theirs : mine }
            i.sortDate = i.sortDate ?? other.sortDate
            if i.creators.isEmpty { i.creators = other.creators }
            i.notes += other.notes
            i.tags += other.tags.filter { t in !i.tags.contains { $0.name == t.name } }
            i.collections = Array(Set(i.collections + other.collections)).sorted()
        }
        // Again, for what the merged records have brought in.
        first.overlay?.applyCuration(to: &i)
        var remote = applicable(first.remote, first.item, first.overlay)
        let identifiersEdited = first.overlay?.fields?["DOI"] != nil || first.overlay?.fields?["arXiv"] != nil
        if remote?.recid == nil, !identifiersEdited, first.overlay?.inspire == nil {
            let others = parts.dropFirst().compactMap { applicable($0.remote, $0.item, $0.overlay) }
            remote = others.first { $0.recid != nil } ?? remote ?? others.first
        }
        let record = first.overlay?.ownData == true ? nil : remote?.record
        var former: [String: String] = [:]
        if let record {
            let own = i.fields
            i = record.applied(to: i)
            if record.whole != true { for k in ["title", "publicationTitle"] where own[k] != i.fields[k] { former[k] = own[k] } }
        }
        i = edited(i, first.overlay)
        if record != nil, let d = i.doi, d.hasPrefix("10.") { remote?.doi = d }
        var removed: [Attachment] = []
        let present = Set(parts.flatMap { files($0.item, $0.overlay) }.map(\.id))
        i.attachments = parts.flatMap { p in
            let f = files(p.item, p.overlay), gone = Set(p.overlay?.removedFiles ?? []).union((p.overlay?.identicalTo ?? [:]).filter { present.contains($0.value) }.keys)
            for a in f { owners[a.id] = p.item.id }
            removed += f.filter { gone.contains($0.id) }
            return f.filter { !gone.contains($0.id) }
        }
        if let main = first.overlay?.mainFile, let n = i.attachments.firstIndex(where: { $0.id == main }) {
            i.attachments.insert(i.attachments.remove(at: n), at: 0)
        }
        return Entry(item: i, remote: remote, merged: parts.dropFirst().map(\.item.id), edited: first.overlay?.hasEdits ?? false, owners: owners, removedFiles: removed,
                     fromInspire: record != nil, chosen: first.overlay?.inspire, former: former)
    }
}
