import Foundation
import Testing
@testable import TSBibCore

/// A library made of hand-written records, without Zotero.
final class Shelf {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tsbib-shelf-\(UUID().uuidString)")
    let library: Library
    init(_ items: [Item]) throws {
        let support = dir.appending(path: "support")
        try Config(library: dir.appending(path: "library").path, zoteroData: "", roots: [:]).save(to: support)
        library = try Library(support: support, create: true)
        _ = try library.store.replaceZoteroLayer(items: items, collections: [Collection(id: "C1", name: "One"), Collection(id: "C2", name: "Two")], allowMassRemoval: true)
        _ = try library.reindex()
    }
    deinit { try? FileManager.default.removeItem(at: dir) }
    func groups() throws -> [DuplicateGroup] {
        try library.refreshIndexIfNeeded()
        return try Searcher(index: library.index(), fullText: library.fullText()).duplicates(distinct: library.distinctPairs())
    }
    func ids() throws -> [String] {
        try library.refreshIndexIfNeeded()
        return try library.index().db.query("SELECT id FROM items ORDER BY id") { $0.text(0)! }
    }
}

private func paper(_ id: String, _ title: String, _ fields: [String: String] = [:], type: String = "journalArticle",
                   author: String = "Weinberg", year: String = "1987", note: String? = nil, collections: [String] = []) -> Item {
    var i = SearchFixture.item(id, title: title, file: id + ".pdf", author: author, year: year, note: note)
    i.fields.merge(fields) { $1 }
    i.type = type
    i.collections = collections
    return i
}

@Test func findsDuplicateGroups() throws {
    let s = try Shelf([
        paper("A1", "Complex <i>effective</i> potentials", ["DOI": "10.1/X"]), paper("A2", "Complex Effective Potentials", ["DOI": "https://doi.org/10.1/x", "volume": "3"]),
        paper("B1", "Same work, other data", ["extra": "arXiv: 2301.00001"]), paper("B2", "Erratum: same work", ["extra": "arXiv: 2301.00001"]),
        paper("C1", "A sufficiently long title"), paper("C2", "A Sufficiently Long Title."), paper("C3", "A sufficiently long title", year: "1999"),
        paper("D1", "Dark matter"), paper("D2", "Dark matter"),
    ])
    let g = try s.groups()
    #expect(Set(g.map { Set($0.ids) }) == [["A1", "A2"], ["B1", "B2"], ["C1", "C2"]])
    #expect(g[0].ids == ["A2", "A1"] && g[0].certain && g[0].evidence == [.doi, .title])
    #expect(g.dropFirst().allSatisfy { !$0.certain })
    #expect(g.first { $0.ids.contains("B1") }?.evidence == [.arxiv, .erratum])

    try s.library.markDistinct(["B1", "B2"])
    #expect(try s.groups().count == 2)
    try s.library.markDistinct(["B1", "B2"], false)
    #expect(try s.groups().count == 3)
}

@Test func distinctSplitsOnlyThatPair() throws {
    let s = try Shelf([paper("A", "One", ["DOI": "10.1/x"]), paper("B", "One", ["DOI": "10.1/x"]), paper("C", "Two", ["DOI": "10.1/x"])])
    try s.library.markDistinct(["A", "C"]); try s.library.markDistinct(["B", "C"])
    #expect(try s.groups().map { Set($0.ids) } == [["A", "B"]])
}

