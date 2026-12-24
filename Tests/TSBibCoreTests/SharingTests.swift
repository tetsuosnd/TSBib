import Foundation
import Testing
@testable import TSBibCore

/// Two Macs with their own settings and index, and one library.
private final class Pair {
    let f: SearchFixture
    let a: Library, b: Library
    init() throws {
        f = try SearchFixture()
        try f.pdf("a.pdf", ["The published version discusses leptogenesis in detail and at length."])
        let first = f.dir.appending(path: "mac1")
        try Config(library: f.dir.appending(path: "first/old").path, zoteroData: "", roots: [FileRoot.papers: f.papers.path]).save(to: first)
        let old = try Library(support: first, create: true)
        _ = try old.store.replaceZoteroLayer(items: [SearchFixture.item("A", title: "One", file: "a.pdf"), SearchFixture.item("B", title: "Two")],
                                             collections: [Collection(id: "C", name: "Talks")], allowMassRemoval: true)
        _ = try old.reindex()
        _ = try old.updateFullText(executable: SearchFixture.tool, jobs: 1) { _, _ in }
        let r = try old.move(to: f.dir.appending(path: "shared"))
        a = r.library
        #expect(r.files == 4 && FileManager.default.fileExists(atPath: r.backup.appending(path: "manifest.json").path))
        #expect(throws: (any Error).self) { try old.merge(["B"], into: "A") }      // still pointing at the old place
        let copy = f.dir.appending(path: "copy.sqlite")
        try a.exportFullText(to: copy)
        b = try Library.setUp(support: f.dir.appending(path: "mac2"), library: a.store.url, papers: f.papers, fullText: copy)
        try b.refreshIndexIfNeeded()
        try a.refreshIndexIfNeeded()
    }
}

@Test func otherMacSeesChanges() throws {
    let p = try Pair()
    #expect(!p.a.indexIsStale && !p.b.indexIsStale)
    #expect(try p.b.updateFullText(executable: SearchFixture.tool, jobs: 1) { _, _ in }.extracted == 0)      // text came with the copy
    #expect(throws: TSBibError.self) { try p.b.importFromZotero() }
    #expect(throws: TSBibError.self) { try p.a.move(to: p.f.dir.appending(path: "shared")) }

    let e = try Draft(p.a.entry("A"))
    var d = e
    d.values["title"] = "Changed on the first"
    try p.a.saveEdits("A", from: e, to: d)
    #expect(p.b.indexIsStale)
    try p.b.refreshIndexIfNeeded()
    #expect(try !p.b.indexIsStale && p.b.index().rows().contains { $0.title == "Changed on the first" })

    let id = try p.b.register(p.f.papers.appending(path: "a.pdf"), collection: "C")
    try p.a.refreshIndexIfNeeded()
    #expect(try p.a.index().members()["C"] == [id] && p.a.entry(id).item.attachments.count == 1)
}

@Test func conflictedCopiesAreResolved() throws {
    let p = try Pair(), l = p.a, dir = l.store.overlaysURL, fm = FileManager.default
    func conflict(_ other: Overlay) throws -> Conflict {
        try LibraryStore.encode(other).write(to: dir.appending(path: "A (Mac の競合コピー 2026-12-23).json"))
        let c = try #require(try l.conflicts().first)
        #expect(try c.recordID == "A" && l.reindex().count == 2)      // ignored until resolved
        return c
    }
    var mine = Overlay(id: "A"), other = Overlay(id: "A")
    mine.fields = ["title": "Mine"]
    other.fields = ["volume": "3"]; other.labels = ["FA": "雑誌版"]
    try l.store.save(mine)
    var c = try conflict(other)
    #expect(c.canCombine && c.other?.summary.map(\.label) == ["巻", "ファイルの種類"])
    try l.resolve(c, .combine)
    #expect(try l.store.overlay("A").fields == ["title": "Mine", "volume": "3"] && l.store.overlay("A").labels == ["FA": "雑誌版"])

    other.fields = ["title": "Theirs"]
    c = try conflict(other)
    #expect(!c.canCombine)
    #expect(throws: TSBibError.self) { try l.resolve(c, .combine) }
    try l.resolve(c, .keepCurrent)
    #expect(try l.store.overlay("A").fields?["title"] == "Mine")
    try l.resolve(conflict(other), .useOther)
    #expect(try l.store.overlay("A").fields == ["title": "Theirs"] && l.conflicts().isEmpty)
    #expect(try fm.contentsOfDirectory(atPath: l.store.url.appending(path: "conflicts").path).count == 5)      // nothing thrown away

    // Copies of fetched data are cleared without asking, by the importing Mac only.
    try LibraryStore.encode(Remote(id: "A", query: "-")).write(to: l.store.remotesURL.appending(path: "A (conflicted copy).json"))
    #expect(try p.b.reindex().count == 2 && fm.contentsOfDirectory(atPath: l.store.remotesURL.path).count == 1)
    _ = try l.reindex()
    #expect(try fm.contentsOfDirectory(atPath: l.store.remotesURL.path).isEmpty)
}

