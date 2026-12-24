import Testing
@testable import TSBibCore

@Test(arguments: [
    ("山田", "太郎", "山田 太郎", "山田"), ("佐々木", "はな", "佐々木 はな", "佐々木"),
    ("Weinberg", "Steven", "Steven Weinberg", "Weinberg"), ("Fernández", "E.", "E. Fernández", "Fernández"),
    ("ディラッ", "ク", "ディラック", "ディラック"), ("クラウス", "グルーペン", "クラウス・グルーペン", "クラウス・グルーペン"),
    ("ローズ", "M.E.", "M.E.・ローズ", "ローズ"),
    ("ATLAS Collaboration", nil, "ATLAS Collaboration", "ATLAS Collaboration"), ("山田太郎", nil, "山田太郎", "山田太郎"),
    ("Hertz, Heinrich", nil, "Heinrich Hertz", "Hertz"), ("山田, 太郎", nil, "山田 太郎", "山田"),
] as [(String, String?, String, String)])
func namesAreWrittenInTheirOwnOrder(last: String, first: String?, full: String, short: String) {
    let c = Creator(role: "author", first: first, last: last)
    #expect(c.displayName == full && c.shortName == short)
}

@Test func namesAreFoundHoweverTyped() throws {
    var a = SearchFixture.item("A", title: "One", file: "a.pdf"), b = SearchFixture.item("B", title: "Two", file: "b.pdf")
    a.creators = [Creator(role: "author", first: "太郎", last: "山田")]
    b.creators = [Creator(role: "author", first: "ク", last: "ディラッ")]
    let s = try Shelf([a, b])
    let searcher = try Searcher(index: s.library.index(), fullText: s.library.fullText())
    for (q, id) in [("author:山田太郎", "A"), ("author:山田", "A"), ("author:太郎", "A"), ("author:ディラック", "B")] {
        #expect(try searcher.search(Query(q)).map(\.itemID) == [id], "\(q)")
    }
}
