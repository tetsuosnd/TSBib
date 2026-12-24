import Foundation

/// Reads a Zotero data directory. The original database is never opened: SQLite would create
/// -wal/-shm files next to it, so we work on a private copy.
public struct ZoteroImporter {
    /// `userdata` schema versions this reader has been checked against.
    static let knownSchema = 131

    public struct Result: Sendable {
        public var items: [Item]
        public var collections: [Collection]
        public var skipped: [String: Int]
        public var warnings: [String]
    }

    public init() {}

    public func read(dataDirectory: URL) throws -> Result {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "tsbib-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        return try read(database: snapshot(dataDirectory: dataDirectory, into: tmp))
    }

    /// Copies database + WAL, retrying if Zotero wrote to either while we copied.
    func snapshot(dataDirectory: URL, into dir: URL) throws -> URL {
        let fm = FileManager.default
        let names = ["zotero.sqlite", "zotero.sqlite-wal"]
        guard fm.fileExists(atPath: dataDirectory.appending(path: names[0]).path) else {
            throw TSBibError("zotero.sqlite がありません: \(dataDirectory.path)")
        }
        func state() -> [String] {
            names.map { n in
                var s = stat()
                guard lstat(dataDirectory.appending(path: n).path, &s) == 0 else { return "-" }
                return "\(s.st_ino) \(s.st_size) \(s.st_mtimespec.tv_sec).\(s.st_mtimespec.tv_nsec)"
            }
        }
        for _ in 0..<5 {
            let before = state()
            for n in names {
                let dst = dir.appending(path: n)
                try? fm.removeItem(at: dst)
                let src = dataDirectory.appending(path: n)
                if fm.fileExists(atPath: src.path) { try fm.copyItem(at: src, to: dst) }
            }
            if state() == before {
                let copy = dir.appending(path: names[0])
                let db = try SQLiteDB(path: copy.path)
                let result = try db.query("PRAGMA quick_check") { $0.text(0) }
                if result == ["ok"] { return copy }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        throw TSBibError("Zotero が書き込み中のため、整合したコピーを取れませんでした。Zotero を終了して再実行してください。")
    }

    func read(database: URL) throws -> Result {
        let db = try SQLiteDB(path: database.path)
        var warnings: [String] = []
        let schema = try db.scalar("SELECT version FROM version WHERE schema='userdata'")
        if schema != Self.knownSchema {
            warnings.append("Zotero のデータ形式が v\(schema) です（確認済みは v\(Self.knownSchema)）。件数を確かめてください。")
        }
        let lib = try db.scalar("SELECT libraryID FROM libraries WHERE type='user'")

        struct Base { var key, type, added, modified: String }
        var base: [Int: Base] = [:]
        _ = try db.query("""
            SELECT i.itemID, i.key, t.typeName, i.dateAdded, i.dateModified
            FROM items i JOIN itemTypes t USING (itemTypeID)
            WHERE i.libraryID=? AND i.itemID NOT IN (SELECT itemID FROM deletedItems)
            """, [.int(lib)]) {
            base[$0.int(0)!] = Base(key: $0.text(1)!, type: $0.text(2)!, added: $0.text(3)!, modified: $0.text(4)!)
        }

        var skipped: [String: Int] = [:]
        skipped["ゴミ箱"] = try db.scalar("SELECT count(*) FROM deletedItems")
        skipped["グループライブラリ"] = try db.scalar("SELECT count(*) FROM items WHERE libraryID<>?", [.int(lib)])

        var fields: [Int: [String: String]] = [:]
        _ = try db.query("""
            SELECT d.itemID, f.fieldName, v.value FROM itemData d
            JOIN fieldsCombined f USING (fieldID) JOIN itemDataValues v USING (valueID)
            """) { fields[$0.int(0)!, default: [:]][$0.text(1)!] = $0.text(2) ?? "" }

        var creators: [Int: [Creator]] = [:]
        _ = try db.query("""
            SELECT ic.itemID, t.creatorType, c.firstName, c.lastName, c.fieldMode FROM itemCreators ic
            JOIN creators c USING (creatorID) JOIN creatorTypes t USING (creatorTypeID)
            ORDER BY ic.itemID, ic.orderIndex
            """) {
            let first = $0.int(4) == 1 ? nil : $0.text(2).flatMap { $0.isEmpty ? nil : $0 }
            creators[$0.int(0)!, default: []].append(Creator(role: $0.text(1)!, first: first, last: $0.text(3) ?? ""))
        }

        var tags: [Int: [Tag]] = [:]
        _ = try db.query("SELECT itemID, name, type FROM itemTags JOIN tags USING (tagID) ORDER BY itemID, name") {
            tags[$0.int(0)!, default: []].append(Tag(name: $0.text(1)!, automatic: $0.int(2) == 1))
        }

        var relations: [Int: [String: [String]]] = [:]
        _ = try db.query("""
            SELECT itemID, predicate, object FROM itemRelations JOIN relationPredicates USING (predicateID)
            ORDER BY itemID, predicate, object
            """) { row in
            let object = row.text(2)!
            // Only our own library's URIs become ids; anything else is kept as the full URI.
            let isLocal = object.contains("zotero.org/users/")
            let target = isLocal ? String(object.split(separator: "/").last!) : object
            relations[row.int(0)!, default: [:]][row.text(1)!, default: []].append(target)
        }

        let collectionRows = try db.query("""
            SELECT c.collectionID, c.key, c.collectionName, p.key FROM collections c
            LEFT JOIN collections p ON p.collectionID=c.parentCollectionID
            WHERE c.libraryID=? AND c.collectionID NOT IN (SELECT collectionID FROM deletedCollections)
            ORDER BY c.key
            """, [.int(lib)]) { ($0.int(0)!, Collection(id: $0.text(1)!, name: $0.text(2)!, parent: $0.text(3))) }
        let collectionKey = Dictionary(uniqueKeysWithValues: collectionRows.map { ($0.0, $0.1.id) })
        var membership: [Int: [String]] = [:]
        _ = try db.query("SELECT itemID, collectionID FROM collectionItems") {
            if let k = collectionKey[$0.int(1)!] { membership[$0.int(0)!, default: []].append(k) }
        }

        var annotations: [Int: [Annotation]] = [:]
        _ = try db.query("""
            SELECT itemID, parentItemID, type, text, comment, color, pageLabel, sortIndex, position
            FROM itemAnnotations ORDER BY parentItemID, sortIndex, itemID
            """) {
            guard let b = base[$0.int(0)!] else { return }
            annotations[$0.int(1)!, default: []].append(Annotation(
                id: b.key, type: $0.int(2)!, text: $0.text(3), comment: $0.text(4), color: $0.text(5),
                pageLabel: $0.text(6), sortIndex: $0.text(7)!, position: $0.text(8)!))
        }

        // Attachments carry an itemNotes row of their own; real notes are items of type "note".
        var noteText: [Int: (parent: Int?, html: String)] = [:]
        _ = try db.query("SELECT itemID, parentItemID, note FROM itemNotes") {
            noteText[$0.int(0)!] = ($0.int(1), $0.text(2) ?? "")
        }

        // Children whose parent is absent (trashed) are skipped with it. Items with no parent at
        // all become records of their own so that nothing disappears silently.
        var children: [Int: [Attachment]] = [:], notes: [Int: [Note]] = [:]
        var standalone: [Item] = []
        func item(_ id: Int, _ b: Base) -> Item {
            var f = fields[id] ?? [:]
            var sortDate: String?
            if let d = f["date"] { (f["date"], sortDate) = Self.splitDate(d) }
            return Item(id: b.key, type: b.type, fields: f, sortDate: sortDate, creators: creators[id] ?? [],
                        tags: tags[id] ?? [], collections: (membership[id] ?? []).sorted(),
                        attachments: [], notes: [], relations: relations[id] ?? [:],
                        dateAdded: b.added, dateModified: b.modified)
        }

        let attachmentRows = try db.query(
            "SELECT itemID, parentItemID, linkMode, contentType, path FROM itemAttachments ORDER BY itemID") {
            ($0.int(0)!, $0.int(1), $0.int(2) ?? -1, $0.text(3), $0.text(4))
        }
        for (id, parent, linkMode, contentType, rawPath) in attachmentRows {
            guard let b = base[id] else { continue }
            let (root, path) = Self.splitPath(rawPath, key: b.key)
            if linkMode != 3 && path == nil { warnings.append("添付 \(b.key) にファイルの場所がありません") }
            let note = noteText[id]?.html ?? ""
            let a = Attachment(
                id: b.key, kind: linkMode == 3 ? .url : .file, title: fields[id]?["title"],
                contentType: contentType, root: root, path: path, url: fields[id]?["url"],
                note: note.isEmpty ? nil : note, tags: tags[id] ?? [], annotations: annotations[id] ?? [],
                dateAdded: b.added, dateModified: b.modified)
            if let parent {
                if base[parent] == nil { skipped["親がゴミ箱の添付・メモ", default: 0] += 1 }
                else { children[parent, default: []].append(a) }
            } else {
                var i = item(id, b)
                i.attachments = [a]
                standalone.append(i)
            }
        }
        for (id, n) in noteText.sorted(by: { $0.key < $1.key }) {
            guard let b = base[id], b.type == "note" else { continue }
            let note = Note(id: b.key, html: n.html, tags: tags[id] ?? [], dateAdded: b.added, dateModified: b.modified)
            if let parent = n.parent {
                if base[parent] == nil { skipped["親がゴミ箱の添付・メモ", default: 0] += 1 }
                else { notes[parent, default: []].append(note) }
            } else {
                var i = item(id, b)
                i.notes = [note]
                standalone.append(i)
            }
        }

        var items = standalone
        for (id, b) in base where !["attachment", "note", "annotation"].contains(b.type) {
            var i = item(id, b)
            i.attachments = children[id] ?? []
            i.notes = notes[id] ?? []
            items.append(i)
        }
        items.sort { $0.id < $1.id }
        return Result(items: items, collections: collectionRows.map(\.1),
                      skipped: skipped.filter { $0.value > 0 }, warnings: warnings)
    }

    /// Zotero stores dates as "YYYY-MM-DD <as entered>".
    static func splitDate(_ s: String) -> (String, String?) {
        guard s.range(of: #"^\d{4}-\d{2}-\d{2}( |$)"#, options: .regularExpression) != nil else { return (s, nil) }
        let sort = String(s.prefix(10)), rest = String(s.dropFirst(11))
        return (rest.isEmpty ? sort : rest, sort == "0000-00-00" ? nil : sort)
    }

    static func splitPath(_ s: String?, key: String) -> (String?, String?) {
        guard let s, !s.isEmpty else { return (nil, nil) }
        if s.hasPrefix("attachments:") { return (FileRoot.papers, String(s.dropFirst(12))) }
        if s.hasPrefix("storage:") { return (FileRoot.zoteroStorage, key + "/" + s.dropFirst(8)) }
        return (nil, s)
    }
}
