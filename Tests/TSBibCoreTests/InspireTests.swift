import Foundation
import Testing
@testable import TSBibCore

private func item(_ id: String, _ title: String, _ fields: [String: String], type: String = "journalArticle") -> Item {
    var i = SearchFixture.item(id, title: title)
    i.type = type
    i.fields.merge(fields) { $1 }
    return i
}

private let answer = #"""
    {"hits":{"hits":[
    {"metadata":{"control_number":1,"texkeys":["Doe:2000aa"],"dois":[{"value":"10.1/ERR"},{"value":"10.1/One"}],"titles":[{"title":"NMSSM dark matter"}],
     "authors":[{"full_name":"Doe, Jane"},{"full_name":"Roe, R."}],"abstracts":[{"value":"New abstract"}],"document_type":["article"],"imprints":[{"date":"2000-05-06"}],
     "publication_info":[{"journal_title":"Phys.Rev.D","journal_volume":"50","page_start":"100","year":2000},{"journal_title":"Phys.Rev.D","journal_volume":"78","artid":"039903","material":"erratum"}]}},
    {"metadata":{"control_number":2,"titles":[{"title":"Baryon number"}],"authors":[{"full_name":"Doe, Jane"}],"document_type":["article"],
     "publication_info":[{"journal_title":"Usp.Fiz.Nauk","journal_volume":"166","page_start":"493","year":1996},{"journal_title":"Phys.Usp.","journal_volume":"39","page_start":"461","year":1996}]}},
    {"metadata":{"control_number":3,"titles":[{"title":"A TALK ON B-DECAYS"}],"document_type":["article"],"arxiv_eprints":[{"value":"2001.00001"}],"preprint_date":"2020-01"}}
    ]}}
    """#

@Test func recordsTakeOverInspireData() async throws {
    let s = try Shelf([
        item("A", "Next-to-minimal supersymmetric dark matter", ["DOI": "10.1/one", "publicationTitle": "Physical Review D", "volume": "2000", "issue": "7", "language": "en"]),
        item("E", "Erratum: Next-to-minimal supersymmetric dark matter", ["DOI": "10.1/err", "volume": "78", "pages": "039903"]),
        item("F", "Next-to-minimal supersymmetric dark matter", ["volume": "78", "pages": "39903-39904"]),
        item("U", "Electroweak baryon number", ["publicationTitle": "Physics-Uspekhi", "volume": "39", "pages": "461"]),
        item("T", "A Talk on B decays", ["proceedingsTitle": "Proceedings"], type: "conferencePaper"),
        item("N", "Unknown to INSPIRE", ["volume": "1"]),
    ])
    let l = s.library, before = try l.store.loadItems().records
    for (id, n) in [("A", 1), ("E", 1), ("F", 1), ("U", 2), ("T", 3)] {
        try l.store.save(Remote(id: id, query: LibraryStore.signature(l.store.item(id)), recid: n))
    }
    // An edit made earlier stays on top.
    var o = Overlay(id: "U")
    o.fields = ["title": "My title"]
    try l.store.save(o)

    let failing = Lookup(transport: { _ in throw URLError(.notConnectedToInternet) }, pause: .milliseconds(1))
    await #expect(throws: TSBibError.self) { try await l.adoptInspire(failing) { _, _ in } }
    #expect(try l.store.loadRemotes().records.allSatisfy { $0.record == nil })

    let r = try await l.adoptInspire(Lookup(transport: { _ in (Data(answer.utf8), 200) }, pause: .milliseconds(1))) { _, _ in }
    #expect(r.asked == 5 && r.applied == 3 && Set(r.errata) == ["E", "F"] && r.missing.isEmpty)
    #expect(try l.store.loadItems().records == before)

    let a = try l.entry("A"), f = a.item.fields
    #expect(a.fromInspire && f["title"] == "NMSSM dark matter" && f["publicationTitle"] == "Phys.Rev.D" && f["volume"] == "50" && f["pages"] == "100" && f["issue"] == nil)
    #expect(f["DOI"] == "10.1/One" && a.doi == "10.1/one" && f["language"] == "en" && f["abstractNote"] == "New abstract")
    #expect(a.item.creators.map(\.displayName) == ["Jane Doe", "R. Roe"] && a.item.sortDate == "2000-05-06")
    #expect(try l.entry("E").item.title == "Erratum: Next-to-minimal supersymmetric dark matter" && l.entry("F").item.fields["volume"] == "78" && !l.entry("F").fromInspire)
    let u = try l.entry("U").item, t = try l.entry("T").item
    #expect(u.title == "My title" && u.fields["publicationTitle"] == "Phys.Usp." && u.fields["volume"] == "39")
    #expect(t.title == "A Talk on B decays" && t.type == "conferencePaper" && t.fields["proceedingsTitle"] == "Proceedings" && t.arxivID == "2001.00001" && !t.creators.isEmpty)
    // Found by the old title as well as by the new one.
    let search = try Searcher(index: l.index(), fullText: l.fullText())
    #expect(try search.search(Query("title:supersymmetric title:minimal")).contains { $0.itemID == "A" } && search.search(Query("title:NMSSM")).map(\.itemID) == ["A"])

    // Editing works on INSPIRE's values; discarding an edit goes back to them.
    let first = Draft(a)
    var d = first
    d.values["volume"] = "51"
    try l.saveEdits("A", from: first, to: d)
    #expect(try l.entry("A").item.fields["volume"] == "51" && l.store.overlay("A").fields == ["volume": "51"])
    try l.discardEdits("A")
    #expect(try l.entry("A").item.fields["volume"] == "50")
    try l.useOwnData(true, for: "A")
    #expect(try l.entry("A").item.fields["volume"] == "2000" && l.entry("A").item.fields["issue"] == "7")
    try l.useOwnData(false, for: "A")
    #expect(try l.store.loadOverlays().records.map(\.id) == ["U"])
    // Merged into a record without data of its own number, they still count.
    try l.merge(["A"], into: "N")
    _ = try l.reindex()
    #expect(try l.entry("N").item.title == "NMSSM dark matter")
    #expect(try l.dropInspire() == 3 && l.entry("N").item.title == "Unknown to INSPIRE")
}

@Test func onlyIdenticalFilesAreHidden() throws {
    let f = try SearchFixture(), fm = FileManager.default
    let text = "The published version discusses leptogenesis in detail and at length."
    try f.pdf("a.pdf", [text])
    for n in ["b.pdf", "c.pdf"] { try fm.copyItem(at: f.papers.appending(path: "a.pdf"), to: f.papers.appending(path: n)) }
    // Same length, one byte different.
    var bytes = try Data(contentsOf: f.papers.appending(path: "a.pdf"))
    bytes[bytes.count - 1] ^= 1
    try bytes.write(to: f.papers.appending(path: "d.pdf"))
    let support = f.dir.appending(path: "support")
    try Config(library: f.dir.appending(path: "library").path, zoteroData: "", roots: [FileRoot.papers: f.papers.path]).save(to: support)
    let l = try Library(support: support, create: true)
    let items = ["a", "b", "c", "d"].map { SearchFixture.item($0.uppercased(), title: "T", file: $0 + ".pdf") } + [SearchFixture.item("X", title: "Other", file: "a.pdf")]
    _ = try l.store.replaceZoteroLayer(items: items, collections: [], allowMassRemoval: true)
    try l.merge(["B", "C", "D"], into: "A")
    try l.setLabel("雑誌版", of: "FC", owner: "C")
    _ = try l.reindex()

    let r = try l.hideIdenticalFiles()
    #expect(r.records == 1 && r.hidden == 2 && r.skipped == 0)
    let e = try l.entry("A")
    #expect(e.item.attachments.map(\.id) == ["FC", "FD"] && Set(e.removedFiles.map(\.id)) == ["FA", "FB"])      // the labelled one stays
    #expect(try l.entry("X").item.attachments.count == 1 && fm.contentsOfDirectory(atPath: f.papers.path).count == 4)
    #expect(try l.hideIdenticalFiles().hidden == 0)

    // Deleting the one that is shown does not bring its copies up; separating the records does.
    try l.removeFile("FC", from: "C")
    #expect(try l.entry("A").item.attachments.map(\.id) == ["FD"])
    try l.putBackFile(e.item.attachments[0], to: "C")
    try l.unmerge(["C"])
    _ = try l.reindex()
    #expect(try Set(l.entry("A").item.attachments.map(\.id)) == ["FA", "FB", "FD"] && l.entry("C").item.attachments.count == 1)
    try l.merge(["C"], into: "A")
    try l.putBackFile(#require(e.removedFiles.first { $0.id == "FB" }), to: "B")
    _ = try l.reindex()
    #expect(try Set(l.entry("A").item.attachments.map(\.id)) == ["FB", "FC", "FD"])
    #expect(try l.showIdenticalFiles() == 1 && l.entry("A").item.attachments.count == 4)
}

private actor ChangingWeb {
    var journal = "", known = true
    func publish() { journal = #","publication_info":[{"journal_title":"JHEP","journal_volume":"03","artid":"046","year":2021}]"# }
    func forget() { known = false }
    func answer(_ url: URL) -> (Data, status: Int) {
        let u = url.absoluteString.removingPercentEncoding!
        guard known, u.contains("2101.00001") || u.contains("recid:8") else { return (Data((u.contains("bibtex") ? "" : #"{"hits":{"hits":[]}}"#).utf8), 200) }
        if u.contains("format=bibtex") { return (Data("@article{Roe:2021xyz,\n    title = \"{\(journal.isEmpty ? "Preprint" : "Published")}\"\n}\n".utf8), 200) }
        return (Data(#"{"hits":{"hits":[{"metadata":{"control_number":8,"texkeys":["Roe:2021xyz"],"titles":[{"title":"A title"}],"document_type":["article"],"preprint_date":"2021-01","arxiv_eprints":[{"value":"2101.00001"}]\#(journal)}}]}}"#.utf8), 200)
    }
}

@Test func recordsAreBroughtUpToDate() async throws {
    let s = try Shelf([item("A", "A title", ["extra": "arXiv: 2101.00001"], type: "preprint"), item("B", "A title", ["extra": "arXiv: 2101.00001"], type: "preprint"),
                       item("N", "Nothing", [:]), item("X", "Elsewhere", ["DOI": "10.1/x"])])
    let l = s.library, web = ChangingWeb(), lookup = Lookup(transport: { await web.answer($0) }, pause: .milliseconds(1))
    #expect(try await l.updateFromInspire("N", lookup) == .noIdentifier)
    #expect(try await l.updateFromInspire("X", lookup) == .notFound)
    guard case .updated(let first) = try await l.updateFromInspire("A", lookup) else { Issue.record("not found"); return }
    #expect(first.contains("BibTeX") && l.store.remoteExists("B") == false)      // only the one asked for
    #expect(try await l.updateFromInspire("A", lookup) == .updated([]))

    var d = try Draft(l.entry("A"))
    let old = d
    d.values["title"] = "My title"
    try l.saveEdits("A", from: old, to: d)
    try l.merge(["B"], into: "A")
    _ = try l.reindex()
    await web.publish()
    guard case .updated(let c) = try await l.updateFromInspire("A", lookup) else { Issue.record("not found"); return }
    #expect(Set(c) == ["掲載誌", "巻", "ページ", "発行日", "種類", "BibTeX"] || Set(c) == ["掲載誌", "巻", "ページ", "種類", "BibTeX"])
    let e = try l.entry("A")
    #expect(e.item.title == "My title" && e.item.fields["volume"] == "03" && BibTeX.entry(e).contains("Published") && l.store.remoteExists("B"))

    // A paper that is not found any more keeps its data, one by one and in a refresh.
    await web.forget()
    #expect(try await l.updateFromInspire("A", lookup) == .updated([]))
    #expect(try l.entry("A").item.fields["volume"] == "03")
}

@Test func refreshCountsNewlyPublishedPapers() async throws {
    let s = try Shelf([item("A", "A title", ["extra": "arXiv: 2101.00001"], type: "preprint")])
    let web = ChangingWeb(), lookup = Lookup(transport: { await web.answer($0) }, pause: .milliseconds(1))
    #expect(try await s.library.lookUp(lookup) { _, _ in }.published == 0)
    #expect(try await s.library.lookUp(lookup, refresh: true) { _, _ in }.published == 0)
    await web.publish()
    let r = try await s.library.lookUp(lookup, refresh: true) { _, _ in }
    #expect(try r.asked == 1 && r.published == 1 && s.library.entry("A").item.fields["publicationTitle"] == "JHEP" && BibTeX.entry(s.library.entry("A")).contains("Published"))
    #expect(try await s.library.lookUp(lookup, refresh: true) { _, _ in }.asked == 0)
}

private extension LibraryStore {
    func remoteExists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: remotesURL.appending(path: id + ".json").path) }
}
