import Foundation
import Testing
@testable import TSBibCore

private func names(_ title: String, _ authors: [String], date: String? = "2006-01-01", label: String? = nil, first: Bool = true, ext: String = "pdf") -> TidyName? {
    var i = SearchFixture.item("A", title: title, file: "a.pdf")
    i.creators = authors.map { Creator(role: "author", first: nil, last: $0) }
    i.sortDate = date
    var a = i.attachments[0]
    a.label = label
    return TidyName(i, a, first: first, ext: ext)
}

@Test func filesAreNamedAfterThePaper() {
    #expect(names("Flavour Matters", ["Abada", "Davidson", "Ibarra"])?.path(1) == "2006/Abada et al.-Flavour Matters.pdf")
    #expect(names("A: B/C <i>x</i> $\\gamma$-ray?", ["Roe", "Doe"], ext: "PDF")?.path(2) == "2006/Roe and Doe-A - B-C x gamma-ray? (2).pdf")
    #expect(names("量子力学", ["猪木", "川合"], date: nil)?.path(1) == "年不明/猪木・川合-量子力学.pdf")
    #expect(names("量子力学", ["甲", "乙", "丙"])?.path(1) == "2006/甲 ほか-量子力学.pdf")
    #expect(names(".hidden", [])?.path(1) == "2006/hidden.pdf" && names(" ", ["Roe"]) == nil)
    #expect(names("One", ["Roe"], label: "正誤表")?.path(2) == "2006/Roe-One (正誤表 2).pdf")
    #expect(names("One", ["Roe"], label: "arXiv 版")?.path(1) == "2006/Roe-One.pdf" && names("One", ["Roe"], label: "arXiv 版", first: false)?.path(1) == "2006/Roe-One (arXiv 版).pdf")
    #expect(names("SU(4)$_L\\otimes$U(1) at $\\sqrt{s}=13$ TeV", ["Roe"])?.path(1) == "2006/Roe-SU(4)_L×U(1) at √s=13 TeV.pdf")
    let long = names(String(repeating: "素粒子の理論 ", count: 60), ["Roe"], label: "補足資料")!.path(12)
    #expect(long.split(separator: "/")[1].utf8.count <= 255 && !long.contains(" .pdf"))

    // A file keeps a fitting name whatever its position, but not one that says something else.
    let n = names("One", ["Roe"], label: "arXiv 版")!, e = names("One", ["Roe"], label: "正誤表")!
    #expect(["", " (2)", " (arXiv 版)", " (arXiv 版 2)"].allSatisfy { n.fits("2006/Roe-One\($0).pdf") })
    #expect(!n.fits("2006/Roe-One (正誤表).pdf") && !n.fits("2006/Roe-One more.pdf") && !n.fits("2007/Roe-One.pdf") && !e.fits("2006/Roe-One.pdf") && !e.fits("2006/Roe-One (2).pdf"))
}

