import Foundation
import Testing
@testable import TSBibCore

@Test(arguments: [
    ("https://inspirehep.net/literature/1124337", Reference.inspire(1124337)),
    ("https://inspirehep.net/literature/1124337?ui-citation-summary=true#x", .inspire(1124337)),
    ("https://arxiv.org/abs/1207.7214v2", .arxiv("1207.7214")), ("https://www.arxiv.org/pdf/1207.7214.pdf", .arxiv("1207.7214")),
    ("arXiv: hep-ph/9905221 [hep-ph]", .arxiv("hep-ph/9905221")), ("https://arxiv.org/abs/math.AG/0601001", .arxiv("math.ag/0601001")),
    ("2401.07838", .arxiv("2401.07838")), ("https://doi.org/10.48550/arXiv.2401.07838", .arxiv("2401.07838")),
    ("doi: 10.1103/PhysRevD.98.030001.", .doi("10.1103/physrevd.98.030001")), ("https://doi.org/10.1007/JHEP06%282014%29079", .doi("10.1007/jhep06(2014)079")),
    ("https://journals.aps.org/prd/abstract/10.1103/PhysRevD.98.030001", .doi("10.1103/physrevd.98.030001")),
    ("https://iopscience.iop.org/article/10.1088/1475-7516/2021/05/048/pdf", .doi("10.1088/1475-7516/2021/05/048")),
    ("https://link.springer.com/content/pdf/10.1007/JHEP06(2014)079.pdf?x=1", .doi("10.1007/jhep06(2014)079")), ("https://doi.org/10/abc", .doi("10/abc")),
])
func readsReferences(_ text: String, _ expected: Reference) {
    let r = Reference.parse(text)
    #expect(r.found == [expected] && r.unknown.isEmpty)
}

@Test func separatesSeveralReferences() {
    let r = Reference.parse("1207.7214\nhttps://arxiv.org/abs/1207.7214, 10.1/x hello https://example.org/10")
    #expect(r.found == [.arxiv("1207.7214")] && r.unknown == ["10.1/x", "hello", "https://example.org/10"])
}

