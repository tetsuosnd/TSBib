import Foundation
import Testing
@testable import TSBibCore

@Test func filesTheLibraryHasAreRecognised() throws {
    let f = try SearchFixture(), fm = FileManager.default
    try f.pdf("a.pdf", ["One paper about leptogenesis."])
    try f.pdf("b.pdf", ["Another one about strings."])
    let outside = f.dir.appending(path: "outside")
    try fm.createDirectory(at: outside, withIntermediateDirectories: true)
    func file(_ name: String, _ data: Data) throws -> URL { let u = outside.appending(path: name); try data.write(to: u); return u }
    let a = try Data(contentsOf: f.papers.appending(path: "a.pdf"))
    var changed = a
    changed[changed.count / 2] ^= 1
    let same = try file("別の名前.pdf", a), sameSize = try file("size.pdf", changed), new = try file("new.pdf", Data("new".utf8)), empty = try file("empty.pdf", Data())

    let support = f.dir.appending(path: "support")
    try Config(library: f.dir.appending(path: "shared/library").path, zoteroData: "", roots: [FileRoot.papers: f.papers.path]).save(to: support)
    let l = try Library(support: support, create: true)
    var one = SearchFixture.item("A", title: "One", file: "a.pdf")
    one.creators = [Creator(role: "author", first: "Jane", last: "Doe"), Creator(role: "author", first: "Ann", last: "Lee")]
    one.sortDate = "2020-01-00"
    _ = try l.store.replaceZoteroLayer(items: [one, SearchFixture.item("B", title: "Two", file: "b.pdf")], collections: [], allowMassRemoval: true)
    _ = try l.reindex()

    let all = [same, sameSize, new, empty, outside, outside.appending(path: "none.pdf")]
    let found = try l.existingFiles(like: all)
    #expect(found.keys.map(\.lastPathComponent) == [same.lastPathComponent])
    let hit = try #require(found[same]?.first)
    #expect(hit.recordID == "A" && hit.title == "One" && hit.year == 2020 && hit.fileName == "a.pdf" && hit.description == "「One」（Doe ほか、2020）")
    #expect(try l.existingFiles(like: []).isEmpty)

    // Taken in nevertheless, it is found in both; twice in one record it counts once.
    let id = try l.register(same)
    try l.addFile(same, to: id)
    _ = try l.reindex()
    #expect(try Set(l.existingFiles(like: [same])[same]!.map(\.recordID)) == ["A", id] && l.existingFiles(like: [same])[same]!.count == 2)

    // Not where the record is deleted, the file taken off, or gone from the disk.
    try l.deleteRecords([id])
    try l.removeFile("FA", from: "A")
    _ = try l.reindex()
    #expect(try l.existingFiles(like: [same]).isEmpty)
    let b = try file("b2.pdf", Data(contentsOf: f.papers.appending(path: "b.pdf")))
    #expect(try l.existingFiles(like: [b])[b]?.map(\.recordID) == ["B"])
    try fm.removeItem(at: f.papers.appending(path: "b.pdf"))
    #expect(try l.existingFiles(like: [b]).isEmpty)
}

@Test func fetchedPDFsThatAnotherRecordHasAreReported() async throws {
    let s = try Shelf([SearchFixture.item("A", title: "Old")]), l = s.library
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".pdf")
    try Web.pdf.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    try l.addFile(file, to: "A")
    _ = try l.reindex()
    let web = Web(), r = try await l.add([.arxiv("2001.00001")], lookup: Lookup(transport: { await web.answer($0) }, pause: .milliseconds(1)))
    #expect(r.added.count == 1 && r.identical.map(\.recordID) == ["A"])
    #expect(try !l.entry(r.added[0]).item.attachments.isEmpty)      // only reported, not held back
}