@Test func mergeCombinesAndCanBeUndone() throws {
    let a = paper("A", "Title", ["volume": "1"], note: "<p>first</p>", collections: ["C1"])
    let b = paper("B", "Other title", ["volume": "2", "abstractNote": "text"], note: "<p>second</p>", collections: ["C2"])
    let s = try Shelf([a, b, paper("C", "Third")])
    let before = try s.library.store.loadItems().records
    try s.library.merge(["B", "C"], into: "A")
    #expect(try s.ids() == ["A"])
    let e = try s.library.entry("A")
    #expect(e.merged == ["B", "C"] && e.item.fields["volume"] == "1" && e.item.fields["abstractNote"] == "text")
    #expect(e.item.attachments.count == 3 && e.item.notes.count == 2 && e.item.collections == ["C1", "C2"])
    #expect(try s.library.index().members()["C2"] == ["A"])
    #expect(try s.library.store.loadItems().records == before)      // the Zotero layer is untouched

    // Turning the group round, then taking one record out again.
    try s.library.merge(["A"], into: "B")
    #expect(try s.ids() == ["B"])
    try s.library.unmerge(["C"])
    #expect(try s.ids() == ["B", "C"])
    try s.library.unmerge(["A"])
    #expect(try s.ids() == ["A", "B", "C"])
    #expect(try s.library.store.loadOverlays().records.isEmpty)
}

@Test func mergeSurvivesReimportAndLosesNothingWhenPrimaryGoes() throws {
    let items = [paper("A", "Title"), paper("B", "Title")]
    let s = try Shelf(items)
    try s.library.merge(["B"], into: "A")
    _ = try s.library.store.replaceZoteroLayer(items: items, collections: [], allowMassRemoval: true)
    _ = try s.library.reindex()
    #expect(try s.ids() == ["A"])
    _ = try s.library.store.replaceZoteroLayer(items: [items[1]], collections: [], allowMassRemoval: true)
    _ = try s.library.reindex()
    #expect(try s.ids() == ["B"])
}

@Test func mergeLoopsHideNothing() throws {
    let s = try Shelf([paper("A", "Title"), paper("B", "Title")])
    for (x, y) in [("A", "B"), ("B", "A")] {      // as two Macs editing at once could produce
        var o = Overlay(id: x); o.mergedInto = y; try s.library.store.save(o)
    }
    _ = try s.library.reindex()
    #expect(try s.ids() == ["A", "B"])
}