actor Web {
    var urls: [String] = []
    static let pdf = Data("%PDF-1.4 journal".utf8)
    func answer(_ url: URL) -> (Data, status: Int) {
        let u = url.absoluteString.removingPercentEncoding!
        urls.append(u)
        func ok(_ s: String) -> (Data, status: Int) { (Data(s.utf8), 200) }
        if u.contains("format=bibtex") { return ok("@article{Doe:2020abc,\n    title = \"{T}\"\n}\n") }
        if u.contains("inspirehep.net") {
            guard u.contains("recid:7") || u.contains("2001.00001") || u.contains("10.1103/one") else { return ok(#"{"hits":{"hits":[]}}"#) }
            return ok(#"""
                {"hits":{"hits":[{"metadata":{"control_number":7,"texkeys":["Doe:2020abc"],"dois":[{"value":"10.1103/One"}],"arxiv_eprints":[{"value":"2001.00001"}],
                "titles":[{"title":"<math>x</math>"},{"title":"A paper","source":"arXiv"}],"abstracts":[{"value":"Long","source":"APS"},{"value":"Short","source":"arXiv"}],
                "authors":[{"full_name":"Doe, Jane A."},{"full_name":"Boss, B.","inspire_roles":["supervisor"]}],"collaborations":[{"value":"BIG"}],"document_type":["article"],
                "imprints":[{"date":"2020-03-04"}],"publication_info":[{"journal_title":"Phys.Rev.D","journal_volume":"9","page_start":"1","page_end":"8","year":2020}]}}]}}
                """#)
        }
        if u.contains("export.arxiv.org") {
            return ok("""
                <feed xmlns="http://www.w3.org/2005/Atom">\(u.contains("2002.00002") ? """
                <entry><id>http://arxiv.org/abs/2002.00002v1</id><title>Only on
                  arXiv</title><summary> S </summary><published>2020-02-03T00:00:00Z</published><author><name>Ann B. Lee</name></author></entry>
                """ : "")</feed>
                """)
        }
        if u == "https://doi.org/10.5555/three" {
            return ok(#"{"type":"book-chapter","title":"Chapter","container-title":["Book"],"page":"1-9","DOI":"10.5555/THREE","issued":{"date-parts":[[2011,5]]},"author":[{"family":"湯川","given":"秀樹"},{"literal":"Some Group"}]}"#)
        }
        if u.contains("api.crossref.org/works/10.5555/THREE") {
            return ok(#"{"message":{"link":[{"URL":"https://api.elsevier.com/x.pdf","content-type":"application/pdf"},{"URL":"http://pub.example/three.pdf","content-type":"unspecified"}]}}"#)
        }
        if u == "https://arxiv.org/pdf/2001.00001" { return ok("%PDF-1.4 preprint") }
        if u == "https://link.aps.org/pdf/10.1103/One" { return (Self.pdf, 200) }
        if u == "https://pub.example/three.pdf" { return ok("<!DOCTYPE html> please buy") }
        return (Data(), 404)
    }
}

@Test func papersAreAddedFromReferences() async throws {
    let s = try Shelf([SearchFixture.item("A", title: "Old")]), l = s.library
    try LibraryStore.encode(Remote(id: "A", query: "- -", recid: 99)).write(to: l.store.remotesURL.appending(path: "A.json"))
    let web = Web(), lookup = Lookup(transport: { await web.answer($0) }, pause: .milliseconds(1))
    // The same paper three times, one already there, one each from arXiv and doi.org, one unknown.
    let r = try await l.add([.arxiv("2001.00001"), .inspire(7), .doi("10.1103/one"), .inspire(99), .arxiv("2002.00002"), .doi("10.5555/three"), .doi("10.5555/none")],
                            collection: "C1", lookup: lookup)
    #expect(r.added.count == 3 && r.existing == [r.added[0], r.added[0], "A"] && r.problems.count == 1 && r.withoutPDF == Array(r.added[1...]))

    let one = try l.entry(r.added[0]), f = one.item.fields
    #expect(f["title"] == "A paper" && f["abstractNote"] == "Short" && f["publicationTitle"] == "Phys.Rev.D" && f["volume"] == "9" && f["pages"] == "1-8")
    #expect(one.item.type == "journalArticle" && one.item.sortDate == "2020-03-04" && one.item.collections == ["C1"])
    #expect(one.item.creators.map(\.displayName) == ["Jane A. Doe", "BIG Collaboration"])
    #expect(one.doi == "10.1103/one" && one.arxivID == "2001.00001" && one.remote?.recid == 7 && BibTeX.entry(one).hasPrefix("@article{Doe:2020abc,"))
    try #require(one.item.attachments.map(\.label) == ["arXiv 版", "雑誌版"] && one.item.attachments.map(\.fileName) == ["Doe and BIG Collaboration-A paper.pdf", "Doe and BIG Collaboration-A paper (雑誌版).pdf"])
    #expect(try Data(contentsOf: #require(l.url(of: one.item.attachments[1]))) == Web.pdf)

    let two = try l.entry(r.added[1]).item, three = try l.entry(r.added[2]).item
    #expect(two.title == "Only on arXiv" && two.type == "preprint" && two.creators == [Creator(role: "author", first: "Ann B.", last: "Lee")] && two.sortDate == "2020-02-03")
    #expect(three.type == "bookSection" && three.fields["bookTitle"] == "Book" && three.sortDate == "2011-05-00" && three.creators.map(\.last) == ["湯川", "Some Group"] && three.attachments.isEmpty)
    let asked = await web.urls
    #expect(asked.contains("https://pub.example/three.pdf") && !asked.contains { $0.contains("elsevier") })

    // Nothing is fetched twice, and a lookup has nothing left to ask for the first.
    let again = try await l.fetchPDFs(for: r.added[0], lookup: lookup)
    #expect(r.withoutPDF.count == 2 && again.added.isEmpty && again.present == ["arXiv 版", "雑誌版"])
    try l.setLabel(nil, of: one.item.attachments[1].id, owner: r.added[0])
    #expect(try await l.fetchPDFs(for: r.added[0], lookup: lookup).added.isEmpty)      // recognised by its content
    #expect(try await l.lookUp(lookup) { _, _ in }.asked == 0)
}

@Test func pagesFromTheBrowserAreUnderstood() {
    func read(_ page: String, doi: String = "", arxiv: String = "") -> Reference? {
        func e(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! }
        return BrowserButton.reference(from: URL(string: "tsbib://add?url=\(e(page))&doi=\(e(doi))&arxiv=\(e(arxiv))")!)
    }
    #expect(read("https://inspirehep.net/literature/1124337?ui-citation-summary=true") == .inspire(1124337))
    #expect(read("https://arxiv.org/abs/hep-ph/0605281v2", doi: "10.1088/1126-6708/2006/09/010", arxiv: "hep-ph/0605281") == .arxiv("hep-ph/0605281"))
    #expect(read("https://www.sciencedirect.com/science/article/pii/S037026931200857X", doi: "10.1016/j.physletb.2012.08.020") == .doi("10.1016/j.physletb.2012.08.020"))
    #expect(read("https://link.springer.com/article/10.1007/JHEP09(2012)001?x=1#Sec2", doi: " doi:10.1007/JHEP09(2012)001 ") == .doi("10.1007/jhep09(2012)001"))
    #expect(read("https://journals.aps.org/prd/abstract/10.1103/PhysRevD.36.2474") == .doi("10.1103/physrevd.36.2474"))
    #expect(read("https://example.org/paper", doi: "urn:something", arxiv: "2101.00001") == .arxiv("2101.00001"))
    #expect(read("https://example.org/") == nil && read("") == nil)
    for bad in ["tsbib://remove?url=https%3A%2F%2Farxiv.org%2Fabs%2F2101.00001", "https://add?url=2101.00001", "tsbib://add", "tsbib:add?doi=10.1/x"] {
        #expect(BrowserButton.reference(from: URL(string: bad)!) == nil)
    }
    #expect(!BrowserButton.bookmark.contains("\n") && BrowserButton.setupPage.contains("href=\"javascript:void("))
}
