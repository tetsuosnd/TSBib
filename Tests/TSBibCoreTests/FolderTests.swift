import Foundation
import Testing
@testable import TSBibCore

/// `home/TSBib/{library,papers}` and `home/zotero`, as on the real Macs.
private final class Home {
    let f: SearchFixture, l: Library
    var dir: URL { f.dir.appending(path: "home") }
    var support: URL { f.dir.appending(path: "mac1") }
    var parent: URL { dir.appending(path: "TSBib") }
    init() throws {
        f = try SearchFixture()
        for (n, t) in [("a", "leptogenesis"), ("b", "baryogenesis"), ("c", "inflation")] { try f.pdf(n + ".pdf", ["This paper discusses \(t) in detail and at length."]) }
        try FileManager.default.createDirectory(at: f.dir.appending(path: "home"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: f.papers, to: f.dir.appending(path: "home/zotero"))
        try Config(library: f.dir.appending(path: "home/TSBib/library").path, zoteroData: "", roots: [FileRoot.papers: f.dir.appending(path: "home/zotero").path]).save(to: f.dir.appending(path: "mac1"))
        l = try Library(support: f.dir.appending(path: "mac1"), create: true)
        _ = try l.store.replaceZoteroLayer(items: ["A", "B", "C"].map { SearchFixture.item($0, title: "Title " + $0, file: $0.lowercased() + ".pdf") }, collections: [], allowMassRemoval: true)
        _ = try l.reindex()
        _ = try l.organizeFiles()
        _ = try l.updateFullText(executable: SearchFixture.tool, jobs: 1) { _, _ in }
    }
    func here() throws -> Library { let l = try Library(support: support); try l.refreshIndexIfNeeded(); return l }
}

private func contents(_ u: URL) throws -> [String: Data] {
    Dictionary(uniqueKeysWithValues: try Audit.files(under: u).map { ($0.path, try Data(contentsOf: u.appending(path: $0.path))) })
}
private func allOpen(_ l: Library) throws -> Bool {
    try l.store.loadEntries().entries.flatMap(\.item.attachments).allSatisfy { a in l.url(of: a).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
}

@Test func filesAndRecordsAreMovedApart() throws {
    let h = try Home(), fm = FileManager.default, one = h.dir.appending(path: "one"), two = h.dir.appending(path: "two")
    let papers = h.parent.appending(path: "papers"), before = try contents(papers), records = try contents(h.l.store.url)

    var r = try Library.move(Library.planMove(.papers, into: one, support: h.support), support: h.support)
    var l = try h.here()
    #expect(r.files == 3 && r.old.path == papers.path && l.store.organizedURL.path == one.path + "/papers" && l.store.url == h.l.store.url)
    #expect(try contents(papers) == before && contents(l.store.organizedURL) == before && allOpen(l))

    // Records only: the files stay where they are now.
    r = try Library.move(Library.planMove(.library, into: two, support: h.support), support: h.support)
    l = try h.here()
    #expect(l.store.url.path == two.path + "/library" && l.store.organizedURL.path == one.path + "/papers")
    #expect(try contents(l.store.url) == records && contents(r.old) == records && allOpen(l))
    #expect(!fm.fileExists(atPath: h.parent.appending(path: "library").path))
    #expect(throws: (any Error).self) { try h.l.deleteRecords(["A"]) }      // still at the old place

    // Files next to the records again: the usual place needs no setting.
    _ = try Library.move(Library.planMove(.papers, into: two, support: h.support), support: h.support)
    #expect(try h.here().config.papers == nil && allOpen(h.here()))
    #expect(try h.here().updateFullText(executable: SearchFixture.tool, jobs: 1) { _, _ in }.upToDate == 3)
}

@Test func movesThatCannotWorkAreRefused() throws {
    let h = try Home(), fm = FileManager.default, config = try Config.load(from: h.support), before = try contents(h.dir)
    func refused(_ f: Folder, _ to: URL) -> Bool { (try? Library.planMove(f, into: to, support: h.support)) == nil }
    #expect(refused(.library, h.parent) && refused(.papers, h.parent))                       // where it is
    #expect(refused(.papers, h.parent.appending(path: "papers/2010")) && refused(.papers, h.parent.appending(path: "library")))
    #expect(refused(.library, h.parent.appending(path: "papers")) && refused(.papers, h.dir.appending(path: "zotero")) && refused(.zotero, h.dir))
    // The same places by another name.
    let link = h.f.dir.appending(path: "link")
    try fm.createSymbolicLink(at: link, withDestinationURL: h.parent)
    #expect(refused(.library, link) && refused(.library, link.appending(path: "papers")) && refused(.papers, link.appending(path: "library/new")))
    #expect(Library.key(URL(filePath: "/tmp/no/such")) == Library.key(URL(filePath: "/private/tmp/no/Such")))
    let taken = h.dir.appending(path: "taken")
    try fm.createDirectory(at: taken.appending(path: "papers"), withIntermediateDirectories: true)
    #expect(refused(.papers, taken) && !refused(.library, taken))

    // A file that cannot be read: nothing is left behind and the settings stay.
    let bad = h.parent.appending(path: "papers/" + (try Audit.files(under: h.parent.appending(path: "papers"))[1].path)), to = h.dir.appending(path: "new")
    let plan = try Library.planMove(.papers, into: to, support: h.support)
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: bad.path)
    #expect(throws: TSBibError.self) { try Library.move(plan, support: h.support) }
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bad.path)
    #expect(!fm.fileExists(atPath: plan.to.path))
    #expect(try Config.load(from: h.support) == config && contents(h.dir) == before)
}

