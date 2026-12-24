import Foundation
import Testing
@testable import TSBibCore

/// A library with organized files and a Trash of its own.
private final class Bin {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tsbib-bin-\(UUID().uuidString)"), l: Library
    var zotero: URL { dir.appending(path: "zotero") }
    var papers: URL { dir.appending(path: "shared/papers") }
    /// Refuses files whose name contains this.
    func trash(refusing bad: String? = nil) -> Trash {
        let t = dir.appending(path: "trash")
        return Trash { u in
            if let bad, u.lastPathComponent.contains(bad) { throw TSBibError("no") }
            let to = t.appending(path: UUID().uuidString + "-" + u.lastPathComponent)
            try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: u, to: to)
            return to
        }
    }
    init() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appending(path: "zotero/sub"), withIntermediateDirectories: true)
        for n in ["a", "b", "c", "sub/x"] { try Data("content \(n)".utf8).write(to: dir.appending(path: "zotero/\(n).pdf")) }
        try Config(library: dir.appending(path: "shared/library").path, zoteroData: "", roots: [FileRoot.papers: dir.appending(path: "zotero").path]).save(to: dir.appending(path: "support"))
        l = try Library(support: dir.appending(path: "support"), create: true)
        _ = try l.store.replaceZoteroLayer(items: ["A", "B", "C"].map { SearchFixture.item($0, title: "Title " + $0, file: $0.lowercased() + ".pdf") }, collections: [], allowMassRemoval: true)
        _ = try l.reindex()
        _ = try l.organizeFiles()
        let new = dir.appending(path: "new.pdf")
        try Data("added".utf8).write(to: new)
        try l.addFile(new, to: "A", label: "スライド")
        _ = try l.reindex()
    }
    deinit { try? FileManager.default.removeItem(at: dir) }

    /// Every file outside the Trash and the derived data, with its content.
    func state() throws -> [String: Data] {
        var out: [String: Data] = [:]
        for f in try Audit.files(under: dir) where !["trash/", "support/"].contains(where: f.path.hasPrefix) { out[f.path] = try Data(contentsOf: dir.appending(path: f.path)) }
        return out
    }
    func names() throws -> [String] { try Audit.files(under: papers).map { ($0.path as NSString).lastPathComponent }.sorted() }
}

@Test func recordsAreDeletedWithTheirFiles() throws {
    let s = try Bin(), l = s.l, before = try s.state()
    let plan = try l.trashPlan(records: ["A", "B"])
    #expect(plan.files.count == 3 && plan.kept.isEmpty && plan.size == 9 + 9 + 5)
    let gone = try l.deleteRecords(["A", "B"], trashing: plan, trash: s.trash())
    _ = try l.reindex()
    #expect(gone.count == 3)
    #expect(try s.names() == ["Yamada-Title C.pdf"])
    #expect(try Audit.files(under: s.zotero).count == 4)            // Zotero's files stay
    #expect(try l.store.deletedRecords().map(\.id) == ["A", "B"])

    try l.restoreRecords(["A", "B"], from: gone)
    #expect(try s.state() == before)

    // Emptied meanwhile: the record comes back, and what is lost is reported.
    let again = try l.deleteRecords(["A"], trashing: l.trashPlan(records: ["A"]), trash: s.trash())
    try FileManager.default.removeItem(atPath: again.last!.to)
    #expect(throws: TSBibError.self) { try l.restoreRecords(["A"], from: again) }
    #expect(try l.store.deletedRecords().isEmpty)
    #expect(try s.names().count == 3)
}

@Test func nothingIsDeletedWhenAFileCannotBeMoved() throws {
    let s = try Bin(), l = s.l, before = try s.state()
    #expect(throws: TSBibError.self) { try l.deleteRecords(["A", "B"], trashing: l.trashPlan(records: ["A", "B"]), trash: s.trash(refusing: "Title B")) }
    #expect(try s.state() == before)
}

