import Foundation
import Testing
@testable import TSBibCore

/// Temporary directory holding a small synthetic Zotero database.
final class Fixture {
    let dir: URL
    var zotero: URL { dir.appending(path: "zotero") }
    var library: URL { dir.appending(path: "library") }

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "tsbib-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: zotero, withIntermediateDirectories: true)
        try sql("""
            CREATE TABLE version (schema TEXT, version INT); INSERT INTO version VALUES ('userdata',131);
            CREATE TABLE libraries (libraryID INT, type TEXT); INSERT INTO libraries VALUES (1,'user'),(2,'group');
            CREATE TABLE itemTypes (itemTypeID INT, typeName TEXT);
            INSERT INTO itemTypes VALUES (1,'journalArticle'),(2,'attachment'),(3,'note'),(4,'annotation');
            CREATE TABLE items (itemID INTEGER PRIMARY KEY, itemTypeID INT, dateAdded TEXT DEFAULT 'a',
                dateModified TEXT DEFAULT 'm', libraryID INT, key TEXT);
            CREATE TABLE deletedItems (itemID INT); CREATE TABLE deletedCollections (collectionID INT);
            CREATE TABLE fieldsCombined (fieldID INT, fieldName TEXT);
            INSERT INTO fieldsCombined VALUES (1,'title'),(2,'date'),(3,'DOI'),(4,'extra');
            CREATE TABLE itemData (itemID INT, fieldID INT, valueID INT);
            CREATE TABLE itemDataValues (valueID INT, value);
            CREATE TABLE creators (creatorID INT, firstName TEXT, lastName TEXT, fieldMode INT);
            CREATE TABLE creatorTypes (creatorTypeID INT, creatorType TEXT); INSERT INTO creatorTypes VALUES (1,'author');
            CREATE TABLE itemCreators (itemID INT, creatorID INT, creatorTypeID INT, orderIndex INT);
            CREATE TABLE tags (tagID INT, name TEXT); CREATE TABLE itemTags (itemID INT, tagID INT, type INT);
            CREATE TABLE relationPredicates (predicateID INT, predicate TEXT); INSERT INTO relationPredicates VALUES (1,'dc:replaces');
            CREATE TABLE itemRelations (itemID INT, predicateID INT, object TEXT);
            CREATE TABLE collections (collectionID INT, collectionName TEXT, parentCollectionID INT, libraryID INT, key TEXT);
            CREATE TABLE collectionItems (collectionID INT, itemID INT);
            CREATE TABLE itemAnnotations (itemID INT, parentItemID INT, type INT, text TEXT, comment TEXT, color TEXT,
                pageLabel TEXT, sortIndex TEXT, position TEXT);
            CREATE TABLE itemNotes (itemID INT, parentItemID INT, note TEXT);
            CREATE TABLE itemAttachments (itemID INT, parentItemID INT, linkMode INT, contentType TEXT, path TEXT);

            INSERT INTO items (itemID,itemTypeID,libraryID,key) VALUES
                (1,1,1,'AAAA1111'),(2,2,1,'ATT00001'),(3,3,1,'NOTE0001'),(4,4,1,'ANN00001'),
                (5,1,1,'TRASHED1'),(6,2,1,'ATTTRASH'),(7,1,2,'GROUP001'),
                (8,2,1,'ALONEATT'),(9,3,1,'ALONENOT'),(10,2,1,'ATTSTORE'),(11,2,1,'ATTLINK1');
            INSERT INTO deletedItems VALUES (5);
            INSERT INTO itemDataValues VALUES (1,'対称性の破れ'),(2,'1991-03-00 03/1991'),(3,'https://doi.org/10.1/AbC'),
                (4,'arXiv: hep-ph/9901234 [hep-ph]');
            INSERT INTO itemData VALUES (1,1,1),(1,2,2),(1,3,3),(1,4,4);
            INSERT INTO creators VALUES (1,'Taro','Yamada',0),(2,'','ATLAS Collaboration',1);
            INSERT INTO itemCreators VALUES (1,2,1,1),(1,1,1,0);
            INSERT INTO tags VALUES (1,'zotmoov'),(2,'hep'); INSERT INTO itemTags VALUES (2,1,0),(1,2,1);
            INSERT INTO itemRelations VALUES (1,1,'http://zotero.org/users/1/items/OLDKEY01');
            INSERT INTO collections VALUES (1,'Articles',NULL,1,'COLL0001'),(2,'Sub',1,1,'COLL0002');
            INSERT INTO collectionItems VALUES (2,1),(1,1);
            INSERT INTO itemAnnotations VALUES (4,2,1,'highlight',NULL,'#fff','3','0','{}');
            INSERT INTO itemNotes VALUES (3,1,'<p>memo</p>'),(9,NULL,'<p>alone</p>'),(2,NULL,'attachment note');
            INSERT INTO itemAttachments VALUES (2,1,2,'application/pdf','attachments:J/2020/a.pdf'),
                (6,5,2,'application/pdf','attachments:J/2020/t.pdf'),(8,NULL,2,'application/pdf','attachments:J/alone.pdf'),
                (10,1,1,'text/html','storage:x.html'),(11,1,3,'text/html',NULL);
            """)
    }
    deinit { try? FileManager.default.removeItem(at: dir) }

    func sql(_ s: String) throws { try SQLiteDB(path: zotero.appending(path: "zotero.sqlite").path).execute(s) }
    func read() throws -> ZoteroImporter.Result { try ZoteroImporter().read(dataDirectory: zotero) }
}

