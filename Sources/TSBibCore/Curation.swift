import Foundation

/// Collections, tags and notes as changed in TSBib, and records taken out of the library. Zotero's
/// layer stays as it is; what differs from it is kept in `local/`.
extension LibraryStore {
    /// Collections made or changed in TSBib. One with the id of a Zotero collection replaces it.
    var localCollectionsURL: URL { url.appending(path: "local/collections") }

    /// The collections to show.
    public func shownCollections() throws -> Loaded<Collection> {
        let base = try loadCollections(), local = try load(localCollectionsURL, id: \Collection.id)
        var byID = Dictionary(uniqueKeysWithValues: base.records.map { ($0.id, $0) })
        for c in local.records { byID[c.id] = c }
        // A collection goes with the one that contains it; a loop, possible after changes on both
        // Macs, is opened so that nothing disappears.
        func fate(_ c: Collection) -> Collection? {
            var seen: Set<String> = [c.id], at = c
            while true {
                if at.deleted == true { return nil }
                guard let p = at.parent, let next = byID[p] else { return c }
                guard seen.insert(p).inserted else {
                    var free = c
                    if p == c.id, c.id == seen.min() { free.parent = nil }
                    return free
                }
                at = next
            }
        }
        return Loaded(records: byID.values.compactMap(fate).sorted { $0.id < $1.id }, strayFiles: base.strayFiles + local.strayFiles)
    }

    /// Records deleted in TSBib, with their titles.
    public func deletedRecords() throws -> [(id: String, title: String)] {
        let flagged = try loadOverlays().records.filter { $0.deleted == true }.compactMap { o in
            (try? item(o.id)).map { LibraryStore.combine([($0, o, try? remote(o.id))]).item }
        }
        let moved = FileManager.default.fileExists(atPath: deletedItemsURL.path) ? try load(deletedItemsURL, id: \Item.id).records : []
        return (flagged + moved).map { ($0.id, SearchText.plainTitle($0.title ?? "（題名なし）")) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }
}

extension Overlay {
    /// A record's own tags, collections and notes with the changes made to them.
    func applyCuration(to i: inout Item) {
        if let c = collectionChanges { i.collections = Set(i.collections).union(c.filter(\.value).keys).subtracting(c.filter { !$0.value }.keys).sorted() }
        if let t = tagChanges {
            i.tags = i.tags.filter { t[$0.name] != false }
            for name in t.filter(\.value).keys.sorted() where !i.tags.contains(where: { $0.name == name }) { i.tags.append(Tag(name: name, automatic: false)) }
        }
    }

    func applyNotes(to notes: [Note]) -> [Note] {
        let mine = Dictionary((self.notes ?? []).map { ($0.id, $0) }) { $1 }, known = Set(notes.map(\.id)), gone = Set(removedNotes ?? [])
        return (notes.map { mine[$0.id] ?? $0 } + (self.notes ?? []).filter { !known.contains($0.id) }).filter { !gone.contains($0.id) }
    }
}

extension SearchText {
    /// A note typed as plain text, in the form notes are stored in.
    static func noteHTML(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).map { line in
            "<p>" + line.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") + "</p>"
        }.joined(separator: "\n")
    }

