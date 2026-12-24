import Foundation

/// Derived SQLite index. It can be deleted at any time and rebuilt from the library files.
public final class Index {
    public let db: SQLiteDB

    public init(path: URL) throws {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        db = try SQLiteDB(path: path.path)
        try db.execute("PRAGMA journal_mode=WAL")
    }

    /// Bump when `tables` changes; the index is then rebuilt on next use.
    static let schemaVersion = 5

    static let tables = """
        CREATE TABLE items (id TEXT PRIMARY KEY, type TEXT NOT NULL, title TEXT, year INTEGER, sortDate TEXT,
            venue TEXT, doi TEXT, arxiv TEXT, dateAdded TEXT NOT NULL, dateModified TEXT NOT NULL,
            recid INTEGER, texkey TEXT, quality INTEGER NOT NULL, publicationUpdate INTEGER NOT NULL);
        CREATE INDEX items_doi ON items(doi);
        CREATE INDEX items_arxiv ON items(arxiv);
        CREATE TABLE creators (itemID TEXT NOT NULL, position INTEGER NOT NULL, role TEXT NOT NULL,
            first TEXT, last TEXT NOT NULL, PRIMARY KEY (itemID, position)) WITHOUT ROWID;
        CREATE INDEX creators_last ON creators(last);
        CREATE TABLE attachments (id TEXT PRIMARY KEY, itemID TEXT NOT NULL, kind TEXT NOT NULL,
            contentType TEXT, root TEXT, path TEXT, url TEXT, textKey TEXT);
        CREATE INDEX attachments_item ON attachments(itemID);
        CREATE TABLE notes (id TEXT PRIMARY KEY, itemID TEXT NOT NULL, html TEXT NOT NULL);
        CREATE INDEX notes_item ON notes(itemID);
        CREATE TABLE tags (itemID TEXT NOT NULL, name TEXT NOT NULL, automatic INTEGER NOT NULL,
            PRIMARY KEY (itemID, name)) WITHOUT ROWID;
        CREATE TABLE collections (id TEXT PRIMARY KEY, name TEXT NOT NULL, parent TEXT);
        CREATE TABLE collectionItems (collectionID TEXT NOT NULL, itemID TEXT NOT NULL,
            PRIMARY KEY (collectionID, itemID)) WITHOUT ROWID;
        CREATE TABLE merged (id TEXT PRIMARY KEY, primaryID TEXT NOT NULL);
        CREATE INDEX merged_primary ON merged(primaryID);
        CREATE TABLE metaRows (n INTEGER PRIMARY KEY, id TEXT NOT NULL);
        CREATE VIRTUAL TABLE meta USING fts5(title, creators, abstract, venue, tags, notes, identifiers,
            content='', \(FullText.tokenizer));
        """
    static let tableNames = ["items", "creators", "attachments", "notes", "tags", "collections", "collectionItems",
                             "merged", "metaRows", "meta"]

    public func rebuild(items: [Item], collections: [Collection]) throws {
        try rebuild(entries: items.map { Entry(item: $0, remote: nil, merged: []) }, collections: collections)
    }

    /// Bibliographic completeness, for suggesting which of several duplicates to keep.
    static func quality(_ e: Entry) -> Int {
        let i = e.item
        var q = i.fields.values.count { !$0.isEmpty } + 3 * i.notes.count + 5 * i.attachments.count { !$0.annotations.isEmpty }
        if i.attachments.contains(where: { $0.kind == .file }) { q += 10 }
        if !(i.fields["volume"] ?? "").isEmpty { q += 10 }
        return q + (i.type == "preprint" ? -10 : 0) + 5 * e.merged.count
    }

    public func rebuild(entries: [Entry], collections: [Collection]) throws {
        try db.transaction {
            for t in Self.tableNames { try db.execute("DROP TABLE IF EXISTS \(t)") }
            try db.execute(Self.tables)
            try db.execute("PRAGMA user_version=\(Self.schemaVersion)")
            let item = try db.prepare("INSERT INTO items VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
            let creator = try db.prepare("INSERT INTO creators VALUES (?,?,?,?,?)")
            let attachment = try db.prepare("INSERT INTO attachments VALUES (?,?,?,?,?,?,?,?)")
            let note = try db.prepare("INSERT INTO notes VALUES (?,?,?)")
            let tag = try db.prepare("INSERT INTO tags VALUES (?,?,?)")
            let collection = try db.prepare("INSERT INTO collections VALUES (?,?,?)")
            let member = try db.prepare("INSERT INTO collectionItems VALUES (?,?)")
            let metaRow = try db.prepare("INSERT INTO metaRows VALUES (?,?)")
            let meta = try db.prepare("INSERT INTO meta(rowid,title,creators,abstract,venue,tags,notes,identifiers) VALUES (?,?,?,?,?,?,?,?)")
            func searchable(_ parts: [String?]) -> SQLiteDB.Value {
                // The separator keeps phrases from matching across neighbouring entries.
                .text(parts.compactMap { $0 }.map { SearchText.indexForm(SearchText.clean($0)) }.joined(separator: " \u{1F}| "))
            }
            for c in collections { try collection.run(.text(c.id), .text(c.name), .text(c.parent)) }
            let merged = try db.prepare("INSERT INTO merged VALUES (?,?)")
            for (n, e) in entries.enumerated() {
                let i = e.item
                let venue = ["publicationTitle", "proceedingsTitle", "bookTitle", "publisher", "repository"]
                    .lazy.compactMap { i.fields[$0] }.first
                try item.run(.text(i.id), .text(i.type), .text(i.title), .int(i.year), .text(i.sortDate),
                             .text(venue), .text(e.doi), .text(e.arxivID), .text(i.dateAdded), .text(i.dateModified),
                             .int(e.remote?.recid), .text(e.remote?.texkey), .int(Self.quality(e)),
                             .int(e.publicationUpdate == nil ? 0 : 1))
                for m in e.merged { try merged.run(.text(m), .text(i.id)) }
                for (n, c) in i.creators.enumerated() {
                    try creator.run(.text(i.id), .int(n), .text(c.role), .text(c.first), .text(c.last))
                }
                for a in i.attachments {
                    try attachment.run(.text(a.id), .text(i.id), .text(a.kind.rawValue), .text(a.contentType),
                                       .text(a.root), .text(a.path), .text(a.url), .text(a.textKey))
                }
                for n in i.notes { try note.run(.text(n.id), .text(i.id), .text(n.html)) }
                for t in i.tags { try tag.run(.text(i.id), .text(t.name), .int(t.automatic ? 1 : 0)) }
                try metaRow.run(.int(n), .text(i.id))
                try meta.run(
                    .int(n), searchable([i.title, e.former["title"], i.fields["shortTitle"]]),
                    searchable(i.creators.map(\.searchForms)),
                    searchable([i.fields["abstractNote"]]), searchable([venue, e.former["publicationTitle"], i.fields["journalAbbreviation"]]),
                    searchable(i.tags.map(\.name)),
                    searchable((i.notes.map(\.html) + i.attachments.compactMap(\.note)).map(SearchText.plainText)
                        + i.attachments.flatMap(\.annotations).flatMap { [$0.text, $0.comment] }),
                    searchable([e.doi, i.doi, e.arxivID, e.remote?.texkey, i.fields["ISBN"], i.id] + e.merged))
                for c in i.collections { try member.run(.text(c), .text(i.id)) }
            }
        }
    }
}
