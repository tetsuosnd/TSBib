import Foundation
import Testing
@testable import TSBibCore

private func record(_ id: String, _ fields: [String: String] = [:]) -> Item {
    var i = SearchFixture.item(id, title: "Old title", file: id + ".pdf", author: "Weinberg", year: "1987")
    i.type = "journalArticle"
    i.fields.merge(fields) { $1 }
    return i
}

private extension Library {
    func change(_ id: String, _ body: (inout Draft) -> Void) throws {
        try refreshIndexIfNeeded()
        let initial = try Draft(entry(id))
        var d = initial
        body(&d)
        try saveEdits(id, from: initial, to: d)
        try refreshIndexIfNeeded()
    }
}

@Test func editsAreShownSearchedAndRevertible() throws {
    let s = try Shelf([record("A", ["volume": "1", "DOI": "10.1/x"])]), l = s.library
    let zotero = try l.store.loadItems().records
    try l.change("A") {
        $0.values["title"] = " New heading "; $0.values["volume"] = ""; $0.values["date"] = "2001年5月"
        $0.creators = [Creator(role: "author", first: " 太郎", last: "山田 "), Creator(role: "author", first: "", last: " ")]
    }
    let e = try l.entry("A")
    #expect(e.edited && e.item.title == "New heading" && e.item.fields["volume"] == nil && e.item.year == 2001)
    #expect(e.item.creators == [Creator(role: "author", first: "太郎", last: "山田")])
    #expect(try l.store.overlay("A").fields?.keys.sorted() == ["date", "title", "volume"])
    let row = try #require(try l.index().rows().first)
    #expect(row.title == "New heading" && row.authors == "山田" && row.year == 2001)
    let searcher = try Searcher(index: l.index(), fullText: l.fullText())
    #expect(try searcher.search(Query("title:heading author:山田太郎 year:2001")).count == 1)
    #expect(try searcher.search(Query("title:old")).isEmpty)
    #expect(try l.store.loadItems().records == zotero)

    // A re-import keeps the edits, and shows Zotero's changes in the fields that were not edited.
    _ = try l.store.replaceZoteroLayer(items: [record("A", ["volume": "7", "issue": "4", "DOI": "10.1/x"])], collections: [], allowMassRemoval: true)
    _ = try l.reindex()
    let f = try l.entry("A").item.fields
    #expect(f["title"] == "New heading" && f["volume"] == nil && f["issue"] == "4")

    // Typing Zotero's value again ends that edit; discarding ends all, and can itself be undone.
    try l.change("A") { $0.values["title"] = "Old title" }
    #expect(try l.store.overlay("A").fields?["title"] == nil)
    let before = try l.discardEdits("A")
    #expect(try !l.entry("A").edited && l.store.loadOverlays().records.isEmpty)
    try l.restoreEdits(before)
    #expect(try l.entry("A").item.year == 2001)
}

@Test func savingWithoutChangesStoresNothing() throws {
    let s = try Shelf([record("A", ["DOI": "10/abc", "extra": "arXiv: 2101.00001"])])
    try s.library.change("A") { _ in }
    #expect(try s.library.store.loadOverlays().records.isEmpty)
}

@Test func editingKeepsMerges() throws {
    let s = try Shelf([record("A"), record("B", ["volume": "9"])]), l = s.library
    try l.merge(["B"], into: "A")
    try l.change("A") { #expect($0.values["volume"] == "9"); $0.values["volume"] = ""; $0.values["title"] = "T" }
    #expect(try l.entry("A").item.fields["volume"] == nil && l.entry("A").merged == ["B"])
    try l.discardEdits("A")
    #expect(try l.entry("A").merged == ["B"] && l.entry("A").item.fields["volume"] == "9")
}

@Test func changedIdentifiersDropAndRepeatTheLookup() async throws {
    let s = try Shelf([record("A", ["DOI": "10.1/x", "extra": "arXiv: 2101.00001"])]), l = s.library
    try l.store.save(Remote(id: "A", query: "10.1/x 2101.00001", doi: "10.1/x", recid: 5, texkey: "K:1", arxiv: "2101.00001", bibtex: "@article{K:1,}"))
    _ = try l.reindex()
    try l.change("A") { $0.values["title"] = "Other" }
    #expect(try l.entry("A").remote?.recid == 5)
    try l.change("A") { $0.values["DOI"] = "https://doi.org/10.2/Y"; $0.values["arXiv"] = "" }
    let e = try l.entry("A")
    #expect(e.remote == nil && e.doi == "10.2/y" && e.arxivID == nil)
    let empty = Lookup(transport: { _ in (Data(#"{"hits":{"hits":[]}}"#.utf8), 200) }, pause: .milliseconds(1))
    #expect(try await l.lookUp(empty) { _, _ in }.asked == 1)
    #expect(try l.store.remote("A")?.query == "10.2/y -")
    #expect(try await l.lookUp(empty) { _, _ in }.asked == 0)
}

@Test func refusesUnusableValues() throws {
    let s = try Shelf([record("A")]), start = try Draft(s.library.entry("A"))
    for (key, value) in [("title", " "), ("date", "soon"), ("DOI", "abc"), ("arXiv", "12")] {
        var d = start
        d.values[key] = value
        #expect(d.problem(comparedTo: start) != nil, "\(key)")
        #expect(throws: TSBibError.self) { try s.library.saveEdits("A", from: start, to: d) }
    }
    #expect(start.problem(comparedTo: start) == nil)
}

@Test(arguments: [("2024-05-14", "2024-05-14"), ("2024", "2024-00-00"), ("08/2009", "2009-08-00"), ("2001年5月3日", "2001-05-03"),
                  ("May 1987", "1987-00-00"), ("2024/13", "2024-00-00"), ("soon", nil), ("", nil)] as [(String, String?)])
func readsTypedDates(text: String, expected: String?) { #expect(Dates.sortable(text) == expected) }
