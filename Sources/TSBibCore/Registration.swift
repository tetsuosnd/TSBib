import Foundation

/// Records made in TSBib: `local/new/<UUID>.json`, in the same form as Zotero's.
extension Item {
    /// Zotero's ids are eight letters and digits, ours are UUIDs.
    public var isOwn: Bool { Self.isOwn(id) }
    public static func isOwn(_ id: String) -> Bool { id.contains("-") }
}

extension LibraryStore {
    var newItemsURL: URL { url.appending(path: "local/new") }
    var deletedItemsURL: URL { url.appending(path: "local/removed") }

    /// Zotero's records and those made in TSBib.
    public func loadAllItems() throws -> Loaded<Item> {
        let a = try loadItems(), b = try load(newItemsURL, id: \.id) as Loaded<Item>
        return Loaded(records: a.records + b.records, strayFiles: a.strayFiles + b.strayFiles)
    }

    public func item(_ id: String) throws -> Item {
        let dir = Item.isOwn(id) ? newItemsURL : itemsURL
        return try JSONDecoder().decode(Item.self, from: Data(contentsOf: dir.appending(path: id + ".json")))
    }
}

extension Library {
    static func timestamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .gmt; f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: Date())
    }

    /// Makes a new record from a file, which is copied into the library. The title is the file's
    /// name until the user enters a better one.
    @discardableResult
    public func register(_ source: URL, collection: String? = nil) throws -> String {
        let id = UUID().uuidString, now = Self.timestamp(), ext = source.pathExtension.lowercased()
        let title = source.deletingPathExtension().lastPathComponent.precomposedStringWithCanonicalMapping
        let item = Item(id: id, type: ["key", "pptx", "ppt", "odp"].contains(ext) ? "presentation" : "document",
                        fields: ["title": title], sortDate: nil, creators: [], tags: [], collections: collection.map { [$0] } ?? [],
                        attachments: [], notes: [], relations: [:], dateAdded: now, dateModified: now)
        let file = store.newItemsURL.appending(path: id + ".json")
        try exclusively { try LibraryStore.encode(item).write(to: file, options: .atomic) }
        do { try addFile(source, to: id) } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return id
    }
}