/// Stands in for doi.org and INSPIRE.
private actor FakeWeb {
    var urls: [String] = []
    var failures = 1
    func answer(_ url: URL) -> (Data, status: Int) {
        let u = url.absoluteString.removingPercentEncoding!
        urls.append(u)
        if failures > 0 { failures -= 1; return (Data(), 429) }
        if u.contains("doi.org/api/handles/10/abc") {
            return (Data(#"{"responseCode":1,"values":[{"type":"HS_ALIAS","data":{"format":"string","value":"10.1/FULL"}}]}"#.utf8), 200)
        }
        if u.contains("doi.org") { return (Data(), 404) }
        if u.contains("format=bibtex") { return (Data("@article{Doe:2020abc,\n    title = \"{T}\"\n}\n\n@article{Roe:2021xyz,\n    title = \"{U}\"\n}\n".utf8), 200) }
        if u.contains("bad") { return (Data(), 400) }
        var hits: [String] = []
        if u.contains("10.1/full") {
            hits.append(#"{"metadata":{"control_number":7,"texkeys":["Doe:2020abc"],"dois":[{"value":"10.1/FULL"}],"publication_info":[{"journal_title":"Phys.Rev.D","journal_volume":"9","page_start":"1","page_end":"8","year":2020}]}}"#)
        }
        if u.contains("2101.00001") {
            hits.append(#"{"metadata":{"control_number":8,"texkeys":["Roe:2021xyz"],"arxiv_eprints":[{"value":"2101.00001"}],"dois":[{"value":"10.48550/arXiv.2101.00001"},{"value":"10.2/pub"}],"publication_info":[{"journal_title":"JHEP","journal_volume":"03","artid":"046","year":2021}]}}"#)
        }
        return (Data("{\"hits\":{\"hits\":[\(hits.joined(separator: ","))],\"total\":\(hits.count)}}".utf8), 200)
    }
}

@Test func lookupResolvesMatchesAndCaches() async throws {
    let s = try Shelf([
        paper("A", "Complex potentials here", ["DOI": "10/ABC"]), paper("B", "Complex potentials here", ["DOI": "10.1/full"]),
        paper("P", "A preprint", ["DOI": "10.48550/arXiv.2101.00001", "extra": "arXiv: 2101.00001", "publicationTitle": "arXiv:2101.00001 [hep-ph]"], type: "preprint"),
        paper("X", "Gone", ["DOI": "10/gone"]), paper("Y", "Rejected", ["DOI": "10.9/bad\"doi"]), paper("Z", "No identifier"),
    ])
    let web = FakeWeb()
    let lookup = Lookup(transport: { await web.answer($0) }, pause: .milliseconds(1))
    let r = try await s.library.lookUp(lookup) { _, _ in }
    #expect(r.asked == 5 && r.found == 3 && r.resolved == 1 && r.unresolved == ["10/gone"])
    #expect(await web.urls.allSatisfy { !$0.contains("Complex") && !$0.contains("A preprint") })

    // The short and the full DOI are now known to be the same paper.
    let g = try s.groups()
    #expect(g.count == 1 && Set(g[0].ids) == ["A", "B"] && g[0].certain && g[0].evidence.contains(.inspire))
    #expect(try BibTeX.entry(s.library.entry("A")).hasPrefix("@article{Doe:2020abc,"))
    #expect(try BibTeX.file([s.library.entry("A"), s.library.entry("B")]).components(separatedBy: "@article").count == 2)

    // The journal reference is taken over; with the record's own data it is offered instead.
    #expect(try s.library.entry("P").item.fields["volume"] == "03" && s.library.entry("P").item.type == "journalArticle")
    try s.library.useOwnData(true, for: "P")
    let p = try s.library.entry("P"), j = try #require(p.publicationUpdate)
    #expect(j.text == "JHEP 03 (2021) 046" && j.doi == "10.2/pub")
    #expect(try s.library.entry("A").item.fields["volume"] == "9" && s.library.entry("A").publicationUpdate == nil)
    try s.library.applyPublication([(id: "P", journal: j)])
    try s.library.refreshIndexIfNeeded()
    let q = try s.library.entry("P")
    #expect(q.item.type == "journalArticle" && q.item.fields["volume"] == "03" && q.publicationUpdate == nil && q.arxivID == "2101.00001" && q.doi == "10.2/pub")
    try s.library.discardEdits("P")
    #expect(try s.library.entry("P").item.type == "preprint")

    let count = await web.urls.count
    #expect(try await s.library.lookUp(lookup) { _, _ in }.asked == 0)
    #expect(await web.urls.count == count)
}

@Test func networkFailureStoresNothing() async throws {
    let s = try Shelf([paper("A", "T", ["DOI": "10.1/x"])])
    await #expect(throws: TSBibError.self) {
        try await s.library.lookUp(Lookup(transport: { _ in throw URLError(.notConnectedToInternet) }, pause: .milliseconds(1))) { _, _ in }
    }
    #expect(try s.library.store.loadRemotes().records.isEmpty)
}

@Test func generatedBibTeX() {
    var i = paper("ABCD1234", "Über <i>B</i> decays & 100% of $\\tau_1$", ["pages": "12-34", "publicationTitle": "Phys. Lett.", "volume": "5", "DOI": "10.1/x_y"], author: "Fernández")
    i.creators.append(Creator(role: "author", first: nil, last: "ATLAS Collaboration"))
    let t = BibTeX.entry(Entry(item: i, remote: nil, merged: []))
    #expect(t.hasPrefix("@article{Fernandez:1987abcd,"))
    #expect(t.contains(#"author = "Fern{\'a}ndez, A and {ATLAS Collaboration}""#))
    #expect(t.contains(#"title = "{{\"U}ber B decays \& 100\% of $\tau_1$}""#))
    #expect(t.contains(#"pages = "12--34""#) && t.contains(#"doi = "10.1/x_y""#))
}
