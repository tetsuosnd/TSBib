import Foundation
import Testing
@testable import TSBibCore

private func item(_ id: String, tags: [String] = [], collections: [String] = [], note: String? = nil) -> Item {
    var i = SearchFixture.item(id, title: "Title \(id)", note: note)
    i.tags = tags.map { Tag(name: $0, automatic: true) }
    i.collections = collections
    return i
}

@Test func collectionsAreMadeAndFilled() throws {
    let items = [item("A", collections: ["C1"]), item("B")], s = try Shelf(items), l = s.library
    let n = try l.createCollection(" New ", in: "C1")
    #expect(throws: TSBibError.self) { try l.createCollection("  ") }
    #expect(throws: TSBibError.self) { try l.createCollection("x", in: "none") }
    #expect(try l.setMembership(["A", "B"], in: n, true) == ["A", "B"] && l.setMembership(["A", "B"], in: "C1", true) == ["B"])
    try l.renameCollection("C1", to: "First")
    _ = try l.reindex()
    var tree = try l.index().collectionTree()
    #expect(tree.map(\.name) == ["First", "Two"] && tree[0].children?.map(\.name) == ["New"] && tree[0].count == 2)
    #expect(try l.index().members()[n] == ["A", "B"])

    // Zotero's collections and records come again; what was done here stays.
    _ = try l.store.replaceZoteroLayer(items: items, collections: [Collection(id: "C1", name: "One"), Collection(id: "C2", name: "Two")], allowMassRemoval: true)
    #expect(try l.store.shownCollections().records.first { $0.id == "C1" }?.name == "First" && l.store.loadItems().records == items)

    // Out again: nothing is stored about B, and for A that it is not in Zotero's collection.
    try l.setMembership(["A", "B"], in: "C1", false); try l.setMembership(["A", "B"], in: n, false)
    #expect(try l.store.overlay("B").isEmpty && l.store.overlay("A").collectionChanges == ["C1": false] && l.entry("A").item.collections.isEmpty)
    try l.setMembership(["A"], in: "C1", true)
    #expect(try l.store.overlay("A").isEmpty)

    #expect(throws: TSBibError.self) { try l.moveCollection("C1", into: n) }
    try l.moveCollection("C2", into: n)
    #expect(try l.store.shownCollections().records.first { $0.id == "C2" }?.parent == n)
    // Deleting takes the inner ones along, and undoing brings all back.
    let before = try l.collectionChange("C1")
    try l.deleteCollection("C1")
    #expect(try l.store.shownCollections().records.isEmpty && l.entry("A").item.collections == ["C1"])
    try l.setCollectionChange(before, for: "C1")
    #expect(try l.store.shownCollections().records.count == 3)
    // Both Macs moved one into the other: neither gets lost.
    try l.setCollectionChange(Collection(id: "C1", name: "One", parent: "C2"), for: "C1")
    try l.setCollectionChange(Collection(id: "C2", name: "Two", parent: "C1"), for: "C2")
    _ = try l.reindex()
    tree = try l.index().collectionTree()
    #expect(tree.count == 1 && tree[0].children?.contains { ["One", "Two"].contains($0.name) } == true)
}

@Test func tagsAndNotesAreChanged() throws {
    let items = [item("A", tags: ["x", "y"], note: "<p>first <b>note</b></p>"), item("B", tags: ["z"], collections: ["C2"], note: "<p>second</p>")], s = try Shelf(items), l = s.library
    try l.merge(["B"], into: "A")
    _ = try l.reindex()
    try l.setTag(["A"], "x", false); try l.setTag(["A"], "z", false); try l.setTag(["A"], " neu ", true)
    try l.setMembership(["A"], in: "C2", false)
    var e = try l.entry("A")
    #expect(e.item.tags.map(\.name) == ["y", "neu"] && e.item.collections.isEmpty)
    // Each note belongs to the record it came with.
    try l.saveNote("changed <1>\nline & two", note: "NB", of: "A")
    let n = try l.saveNote("mine about axions", of: "A")
    e = try l.entry("A")
    #expect(e.item.notes.map(\.id) == ["NA", n, "NB"] && e.owners["NB"] == "B" && e.owners[n] == "A")
    #expect(SearchText.readableNote(e.item.notes[2].html) == "changed <1>\nline & two" && !SearchText.isFormatted(e.item.notes[2].html) && SearchText.isFormatted(e.item.notes[0].html))
    _ = try l.reindex()
    let search = try Searcher(index: l.index(), fullText: l.fullText())
    #expect(try search.search(Query("axions")).map(\.itemID) == ["A"] && search.search(Query("second")).isEmpty && search.search(Query("neu")).count == 1)

    let before = try l.store.overlay("A")
    try l.removeNote("NA", of: "A"); try l.removeNote(n, of: "A")
    #expect(try l.entry("A").item.notes.map(\.id) == ["NB"] && l.store.overlay("A").notes == nil)
    try l.restoreNotes(before)
    #expect(try l.entry("A").item.notes.count == 3)
    #expect(throws: TSBibError.self) { try l.saveNote(" ", of: "A") }
    #expect(throws: TSBibError.self) { try l.saveNote("x", note: "nothing", of: "A") }

    // Separated again, B has its own tag and collection, and keeps its changed note.
    try l.unmerge(["B"])
    _ = try l.reindex()
    #expect(try l.entry("B").item.tags.map(\.name) == ["z"] && l.entry("B").item.collections == ["C2"] && l.entry("B").item.notes[0].html.contains("&lt;1&gt;"))
    #expect(try l.store.loadItems().records == items)
}

@Test func anyRecordCanBeDeleted() throws {
    let items = [item("A"), item("B"), item("C")], s = try Shelf(items), l = s.library
    try l.merge(["B"], into: "A")
    try l.deleteRecords(["A"])
    #expect(try s.ids() == ["C"] && l.store.deletedRecords().map(\.id) == ["A"] && l.store.deletedRecords()[0].title == "Title A")
    _ = try l.store.replaceZoteroLayer(items: items, collections: [], allowMassRemoval: true)
    #expect(try s.ids() == ["C"])
    try l.restoreRecords(["A"])
    #expect(try s.ids() == ["A", "C"] && l.entry("A").merged == ["B"] && l.store.deletedRecords().isEmpty && l.store.overlay("A").isEmpty)
}

@Test func curationOnBothMacsIsCombined() {
    func note(_ id: String, _ t: String) -> Note { Note(id: id, html: t, tags: [], dateAdded: "1", dateModified: "1") }
    var a = Overlay(id: "A"), b = a
    a.collectionChanges = ["C1": true]; a.tagChanges = ["x": true]; a.notes = [note("1", "one")]; a.removedNotes = ["p"]
    b.collectionChanges = ["C2": false]; b.tagChanges = ["x": true]; b.notes = [note("2", "two")]; b.removedNotes = ["q"]; b.deleted = true
    let c = Overlay.combining(a, b)
    #expect(c?.collectionChanges == ["C1": true, "C2": false] && c?.notes?.map(\.id) == ["1", "2"] && c?.removedNotes == ["p", "q"] && c?.deleted == true)
    #expect(c.map { $0.summary.count == 5 } == true)
    b.notes = [note("1", "other")]
    #expect(Overlay.combining(a, b) == nil)
    b.notes = nil; b.collectionChanges = ["C1": false]
    #expect(Overlay.combining(a, b) == nil)
}