@Test func registeredRecordsCanBeEditedAndDeleted() throws {
    let p = try Pair(), l = p.a
    let id = try l.register(p.f.papers.appending(path: "a.pdf"))
    _ = try l.reindex()
    #expect(try l.entry(id).item.title == "a" && l.index().rows().count == 3)
    _ = try l.store.replaceZoteroLayer(items: [SearchFixture.item("A", title: "One")], collections: [], allowMassRemoval: true)
    _ = try l.reindex()
    #expect(try l.index().rows().count == 2)      // an import does not touch it
    try l.deleteRecords([id])
    #expect(try l.reindex().count == 1)
    try l.restoreRecords([id])
    #expect(try l.reindex().count == 2 && l.entry(id).item.attachments.count == 1)
    #expect(throws: (any Error).self) { try l.deleteRecords(["nothing"]) }
    #expect(throws: TSBibError.self) { try l.register(p.f.papers.appending(path: "none.key")) }
    #expect(try l.reindex().count == 2)
}

@Test func readsImporterOutput() {
    #expect(Documents.textContent(inDump: "{\n kMDItemContentType = \"x\";\n kMDItemTextContent = \"a \\\"b\\\" \\U5bfe\\U79f0\\nc;d\";\n}") == "a \"b\" 対称\nc;d")
    #expect(Documents.textContent(inDump: "kMDItemTextContent = word;") == "word")
    #expect(Documents.textContent(inDump: "{ kMDItemContentType = \"x\"; }") == "")
    #expect(Documents.textContent(inDump: "error") == nil)
}

@Test func slidesAreSearchable() throws {
    let f = try SearchFixture()
    // A Word file is the one kind that can be made here without another application.
    let text = f.dir.appending(path: "t.txt"), doc = f.papers.appending(path: "talk.docx")
    try Data("対称性の破れ and baryogenesis, with some more words so that it counts as text\n".utf8).write(to: text)
    let p = try Process.run(URL(filePath: "/usr/bin/textutil"), arguments: ["-convert", "docx", "-output", doc.path, text.path])
    p.waitUntilExit()
    try f.index.rebuild(items: [SearchFixture.item("S", title: "Talk", file: "talk.docx")], collections: [])
    #expect(try f.update(["talk.docx"]).extracted == 1)
    #expect(try f.ids("対称性") == ["S"] && f.ids("baryogenesis") == ["S"])
    #expect(try f.fullText.textless().isEmpty)
    #expect(try f.fullText.recognize(locate: f.locate, executable: SearchFixture.tool, jobs: 1) { _, _ in }.pages == 0)
}

@Test func importingCanBeEnded() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tsbib-stop-\(UUID().uuidString)"), support = dir.appending(path: "support")
    defer { try? FileManager.default.removeItem(at: dir) }
    try Config(library: dir.appending(path: "library").path, zoteroData: "/nowhere", roots: [:]).save(to: support)
    let running = try Library(support: support, create: true)
    try running.setImporting(false)
    // Also for an app that was started before.
    #expect { try running.importFromZotero() } throws: { "\($0)".contains("終了") }
    let l = try Library(support: support)
    #expect(!l.config.canImport && l.config.isMain && l.config.zoteroData == "/nowhere")
    // This Mac still clears conflicted copies of what can be fetched again.
    try Data("{}".utf8).write(to: l.store.remotesURL.appending(path: "A (conflicted copy).json"))
    _ = try l.reindex()
    #expect(!FileManager.default.fileExists(atPath: l.store.remotesURL.appending(path: "A (conflicted copy).json").path))
    try l.setImporting(true)
    #expect(try Library(support: support).config.canImport)
    #expect(throws: TSBibError.self) { try { var c = l.config; c.zoteroData = ""; c.importsFromZotero = false; try c.save(to: support); try l.setImporting(true) }() }
}