@Test func filesAreOrganizedByYear() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tsbib-tidy-\(UUID().uuidString)"), fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    let zotero = dir.appending(path: "zotero"), support = dir.appending(path: "support"), papers = dir.appending(path: "shared/papers")
    try fm.createDirectory(at: zotero, withIntermediateDirectories: true)
    for n in ["a", "b", "c", "x"] { try Data("content \(n)".utf8).write(to: zotero.appending(path: n + ".pdf")) }
    try Config(library: dir.appending(path: "shared/library").path, zoteroData: "", roots: [FileRoot.papers: zotero.path]).save(to: support)
    let l = try Library(support: support, create: true)
    let items = [SearchFixture.item("A", title: "One", file: "a.pdf"), SearchFixture.item("B", title: "ONE", file: "b.pdf"),
                 SearchFixture.item("C", title: "Three", file: "c.pdf"), SearchFixture.item("M", title: "Lost", file: "lost.pdf")]
    _ = try l.store.replaceZoteroLayer(items: items, collections: [], allowMassRemoval: true)
    _ = try l.reindex()
    func files() throws -> [String: String] {
        var out: [String: String] = [:]
        for f in try Audit.files(under: papers) { out[f.path] = try String(contentsOf: papers.appending(path: f.path), encoding: .utf8) }
        return out
    }
    let y = try #require(items[0].year)
    // A file from before there was a papers folder, with a name that says nothing.
    let old = Attachment(id: "OLD", kind: .file, title: "123.pdf", contentType: "application/pdf", root: FileRoot.added, path: "OLD/123.pdf", url: nil, note: nil, tags: [], annotations: [], dateAdded: "", dateModified: "")
    try fm.createDirectory(at: l.store.filesURL.appending(path: "OLD"), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: l.store.filesURL.appending(path: "OLD/123.pdf"))
    var o = Overlay(id: "C")
    o.files = [old]; o.labels = ["OLD": "正誤表"]
    try l.store.save(o)
    // Left by an interrupted run: taken over instead of being copied again.
    try fm.createDirectory(at: papers.appending(path: "\(y)"), withIntermediateDirectories: true)
    try fm.copyItem(at: zotero.appending(path: "c.pdf"), to: papers.appending(path: "\(y)/Yamada-Three.pdf"))

    var r = try l.organizeFiles()
    #expect(r.copied == 3 && r.renamed == 1 && r.missing == 1 && r.unchanged == 0)
    let expected = ["\(y)/Yamada-One.pdf": "content a", "\(y)/Yamada-ONE (2).pdf": "content b", "\(y)/Yamada-Three.pdf": "content c", "\(y)/Yamada-Three (正誤表).pdf": "old"]
    #expect(try files() == expected)
    #expect(!fm.fileExists(atPath: l.store.filesURL.appending(path: "OLD").path))
    #expect(try Set(fm.contentsOfDirectory(atPath: zotero.path)) == ["a.pdf", "b.pdf", "c.pdf", "x.pdf"] && l.store.loadItems().records == items)
    let a = try #require(try l.entry("A").item.attachments.first)
    #expect(a.root == FileRoot.organized && a.textKey == "a.pdf" && l.url(of: a) == papers.appending(path: "\(y)/Yamada-One.pdf"))
    r = try l.organizeFiles()
    #expect(try r.done == 0 && r.unchanged == 4 && files() == expected)

    let audit = try Audit(items: l.store.loadEntries().entries.map(\.item), roots: [FileRoot.papers: zotero, FileRoot.organized: papers])
    #expect(audit.missing.map(\.itemID) == ["M"] && audit.orphans == ["x.pdf"] && audit.caseMismatch.isEmpty)

    // Until the copy has arrived, the original is used.
    try fm.moveItem(at: l.url(of: a)!, to: dir.appending(path: "away"))
    #expect(l.url(of: a) == zotero.appending(path: "a.pdf"))
    try fm.moveItem(at: dir.appending(path: "away"), to: papers.appending(path: a.path!))

    // Other data: another name, also if only capitals differ, and no empty folder left behind.
    for (id, fields) in [("A", ["title": "Uno", "date": "1999"]), ("C", ["title": "THREE"])] {
        var o = try l.store.overlay(id)
        o.fields = fields
        try l.store.save(o)
    }
    r = try l.organizeFiles()
    #expect(r.renamed == 3 && r.copied == 0)
    #expect(try files() == ["1999/Yamada-Uno.pdf": "content a", "\(y)/Yamada-ONE (2).pdf": "content b", "\(y)/Yamada-THREE.pdf": "content c", "\(y)/Yamada-THREE (正誤表).pdf": "old"])

    // Adding, removing and putting back; the name may be taken in between.
    let s = try l.addFile(zotero.appending(path: "x.pdf"), to: "A", label: "補足資料")
    #expect(try s.path == "1999/Yamada-Uno (補足資料).pdf" && l.entry("A").item.attachments.last == s)
    try l.removeFile(s.id, from: "A")
    let t = try l.addFile(zotero.appending(path: "b.pdf"), to: "A", label: "補足資料")
    #expect(t.path == s.path)
    try l.putBackFile(s, to: "A")
    let back = try #require(try l.entry("A").item.attachments.first { $0.id == s.id })
    #expect(try back.path == "1999/Yamada-Uno (補足資料) (2).pdf" && String(contentsOf: l.url(of: back)!, encoding: .utf8) == "content x")

    #expect(try l.forgetOrganizedCopies() == 3)
    #expect(try l.url(of: l.entry("A").item.attachments[0]) == zotero.appending(path: "a.pdf") && l.store.loadItems().records == items)
    // Doing it again finds the copies, except the one whose first choice of name has become free.
    let before = try files().count
    _ = try l.organizeFiles()
    #expect(try files().count == before + 1)
}