@Test func existingFoldersAreUsed() throws {
    let h = try Home(), fm = FileManager.default
    #expect(throws: TSBibError.self) { try Library.use(.library, at: h.dir.appending(path: "zotero"), support: h.support) }
    #expect(throws: TSBibError.self) { try Library.use(.papers, at: h.dir.appending(path: "zotero"), support: h.support) }      // other names
    #expect(throws: TSBibError.self) { try Library.use(.papers, at: h.dir.appending(path: "none"), support: h.support) }
    // Moved with the Finder, so that the library cannot be opened any more.
    let to = h.dir.appending(path: "moved")
    try fm.moveItem(at: h.parent, to: to)
    #expect(throws: TSBibError.self) { try Library(support: h.support) }
    try Library.use(.library, at: to.appending(path: "library"), support: h.support)
    #expect(try allOpen(h.here()))

    let apart = h.dir.appending(path: "apart")
    try fm.moveItem(at: to.appending(path: "papers"), to: apart)
    #expect(throws: TSBibError.self) { try Library.use(parent: to, support: h.support) }
    let one = try #require(try Audit.files(under: apart).first).path
    try fm.removeItem(at: apart.appending(path: one))
    #expect(try Library.use(.papers, at: apart, support: h.support) == 1)
    #expect(try h.here().store.organizedURL.path == apart.path && h.here().absentFiles().missing == 1)
}

@Test func theParentFolderIsAllANewMacNeeds() throws {
    let h = try Home(), fm = FileManager.default
    // Synchronized without Zotero's folder.
    let other = h.f.dir.appending(path: "other/TSBib"), support = h.f.dir.appending(path: "mac2")
    try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
    try fm.copyItem(at: h.parent, to: other)
    try Library.use(parent: other, support: support)
    var l = try Library(support: support)
    try l.refreshIndexIfNeeded()
    #expect(l.papers == nil && !l.config.canImport)
    #expect(try allOpen(l) && l.absentFiles() == (0, 0))
    let r = try l.updateFullText(executable: SearchFixture.tool, jobs: 1) { _, _ in }
    #expect(r.extracted == 3 && r.missing.isEmpty)
    #expect(try Searcher(index: l.index(), fullText: l.fullText()).search(Query("baryogenesis")).map(\.itemID) == ["B"])

    // With a copy of the text index, nothing has to be read again; a broken one does no harm.
    try fm.createDirectory(at: other.appending(path: "setup"), withIntermediateDirectories: true)
    for good in [true, false] {
        let copy = other.appending(path: "setup/fulltext.sqlite"), support = h.f.dir.appending(path: "mac-\(good)")
        try? fm.removeItem(at: copy)
        if good { try h.l.exportFullText(to: copy) } else { try Data(repeating: 7, count: 9000).write(to: copy) }
        try Library.use(parent: other, support: support)
        l = try Library(support: support)
        try l.refreshIndexIfNeeded()
        #expect(try l.updateFullText(executable: SearchFixture.tool, jobs: 1) { _, _ in }.extracted == (good ? 0 : 3))
    }
    for _ in 0..<2 { try h.l.shareFullText() }      // replaces the one before
    let last = h.f.dir.appending(path: "mac4")
    try Library.use(parent: h.parent, support: last)
    l = try Library(support: last)
    try l.refreshIndexIfNeeded()
    #expect(try l.papers != nil && l.updateFullText(executable: SearchFixture.tool, jobs: 1) { _, _ in }.extracted == 0)
    // The first Mac, which has settings already, keeps what else they say.
    try Library.use(parent: other, support: h.support)
    #expect(try h.here().store.url == other.appending(path: "library") && h.here().papers != nil && allOpen(h.here()))
    #expect(throws: TSBibError.self) { try Library.use(parent: h.dir, support: h.f.dir.appending(path: "mac3")) }
}
