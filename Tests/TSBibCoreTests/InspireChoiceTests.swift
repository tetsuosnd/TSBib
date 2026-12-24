import Foundation
import Testing
@testable import TSBibCore

private func item(_ id: String, _ title: String, _ fields: [String: String], author: String = "Doe") -> Item {
    var i = SearchFixture.item(id, title: title, file: id + ".pdf", author: author)
    i.fields.merge(fields) { $1 }
    return i
}

/// Paper 5 has no DOI and no arXiv number, 6 has both.
private actor TwoPapers {
    var volume = "7", gone = false
    private(set) var asked: [String] = []
    func revise() { volume = "8" }
    func lose() { gone = true }
    func answer(_ url: URL) -> (Data, status: Int) {
        let u = url.absoluteString.removingPercentEncoding!
        asked.append(u)
        if u.contains("format=bibtex") {
            return (Data(((u.contains("recid:5") ? "@article{Roe:1970aa,\n    volume = \"\(volume)\"\n}\n" : "") + (u.contains("recid:6") ? "@article{Poe:2020bb,\n    title = \"x\"\n}\n" : "")).utf8), 200)
        }
        var hits: [String] = []
        if u.contains("recid:5"), !gone {
            hits.append(#"{"metadata":{"control_number":5,"texkeys":["Roe:1970aa"],"titles":[{"title":"An old paper"}],"authors":[{"full_name":"Roe, Richard"}],"document_type":["article"],"publication_info":[{"journal_title":"Old J.","journal_volume":"\#(volume)","page_start":"1","year":1970}]}}"#)
        }
        if u.contains("recid:6") || u.contains("2002.00002") || u.contains("10.1/six") {
            hits.append(#"{"metadata":{"control_number":6,"texkeys":["Poe:2020bb"],"titles":[{"title":"A <i>new</i> paper"}],"authors":[{"full_name":"Poe, P."}],"document_type":["article"],"dois":[{"value":"10.1/Six"}],"arxiv_eprints":[{"value":"2002.00002"}],"publication_info":[{"journal_title":"New J.","journal_volume":"3","page_start":"9","year":2020}]}}"#)
        }
        return (Data(#"{"hits":{"hits":[\#(hits.joined(separator: ","))]}}"#.utf8), 200)
    }
}

private func files(_ l: Library) throws -> [String: Data] {
    var out: [String: Data] = [:]
    for d in ["local", "remote", "zotero"] {
        let e = FileManager.default.enumerator(at: l.store.url.appending(path: d), includingPropertiesForKeys: nil)!
        for case let f as URL in e where f.pathExtension == "json" { out[f.lastPathComponent + d] = try Data(contentsOf: f) }
    }
    return out
}

@Test func inspireAddressesAreRead() {
    #expect(Library.inspireReference(" https://inspirehep.net/literature/5?ui=1 ") == .inspire(5) && Library.inspireReference("123") == .inspire(123))
    #expect(Library.inspireReference("2002.00002") == .arxiv("2002.00002"))
    for bad in ["", "abc", "https://inspirehep.net/literature/5 https://inspirehep.net/literature/6", "https://inspirehep.net/authors/5", "99999999999999999999999"] {
        #expect(Library.inspireReference(bad) == nil)
    }
}

@Test func recordIsOverwrittenWithTheChosenPaper() async throws {
    // Taken for another paper: every identifier and the abstract are wrong.
    let s = try Shelf([item("A", "Wrong paper", ["DOI": "10.1/six", "extra": "arXiv: 2002.00002", "abstractNote": "Wrong", "volume": "3", "publicationTitle": "New J."]),
                       item("B", "Another", ["DOI": "10.1/b"])])
    let l = s.library, web = TwoPapers(), lookup = Lookup(transport: { await web.answer($0) }, pause: .milliseconds(1))
    _ = try await l.updateFromInspire("A", lookup)
    try l.edit(["A"]) { $0.fields = ["title": "My title", "arXiv": "2002.00002"]; $0.tagChanges = ["t": true] }
    let start = try files(l), old = try l.entry("A")
    #expect(old.remote?.recid == 6)

    let c = try await l.inspireChoice(.inspire(5), for: "A", lookup)
    #expect(try files(l) == start)                 // only looked at
    #expect(c.edits == ["題名"] && c.other == nil && c.texkey == "Roe:1970aa")
    #expect(c.changes(keepingEdits: false).first == .init(label: "題名", old: "My title", new: "An old paper") && !c.changes(keepingEdits: true).contains { $0.label == "題名" })
    let before = try l.apply(c, keepingEdits: false)
    _ = try l.reindex()
    var e = try l.entry("A")
    #expect(e.item.title == "An old paper" && e.doi == nil && e.arxivID == nil && e.item.fields["abstractNote"] == nil && e.item.fields["volume"] == "7")
    #expect(e.item.creators.map(\.displayName) == ["Richard Roe"] && e.item.sortDate?.hasPrefix("1970") == true && BibTeX.entry(e).contains("Roe:1970aa") && e.chosen == 5 && !e.edited)
    #expect(e.item.attachments == old.item.attachments && e.item.tags.map(\.name).contains("t") && e.former.isEmpty)

    // Everything that asks INSPIRE again stays with the choice, although there is no identifier.
    await web.revise()
    guard case .updated(let changed) = try await l.updateFromInspire("A", lookup) else { Issue.record("not found"); return }
    #expect(try Set(changed) == ["巻", "BibTeX"] && l.entry("A").item.fields["volume"] == "8")
    _ = try await l.adoptInspire(lookup) { _, _ in }
    #expect(try l.entry("A").remote?.recid == 5 && l.entry("A").arxivID == nil)
    try FileManager.default.removeItem(at: l.store.remotesURL.appending(path: "A.json"))
    #expect(try await l.lookUp(lookup) { _, _ in }.found == 1)
    #expect(try l.entry("A").item.title == "An old paper")
    #expect(try await l.lookUp(lookup) { _, _ in }.asked == 0)
    // Not found any more: what is known stays.
    await web.lose()
    #expect(try await l.updateFromInspire("A", lookup) == .updated([]))
    #expect(try l.entry("A").item.title == "An old paper")

    try l.undo(before)
    let end = try files(l)      // B has been asked about meanwhile
    #expect(Set(start.keys).union(end.keys).filter { start[$0] != end[$0] } == ["B.jsonremote"])

    // Released: the record's own identifiers count, and nothing of the chosen paper is left.
    try l.apply(c, keepingEdits: false)
    try l.releaseInspire("A")
    e = try l.entry("A")
    #expect(e.item.title == "Wrong paper" && e.remote == nil && e.chosen == nil)
    _ = try await l.updateFromInspire("A", lookup)
    #expect(try l.entry("A").remote?.recid == 6)
}

@Test func choiceKeepsWhatFits() async throws {
    let s = try Shelf([item("A", "An Old Paper", ["abstractNote": "Mine", "volume": "7"], author: "Roe"), item("B", "A new paper", ["DOI": "10.1/six"], author: "Poe"),
                       item("C", "An old paper", ["abstractNote": "Mine"], author: "Someone")])
    let l = s.library, web = TwoPapers(), lookup = Lookup(transport: { await web.answer($0) }, pause: .milliseconds(1))
    try l.edit(["A"]) { $0.fields = ["volume": "77", "DOI": "10.1/zzz"]; $0.ownData = true }
    let c = try await l.inspireChoice(.inspire(5), for: "A", lookup)
    try l.apply(c, keepingEdits: true)
    // The same paper: its own abstract and the edits stay, a number typed earlier does not.
    var e = try l.entry("A")
    #expect(e.item.fields["abstractNote"] == "Mine" && e.item.fields["volume"] == "77" && e.item.fields["publicationTitle"] == "Old J." && e.doi == nil && e.fromInspire)
    // Same title, other authors: not taken for the same.
    #expect(try await l.inspireChoice(.inspire(5), for: "C", lookup).replacing.item.fields["abstractNote"] == nil)

    // Another record is that paper already; an arXiv number or a DOI names it as well.
    for r in [Reference.inspire(6), .arxiv("2002.00002"), .doi("10.1/six")] {
        let d = try await l.inspireChoice(r, for: "A", lookup)
        #expect(d.recid == 6 && d.other?.id == "B")
    }
    await #expect(throws: TSBibError.self) { try await l.inspireChoice(.inspire(404), for: "A", lookup) }

    // Correcting an identifier by hand ends the choice; other edits and taking edits back do not.
    var d = try Draft(l.entry("A"))
    var new = d
    new.values["pages"] = "5"
    try l.saveEdits("A", from: d, to: new)
    try l.discardEdits("A")
    e = try l.entry("A")
    #expect(e.chosen == 5 && !e.edited && e.item.fields["volume"] == "7")
    d = Draft(e); new = d
    new.values["DOI"] = "10.1/six"
    let earlier = try l.saveEdits("A", from: d, to: new)
    #expect(try l.entry("A").chosen == nil && l.entry("A").remote == nil)
    try l.restoreEdits(earlier)
    #expect(try l.entry("A").chosen == 5 && l.entry("A").remote?.recid == 5)

    var x = Overlay(id: "A"), y = Overlay(id: "A")
    x.inspire = 5; y.fields = ["title": "T"]
    #expect(Overlay.combining(x, y)?.inspire == 5)
    y.inspire = 6
    #expect(Overlay.combining(x, y) == nil)
}
