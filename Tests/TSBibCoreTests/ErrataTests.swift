import Foundation
import Testing
@testable import TSBibCore

private func item(_ id: String, _ title: String, volume: String, pages: String, doi: String) -> Item {
    var i = SearchFixture.item(id, title: title, file: id + ".pdf")
    i.fields.merge(["volume": volume, "pages": pages, "DOI": doi, "publicationTitle": "Phys. Rev. D"]) { $1 }
    return i
}

private let answer = #"""
    {"hits":{"hits":[
    {"metadata":{"control_number":1,"texkeys":["Doe:2000aa"],"dois":[{"value":"10.1/one"},{"value":"10.1/err"}],"titles":[{"title":"Heavy axions"}],"document_type":["article"],
     "publication_info":[{"journal_title":"Phys.Rev.D","journal_volume":"50","page_start":"100","year":2000},{"journal_title":"Phys.Rev.D","journal_volume":"78","artid":"9","material":"erratum"}]}},
    {"metadata":{"control_number":2,"texkeys":["Doe:2001bb"],"dois":[{"value":"10.1/two"},{"value":"10.1/twoerr"}],"titles":[{"title":"Light axions"}],"document_type":["article"],
     "publication_info":[{"journal_title":"Phys.Rev.D","journal_volume":"60","page_start":"200","year":2001},{"journal_title":"Phys.Rev.D","journal_volume":"61","artid":"8","material":"erratum"}]}}
    ]}}
    """#

private func fixture() async throws -> (Shelf, Lookup) {
    let s = try Shelf([
        item("A1", "Heavy axions", volume: "50", pages: "100", doi: "10.1/one"),
        item("A2", "Erratum: Heavy axions [Phys. Rev. D 50, 100]", volume: "78", pages: "9", doi: "10.1/err"),
        item("B1", "Publisher’s Note: Light axions", volume: "61", pages: "8", doi: "10.1/twoerr"),
        item("X", "Something else", volume: "1", pages: "1", doi: "10.1/x"),
    ])
    let l = s.library, text = try l.fullText().db
    for (n, (id, pages, page)) in [("A1", 12, "Heavy axions. An erratum"), ("A2", 1, "PHYSICAL REVIEW D 78 Errata Erratum: Heavy axions"),
                                  ("B1", 1, "Publisher’s Note: Light axions"), ("X", 3, "Something else")].enumerated() {
        let key = try l.store.item(id).attachments[0].textKey!
        try text.prepare("INSERT INTO docs VALUES (?,?,'ok',?,1,10)").run(.int(n + 1), .text(id), .int(pages))
        try text.prepare("INSERT INTO files VALUES (?,1,1,?)").run(.text(key), .int(n + 1))
        try text.prepare("INSERT INTO pageText VALUES (?,?)").run(.int((n + 1) << FullText.pageBits), .text(page))
    }
    for (id, n) in [("A1", 1), ("A2", 1), ("B1", 2)] {
        try l.store.save(Remote(id: id, query: LibraryStore.signature(l.store.item(id)), recid: n))
    }
    #expect(throws: TSBibError.self) { try l.errata() }      // nothing known from INSPIRE yet
    let lookup = Lookup(transport: { _ in (Data(answer.utf8), 200) }, pause: .milliseconds(1))
    _ = try await l.adoptInspire(lookup) { _, _ in }
    return (s, lookup)
}

@Test func errataJoinTheirPapers() async throws {
    let (s, lookup) = try await fixture(), l = s.library
    try l.markDistinct(["A1", "A2", "X"])
    let before = try l.store.loadOverlays().records, remotes = try l.store.loadRemotes().records

    let plan = try l.errata()
    #expect(plan.map(\.primary) == ["A1", "B1"] && plan.map(\.describesPaper) == [false, true] && plan[0].joined.map(\.id) == ["A2"])
    #expect(try l.store.loadOverlays().records == before)      // only a plan so far

    #expect(try await l.joinErrata(lookup).count == 2)
    #expect(try s.ids() == ["A1", "B1", "X"] && l.errata().isEmpty)
    let a = try l.entry("A1"), b = try l.entry("B1")
    #expect(a.item.fields["volume"] == "50" && a.item.attachments.map(\.label) == [nil, "正誤表"] && a.merged == ["A2"])
    #expect(b.item.title == "Light axions" && b.item.fields["volume"] == "60" && b.item.fields["pages"] == "200" && b.item.fields["DOI"] == "10.1/two" && b.item.attachments[0].label == "正誤表")
    #expect(BibTeX.key(b).isEmpty == false && b.remote?.texkey == "Doe:2001bb")
    #expect(try l.store.overlay("X").distinctFrom == ["A1", "A2"] && l.store.overlay("A1").distinctFrom == ["X"])
    // Fetching everything anew does not bring the erratum's data back.
    _ = try await l.adoptInspire(lookup) { _, _ in }
    #expect(try l.entry("B1").item.fields["volume"] == "60")

    try l.setTag(["A2"], "later", true)
    #expect(try l.separateErrata() > 0 && !l.canSeparateErrata)
    try l.setTag(["A2"], "later", false)
    #expect(try s.ids() == ["A1", "A2", "B1", "X"] && l.store.loadOverlays().records == before && l.store.loadRemotes().records == remotes)
}

@Test func paperReplacesErratumAsMainRecord() async throws {
    let (s, lookup) = try await fixture(), l = s.library
    try l.merge(["A1"], into: "A2")
    _ = try l.reindex()
    #expect(try l.errata()[0].primaryChanged)
    _ = try await l.joinErrata(lookup)
    let a = try l.entry("A1")
    #expect(try s.ids() == ["A1", "B1", "X"] && a.item.title == "Heavy axions" && a.item.attachments.map(\.label) == [nil, "正誤表"])
    _ = try l.separateErrata()
    #expect(try s.ids() == ["A2", "B1", "X"])
}

@Test func erratumIsNotSuggestedAsTheOneToKeep() async throws {
    let (s, _) = try await fixture(), l = s.library
    let g = try #require(try s.groups().first)
    #expect(g.ids == ["A1", "A2"] && g.evidence.contains(.erratum) && !g.certain)
    #expect(try l.mergeOrder(["A2", "A1"]) == ["A1", "A2"])
    try l.labelErrata(["A1", "A2"])
    #expect(try l.store.overlay("A1").isEmpty && l.store.overlay("A2").labels?.values.first == "正誤表")
    #expect(!Errata.isNotice(title: "Flavour-dependent correction to refraction") && Errata.isNotice(title: "Addendum to: “X”"))
    #expect(!Errata.isNotice(firstPage: "Complete set of rules – erratum", pages: 48))
}