@Test func importsEverythingAttachedToARecord() throws {
    let r = try Fixture().read()
    #expect(r.items.map(\.id) == ["AAAA1111", "ALONEATT", "ALONENOT"])
    #expect(r.skipped == ["ゴミ箱": 1, "グループライブラリ": 1, "親がゴミ箱の添付・メモ": 1])
    #expect(r.warnings.isEmpty)
    let i = r.items[0]
    #expect(i.title == "対称性の破れ")
    #expect(i.fields["date"] == "03/1991" && i.sortDate == "1991-03-00" && i.year == 1991)
    #expect(i.doi == "10.1/abc" && i.arxivID == "hep-ph/9901234")
    #expect(i.creators == [Creator(role: "author", first: "Taro", last: "Yamada"),
                           Creator(role: "author", first: nil, last: "ATLAS Collaboration")])
    #expect(i.tags == [Tag(name: "hep", automatic: true)])
    #expect(i.collections == ["COLL0001", "COLL0002"])
    #expect(i.relations == ["dc:replaces": ["OLDKEY01"]])
    #expect(i.notes.map(\.html) == ["<p>memo</p>"])
    #expect(i.attachments.map(\.path) == ["J/2020/a.pdf", "ATTSTORE/x.html", nil])
    #expect(i.attachments.map(\.root) == ["papers", "zotero-storage", nil])
    #expect(i.attachments.map(\.kind) == [.file, .file, .url])
    #expect(i.attachments[0].note == "attachment note")
    #expect(i.attachments[0].annotations.map(\.text) == ["highlight"])
    #expect(r.items[1].attachments.count == 1 && r.items[2].notes.count == 1)
    #expect(r.collections.map(\.parent) == [nil, "COLL0001"])
}

@Test func importLeavesZoteroDirectoryUntouched() throws {
    let f = try Fixture()
    let before = try FileManager.default.contentsOfDirectory(atPath: f.zotero.path).sorted()
    let data = try Data(contentsOf: f.zotero.appending(path: "zotero.sqlite"))
    _ = try f.read()
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.zotero.path).sorted() == before)
    #expect(try Data(contentsOf: f.zotero.appending(path: "zotero.sqlite")) == data)
}

@Test func reimportIsIdempotentAndTracksChanges() throws {
    let f = try Fixture(), store = LibraryStore(url: f.library)
    try store.open(create: true)
    func sync() throws -> LibraryStore.Changes {
        let r = try f.read()
        return try store.replaceZoteroLayer(items: r.items, collections: r.collections, allowMassRemoval: false).items
    }
    #expect(try sync() == .init(added: 3))
    #expect(try store.loadItems().records == f.read().items)

    // Files outside the Zotero layer (TSBib's own edits) must survive a re-import.
    let edit = f.library.appending(path: "local/items/AAAA1111.json")
    try FileManager.default.createDirectory(at: edit.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: edit)

    #expect(try sync() == .init(unchanged: 3))
    try f.sql("UPDATE itemDataValues SET value='改題' WHERE valueID=1; INSERT INTO deletedItems VALUES (9)")
    #expect(try sync() == .init(updated: 1, unchanged: 1, removed: 1))
    #expect(FileManager.default.fileExists(atPath: f.library.appending(path: "zotero/removed/items/ALONENOT.json").path))
    #expect(try Data(contentsOf: edit) == Data("{}".utf8))
}

