import Foundation
import Testing
@testable import TSBibCore

@Test func rowsAndCollections() throws {
    let f = try Fixture(), r = try f.read()
    let index = try Index(path: f.dir.appending(path: "index.sqlite"))
    try index.rebuild(items: r.items, collections: r.collections)
    let row = try #require(try index.rows().first { $0.id == "AAAA1111" })
    #expect(row.authors == "Yamada, ATLAS Collaboration" && row.year == 1991 && row.hasFile)
    let tree = try index.collectionTree()
    #expect(tree.map(\.name) == ["Articles"] && tree[0].children?.map(\.name) == ["Sub"] && tree[0].count == 1)
    #expect(try index.members()["COLL0002"] == ["AAAA1111"])
}

@Test func matchingPagesOfOneDocument() throws {
    let f = try SearchFixture()
    try f.pdf("a.pdf", ["leptogenesis", "nothing", "sphaleron and leptogenesis"]); try f.pdf("b.pdf", ["leptogenesis"])
    try f.index.rebuild(items: [], collections: [])
    try f.update(["a.pdf", "b.pdf"])
    let s = Searcher(index: f.index, fullText: f.fullText)
    #expect(try s.pages(paths: ["a.pdf"], query: Query("leptogenesis sphaleron -x")).map(\.page) == [1, 3])
    #expect(try s.pages(paths: ["a.pdf", "none.pdf", "b.pdf"], query: Query("leptogenesis")).map(\.path) == ["a.pdf", "a.pdf", "b.pdf"])
    try FileManager.default.copyItem(at: f.papers.appending(path: "a.pdf"), to: f.papers.appending(path: "copy.pdf"))
    try f.update(["a.pdf", "b.pdf", "copy.pdf"])
    #expect(try s.pages(paths: ["a.pdf", "copy.pdf"], query: Query("leptogenesis")).map(\.page) == [1, 3])
    #expect(try s.pages(paths: ["a.pdf"], query: Query("author:x")).isEmpty)
}

@Test func highlighting() throws {
    func found(_ query: String, _ text: String) throws -> [String] {
        let re = try #require(SearchText.highlightPattern(try Query(query).terms[0]))
        return re.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { String(text[Range($0.range, in: text)!]) }
    }
    #expect(try found("anomaly", "Gauge anomalies and an anomaly") == ["anomalies", "anomaly"])
    #expect(try found("renormalization", "the renormal-\nization group, renormalized") == ["renormal-\nization", "renormalized"])
    #expect(try found("first", "the ﬁrst") == ["ﬁrst"])
    #expect(try found("対称性", "この対称\n性は") == ["対称\n性"])
    #expect(try found("\"mass insertion\"", "a mass\ninsertion method") == ["mass\ninsertion"])
    #expect(try found("SU(5)", "in SU(5), SU(50) and SU( 5 )") == ["SU(5", "SU( 5"])
    #expect(try found("leptog*", "leptogenesis lepton") == ["leptogenesis"])
}

@Test func displayText() {
    #expect(SearchText.plainTitle("hadronic <i>B</i> decays with m_0^2 < 0") == "hadronic B decays with m_0^2 < 0")
    #expect(SearchText.readableNote("<p>一 &amp; 二</p>\n<ul><li>a<br/>b</li></ul>") == "一 & 二\na\nb")
}

@Test func onlyOneWriter() throws {
    let f = try Fixture(), support = f.dir.appending(path: "support")
    try Config(library: f.library.path, zoteroData: f.zotero.path, roots: [:]).save(to: support)
    let library = try Library(support: support, create: true)
    let fd = open(support.appending(path: "update.lock").path, O_CREAT | O_RDWR, 0o600)
    flock(fd, LOCK_EX)
    #expect(throws: TSBibError.self) { try library.importFromZotero() }
    close(fd)
    #expect(try library.importFromZotero().items.added == 3)
    #expect(try library.store.item("AAAA1111").title == "対称性の破れ")
}
