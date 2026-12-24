import Foundation
import Testing
@testable import TSBibCore

@Test func addedFilesAreCopiedSearchedAndRemovable() throws {
    let f = try SearchFixture(), fm = FileManager.default
    try f.pdf("a.pdf", ["The published version discusses leptogenesis in detail and at length."])
    try f.pdf("b.pdf", ["Another record altogether, about cosmic strings and their tension bounds."])
    let outside = f.dir.appending(path: "outside")
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try fm.moveItem(at: f.papers.appending(path: "b.pdf"), to: outside.appending(path: "supplement.pdf"))
    try Data("slides".utf8).write(to: outside.appending(path: "talk.key"))

    let support = f.dir.appending(path: "support")
    try Config(library: f.dir.appending(path: "shared/library").path, zoteroData: "", roots: [FileRoot.papers: f.papers.path]).save(to: support)
    let l = try Library(support: support, create: true)
    let items = [SearchFixture.item("A", title: "One", file: "a.pdf"), SearchFixture.item("B", title: "Two")]
    _ = try l.store.replaceZoteroLayer(items: items, collections: [], allowMassRemoval: true)
    _ = try l.reindex()

    let s = try l.addFile(outside.appending(path: "supplement.pdf"), to: "A", label: "補足資料")
    #expect(s.label == "補足資料")
    let k = try l.addFile(outside.appending(path: "talk.key"), to: "A")
    try l.setLabel("雑誌版", of: "FA", owner: "A")
    _ = try l.reindex()
    let r = try l.updateFullText(executable: SearchFixture.tool, jobs: 2) { _, _ in }
    #expect(r.extracted == 3 && r.missing.isEmpty)
    #expect(try l.fullText().textless().map(\.path) == [FullText.organizedPrefix + k.path!])      // a slide file without any text
    #expect(fm.fileExists(atPath: outside.appending(path: "supplement.pdf").path))      // copied, not moved
    #expect(try fm.contentsOfDirectory(atPath: f.papers.path) == ["a.pdf"])             // Dropbox side untouched

    var e = try l.entry("A")
    #expect(e.item.attachments.map(\.label) == ["雑誌版", "補足資料", nil] && !e.edited)
    #expect(e.item.attachments.map(\.fileName) == ["a.pdf", "Yamada-One (補足資料).pdf", "Yamada-One.key"])
    #expect(try fm.contentsEqual(atPath: #require(l.url(of: s)).path, andPath: outside.appending(path: "supplement.pdf").path))
    let searcher = try Searcher(index: l.index(), fullText: l.fullText()), q = try Query("cosmic strings")
    let hit = try #require(try searcher.search(q).first)
    #expect(try hit.itemID == "A" && searcher.detail(hit, query: q).path == s.textKey)
    #expect(try searcher.pages(paths: e.item.attachments.compactMap(\.textKey), query: q).map(\.path) == [s.textKey])

    // Order, merging and labels of the merged record's files.
    try l.setMainFile(s.id, of: "A")
    #expect(try l.entry("A").item.attachments.first?.id == s.id)
    try l.merge(["A"], into: "B")
    _ = try l.reindex()
    e = try l.entry("B")
    #expect(e.item.attachments.count == 3 && e.owners[s.id] == "A" && e.item.attachments.first { $0.id == s.id }?.label == "補足資料")
    try l.unmerge(["A"])

    // Re-import keeps added files; removal puts them aside and can be undone.
    _ = try l.store.replaceZoteroLayer(items: items, collections: [], allowMassRemoval: true)
    _ = try l.reindex()
    let labelled = try #require(try l.entry("A").item.attachments.first { $0.id == s.id })
    try l.removeFile(s.id, from: "A")
    #expect(try l.entry("A").item.attachments.count == 2 && !fm.fileExists(atPath: l.url(of: s)!.path))
    try l.putBackFile(labelled, to: "A")
    #expect(try l.entry("A").item.attachments.first { $0.id == s.id } == labelled && fm.fileExists(atPath: l.url(of: s)!.path))

    // A file from Zotero is only hidden, also after another import.
    let main = try #require(try l.entry("A").item.attachments.first { $0.id == "FA" })
    try l.removeFile("FA", from: "A")
    _ = try l.store.replaceZoteroLayer(items: items, collections: [], allowMassRemoval: true)
    _ = try l.reindex()
    #expect(try l.entry("A").item.attachments.map(\.id).contains("FA") == false && l.entry("A").removedFiles == [main])
    #expect(try fm.contentsOfDirectory(atPath: f.papers.path) == ["a.pdf"] && searcher.search(Query("leptogenesis")).isEmpty)
    try l.putBackFile(main, to: "A")
    _ = try l.reindex()
    #expect(try l.entry("A").removedFiles.isEmpty && l.entry("A").item.attachments.contains(main) && l.store.overlay("A").removedFiles == nil)
    #expect(throws: TSBibError.self) { try l.removeFile("nothing", from: "A") }
    #expect(throws: TSBibError.self) { try l.addFile(outside.appending(path: "none.pdf"), to: "A") }
    #expect(try l.store.loadItems().records == items)
}