@Test func massRemovalIsRefusedWithoutChanges() throws {
    let f = try Fixture(), store = LibraryStore(url: f.library)
    try store.open(create: true)
    let one = try f.read().items[0]
    let many = (0..<30).map { n in var i = one; i.id = "ITEM\(n)"; return i }
    _ = try store.replaceZoteroLayer(items: many, collections: [], allowMassRemoval: false)
    #expect(throws: TSBibError.self) {
        try store.replaceZoteroLayer(items: [one], collections: [], allowMassRemoval: false)
    }
    #expect(try store.loadItems().records.count == 30)
    _ = try store.replaceZoteroLayer(items: [one], collections: [], allowMassRemoval: true)
    #expect(try store.loadItems().records.count == 1)
}

@Test func conflictedCopiesAreReportedNotLoaded() throws {
    let f = try Fixture(), store = LibraryStore(url: f.library)
    try store.open(create: true)
    let r = try f.read()
    _ = try store.replaceZoteroLayer(items: r.items, collections: r.collections, allowMassRemoval: false)
    let copy = "AAAA1111 (競合コピー).json"
    try FileManager.default.copyItem(at: store.itemsURL.appending(path: "AAAA1111.json"), to: store.itemsURL.appending(path: copy))
    let loaded = try store.loadItems()
    #expect(loaded.records.count == 3 && loaded.strayFiles == [copy])
}

@Test func refusesForeignFolderAndNewerFormat() throws {
    let f = try Fixture()
    #expect(throws: TSBibError.self) { try LibraryStore(url: f.zotero).open(create: true) }
    let store = LibraryStore(url: f.library)
    try store.open(create: true)
    try Data(#"{"format":"tsbib-library","version":2}"#.utf8).write(to: store.manifestURL)
    #expect(throws: TSBibError.self) { try store.open(create: true) }
}

@Test func indexMatchesRecords() throws {
    let f = try Fixture(), r = try f.read()
    let index = try Index(path: f.dir.appending(path: "index.sqlite"))
    for _ in 0..<2 { try index.rebuild(items: r.items, collections: r.collections) }
    #expect(try index.db.scalar("SELECT count(*) FROM items") == 3)
    #expect(try index.db.scalar("SELECT count(*) FROM attachments") == 4)
    #expect(try index.db.scalar("SELECT count(*) FROM items WHERE doi='10.1/abc' AND year=1991") == 1)
}

@Test func auditClassifiesFiles() throws {
    let f = try Fixture(), papers = f.dir.appending(path: "papers")
    try FileManager.default.createDirectory(at: papers.appending(path: "J/2020"), withIntermediateDirectories: true)
    for p in ["J/2020/A.pdf", "J/orphan.pdf"] { try Data("x".utf8).write(to: papers.appending(path: p)) }
    let a = try Audit(items: f.read().items, roots: ["papers": papers])
    #expect(a.checked == 3)
    #expect(a.caseMismatch.map(\.path) == ["J/2020/a.pdf"])
    #expect(a.missing.map(\.path) == ["J/alone.pdf"])
    #expect(a.unresolvable.map(\.root) == ["zotero-storage"])
    #expect(a.orphans == ["J/orphan.pdf"])
}

@Test func identifiers() {
    #expect(Identifiers.arxiv(in: ["url": "http://arxiv.org/abs/2301.01234v2"]) == "2301.01234")
    #expect(Identifiers.arxiv(in: ["DOI": "10.48550/arXiv.2301.01234"]) == "2301.01234")
    #expect(Identifiers.arxiv(in: ["archiveID": "arXiv:math.AG/0601001"]) == "math.ag/0601001")
    #expect(Identifiers.arxiv(in: ["extra": "OCLC: 1234.56789"]) == nil)
    #expect(Identifiers.doi(in: ["DOI": "n/a"]) == nil)
    #expect(Identifiers.doi(in: ["DOI": "10/GM55mf"]) == "10/gm55mf")
    #expect(ZoteroImporter.splitDate("2020") == ("2020", nil))
}