    /// Links, lists or emphasis, which are lost when the note is edited as plain text.
    public static func isFormatted(_ html: String) -> Bool {
        html.range(of: #"<(a|ul|ol|strong|b|em|i|u|h[1-6]|table|img|code|pre|blockquote|sub|sup|span)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

extension Library {
    // MARK: Collections

    static func collectionName(_ s: String) throws -> String {
        let name = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw TSBibError("コレクションの名前が空です") }
        return name
    }

    /// Returns the id of the new collection.
    @discardableResult
    public func createCollection(_ name: String, in parent: String? = nil, id: String = UUID().uuidString) throws -> String {
        let c = Collection(id: id, name: try Self.collectionName(name), parent: parent)
        if let parent, try !store.shownCollections().records.contains(where: { $0.id == parent }) { throw TSBibError("コレクションがありません") }
        try setCollectionChange(c, for: id)
        return id
    }

    private func change(collection id: String, _ how: (inout Collection) throws -> Void) throws {
        guard var c = try store.shownCollections().records.first(where: { $0.id == id }) else { throw TSBibError("コレクションがありません") }
        try how(&c)
        try setCollectionChange(c, for: id)
    }

    public func renameCollection(_ id: String, to name: String) throws { try change(collection: id) { $0.name = try Self.collectionName(name) } }

    public func moveCollection(_ id: String, into parent: String?) throws {
        let all = Dictionary(uniqueKeysWithValues: try store.shownCollections().records.map { ($0.id, $0) })
        var at = parent
        while let p = at {
            guard p != id else { throw TSBibError("コレクションを、その中のコレクションへは移せません") }
            guard let next = all[p] else { throw TSBibError("コレクションがありません") }
            at = next.parent
        }
        try change(collection: id) { $0.parent = parent }
    }

    /// Hides the collection and those in it. The papers stay in the library.
    public func deleteCollection(_ id: String) throws { try change(collection: id) { $0.deleted = true } }

    /// What TSBib has stored about a collection, for undoing a change with `setCollectionChange`.
    public func collectionChange(_ id: String) throws -> Collection? {
        let file = store.localCollectionsURL.appending(path: id + ".json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(Collection.self, from: Data(contentsOf: file))
    }

    public func setCollectionChange(_ c: Collection?, for id: String) throws {
        try exclusively {
            let file = store.localCollectionsURL.appending(path: id + ".json")
            if let c { try LibraryStore.encode(c).write(to: file, options: .atomic) }
            else if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: Membership and tags

    /// Stores a wish only where the record would otherwise be different. Returns the records that changed.
    private func set(_ ids: [String], _ key: String, _ on: Bool, _ changes: WritableKeyPath<Overlay, [String: Bool]?>, _ has: (Item) -> Bool) throws -> [String] {
        try exclusively {
            try ids.filter { id in
                let e = try entry(id)
                guard has(e.item) != on else { return false }
                var o = try store.overlay(id)
                o[keyPath: changes]?[key] = nil
                if o[keyPath: changes]?.isEmpty == true { o[keyPath: changes] = nil }
                let parts = try ([id] + e.merged).map { n in (try store.item(n), n == id ? o : try store.overlay(n), try store.remote(n)) }
                if has(LibraryStore.combine(parts).item) != on { o[keyPath: changes] = (o[keyPath: changes] ?? [:]).merging([key: on]) { $1 } }
                try store.save(o)
                return true
            }
        }
    }

    @discardableResult
    public func setMembership(_ ids: [String], in collection: String, _ on: Bool) throws -> [String] {
        try set(ids, collection, on, \.collectionChanges) { $0.collections.contains(collection) }
    }

    @discardableResult
    public func setTag(_ ids: [String], _ tag: String, _ on: Bool) throws -> [String] {
        let name = tag.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !name.isEmpty else { throw TSBibError("タグが空です") }
        // A tag from Zotero may be spelt in ways that typing does not give.
        let key = on ? name : tag
        return try set(ids, key, on, \.tagChanges) { $0.tags.contains { $0.name == key } }
    }

    /// Puts the tag changes back to an earlier state.
    public func restoreTags(_ earlier: [String: Bool], of id: String) throws { try edit([id]) { $0.tagChanges = earlier.isEmpty ? nil : earlier } }

    // MARK: Notes

    /// Adds a note, or with `note` changes that one. Returns its id.
    @discardableResult
    public func saveNote(_ text: String, note id: String? = nil, of record: String) throws -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TSBibError("メモが空です") }
        let e = try entry(record), now = Self.timestamp()
        var n = Note(id: id ?? UUID().uuidString, html: "", tags: [], dateAdded: now, dateModified: now)
        if let id {
            guard let old = e.item.notes.first(where: { $0.id == id }) else { throw TSBibError("メモがありません") }
            n = old
            n.dateModified = now
        }
        n.html = SearchText.noteHTML(text)
        try edit([e.owners[n.id] ?? record]) { o in o.notes = (o.notes ?? []).filter { $0.id != n.id } + [n] }
        return n.id
    }

    public func removeNote(_ id: String, of record: String) throws {
        let e = try entry(record)
        guard let owner = e.owners[id] else { throw TSBibError("メモがありません") }
        let own = try !store.item(owner).notes.contains { $0.id == id }
        try edit([owner]) { o in
            if own { o.notes = o.notes?.filter { $0.id != id } } else { o.removedNotes = Set(o.removedNotes ?? []).union([id]).sorted() }
            if o.notes?.isEmpty == true { o.notes = nil }
        }
    }

    /// Puts the notes stored in TSBib back to an earlier state.
    public func restoreNotes(_ earlier: Overlay) throws {
        try edit([earlier.id]) { $0.notes = earlier.notes; $0.removedNotes = earlier.removedNotes }
    }

    // MARK: Deleting records

    /// Takes records, with those merged into them, out of the library. Data and files stay where
    /// they are, so `restoreRecords` brings everything back.
    public func deleteRecords(_ ids: [String]) throws {
        for id in ids { _ = try store.item(id) }
        try edit(ids) { $0.deleted = true }
    }

    public func restoreRecords(_ ids: [String]) throws {
        for id in ids {
            // Where records made in TSBib went before.
            let old = store.deletedItemsURL.appending(path: id + ".json")
            if FileManager.default.fileExists(atPath: old.path) {
                try exclusively { try FileManager.default.moveItem(at: old, to: store.newItemsURL.appending(path: id + ".json")) }
            }
        }
        try edit(ids) { $0.deleted = nil }
    }
}