@Test func aFileIsRemovedAndTrashed() throws {
    let s = try Bin(), l = s.l
    let more = s.dir.appending(path: "more.pdf")
    try Data("more".utf8).write(to: more)
    try l.addFile(more, to: "A")
    let before = try s.state(), files = try l.entry("A").item.attachments
    #expect(files.count == 3)
    for a in files {
        let plan = try l.trashPlan(records: ["A"], only: a.id), gone = try l.removeFile(trashing: plan, trash: s.trash())
        #expect(gone.count == 1)
        #expect(try !l.entry("A").item.attachments.contains { $0.id == a.id })
        #expect(!FileManager.default.fileExists(atPath: gone[0].from))
        try l.putBackFile(plan.files[0], from: gone)
        #expect(try s.state() == before)
    }
}

@Test func filesOthersNeedAreKept() throws {
    let s = try Bin(), l = s.l
    // B's record names the same file as A's.
    let path = try #require(try l.entry("A").item.attachments.first { $0.id == "FA" }?.path)
    var o = try l.store.overlay("B")
    o.organized = ["FB": path]
    try l.store.save(o)
    #expect(try l.trashPlan(records: ["A"], only: "FA").kept.map(\.reason) == ["ほかの文献でも使っています"])
    #expect(try l.trashPlan(records: ["A", "B"]).files.count == 2)     // both go, the file once
    // Without a copy of its own, a record has only Zotero's file.
    o.organized = nil
    try l.store.save(o)
    let z = try l.trashPlan(records: ["B"])
    #expect(z.files.isEmpty && z.kept.count == 1)
    #expect(throws: TSBibError.self) { try l.removeFile(trashing: z, trash: s.trash()) }
}

@Test func unlinkedFilesAreListedAndTrashed() throws {
    let s = try Bin(), l = s.l
    func list() throws -> [String] { try l.unlinkedFiles().map { "\($0.place) \($0.kind) \($0.name) \($0.record ?? "-")" } }
    #expect(try list() == ["zotero unknown x.pdf -"])

    // A hidden identical file still belongs to its record.
    let slides = try #require(try l.entry("A").item.attachments.first { $0.id != "FA" })
    var o = try l.store.overlay("A")
    o.identicalTo = [slides.id: "FA"]
    try l.store.save(o)
    #expect(try list().count == 1)
    o.identicalTo = nil
    try l.store.save(o)

    try l.deleteRecords(["B"])
    try l.removeFile("FC", from: "C")
    try l.removeFile(slides.id, from: "A")
    try Data("stray".utf8).write(to: s.papers.appending(path: "stray.pdf"))
    _ = try l.reindex()
    let all = try list()
    #expect(Set(all) == ["zotero unknown x.pdf -", "zotero deleted b.pdf Title B", "papers deleted Yamada-Title B.pdf Title B", "zotero removed c.pdf Title C",
                         "papers removed Yamada-Title C.pdf Title C", "papers unknown stray.pdf -", "library removed \(slides.fileName) -"] && all.count == 7)

    // What has just arrived stays, except in Zotero's folder.
    let before = try s.state()
    let first = try l.trashUnlinked(trash: s.trash()) { $0.kind == .unknown }
    #expect(first.moved.map { ($0.from as NSString).lastPathComponent } == ["x.pdf"] && first.kept.map(\.file.name) == ["stray.pdf"])
    let rest = try l.trashUnlinked(settling: -10, trash: s.trash()) { _ in true }
    #expect(rest.moved.count == 6 && rest.kept.isEmpty)
    #expect(try list().isEmpty)
    #expect(try l.entry("A").item.attachments.allSatisfy { FileManager.default.fileExists(atPath: l.url(of: $0)!.path) })

    // Undone one after the other, the last first.
    #expect(try l.putBackUnlinked().back == 6)
    #expect(try list().count == 6)
    #expect(try l.putBackUnlinked().back == 1)
    #expect(try s.state() == before)
    #expect(throws: TSBibError.self) { try l.putBackUnlinked() }
}

@Test func nothingIsTrashedWhileRecordsAreUnreadable() throws {
    let s = try Bin(), l = s.l
    try FileManager.default.copyItem(at: l.store.overlaysURL.appending(path: "A.json"), to: l.store.overlaysURL.appending(path: "A (conflicted copy).json"))
    #expect(throws: TSBibError.self) { try l.trashUnlinked(settling: -10, trash: s.trash()) { _ in true } }
}
