import Foundation
import Testing
@testable import TSBibCore

@Test func deletedRecordsAreErased() throws {
    let s = try Bin(), l = s.l, fm = FileManager.default
    try l.merge(["B"], into: "A")
    try l.saveNote("A note", note: nil, of: "A")
    try l.store.save(Remote(id: "A", query: "x"))
    _ = try l.reindex()
    #expect(throws: TSBibError.self) { try l.purgePlan(["A"]) }          // only what has been deleted
    #expect(try l.purgePlan().records.isEmpty)
    try l.deleteRecords(["A"])
    _ = try l.reindex()
    let before = try s.state()

    let plan = try l.purgePlan(["A"])
    #expect(plan.records.map(\.id) == ["A"] && plan.records[0].merged == ["B"] && plan.files.count == 3 && plan.size == 23 && plan.skipped.isEmpty && plan.kept.isEmpty)
    #expect(try s.state() == before)
    // All or nothing, whichever file cannot be moved.
    for bad in ["Title B", "A.json", "B.json"] {
        #expect(throws: TSBibError.self) { try l.purge(plan, trash: s.trash(refusing: bad)) }
        #expect(try s.state() == before)
    }

    let gone = try l.purge(plan, trash: s.trash())
    _ = try l.reindex()
    #expect(try l.store.deletedRecords().isEmpty && l.store.loadAllItems().records.map(\.id) == ["C"] && s.names() == ["Yamada-Title C.pdf"])
    #expect(try Audit.files(under: s.zotero).count == 4)
    // Nothing is left but the ids.
    let left = try s.state().filter { $0.key.contains("library/") && ($0.key.contains("/A.json") || $0.key.contains("/B.json")) }
    #expect(Set(left.keys) == ["shared/library/local/purged/A.json", "shared/library/local/purged/B.json"])
    #expect(left.values.allSatisfy { $0.count < 30 })
    #expect(try l.store.purgedIDs() == ["A", "B"])
    #expect(try l.unlinkedFiles().filter { $0.place != .zotero }.isEmpty)
    #expect(try l.purgePlan().records.isEmpty)

    try l.restore(gone)
    #expect(try s.state() == before && l.store.purgedIDs().isEmpty)
    try l.restoreRecords(["A"])
    _ = try l.reindex()
    #expect(try l.entry("A").item.notes.count == 1 && l.entry("A").merged == ["B"])

    // The Trash was emptied in part: what is there comes back, the rest is reported.
    try l.deleteRecords(["A"])
    let again = try l.purge(l.purgePlan(), trash: s.trash())
    try fm.removeItem(atPath: again.files[0].to)
    #expect(throws: TSBibError.self) { try l.restore(again) }
    #expect(try l.store.deletedRecords().map(\.id) == ["A"])
}

@Test func erasingSparesWhatOthersNeed() throws {
    let s = try Bin(), l = s.l
    // C's record names the same file as A's.
    let path = try #require(try l.store.overlay("A").organized?["FA"])
    try l.edit(["C"]) { $0.organized = ["FC": path] }
    // A record made in TSBib, and a deleted one that is part of one that is shown.
    let own = try l.register(s.dir.appending(path: "new.pdf"))
    try l.merge(["B"], into: "C")
    try l.edit(["B"]) { $0.deleted = true }
    try l.deleteRecords(["A", own])
    _ = try l.reindex()
    let plan = try l.purgePlan()
    #expect(Set(plan.records.map(\.id)) == ["A", own] && plan.skipped.map(\.id) == ["B"])
    #expect(plan.kept.map(\.reason) == ["ほかの文献でも使っています"] && plan.files.count == 2)

    // Restored after it was looked at: nothing happens.
    try l.restoreRecords(["A"])
    let state = try s.state()
    #expect(throws: TSBibError.self) { try l.purge(plan, trash: s.trash()) }
    #expect(try s.state() == state)
    try l.deleteRecords(["A"])
    let gone = try l.purge(plan, trash: s.trash())
    #expect(try l.store.purgedIDs() == ["A"])                            // an import cannot bring back a record of TSBib's own
    #expect(FileManager.default.fileExists(atPath: s.papers.appending(path: path).path))
    #expect(throws: (any Error).self) { try l.store.item(own) }

    // An import leaves out what was erased, until it is taken out of the Trash by hand.
    let item = try #require(gone.files.first { $0.from.hasSuffix("zotero/items/A.json") })
    try FileManager.default.moveItem(atPath: item.to, toPath: item.from)
    #expect(try l.store.purgedIDs().isEmpty)
}

@Test func erasingWaitsForConflicts() throws {
    let s = try Bin(), l = s.l
    try l.deleteRecords(["A"])
    let plan = try l.purgePlan()
    try LibraryStore.encode(Overlay(id: "C")).write(to: l.store.overlaysURL.appending(path: "C (conflicted copy).json"))
    #expect(throws: TSBibError.self) { try l.purgePlan() }
    #expect(throws: TSBibError.self) { try l.purge(plan, trash: s.trash()) }
}

@Test func importsLeaveOutErasedRecords() throws {
    let f = try Fixture(), support = f.library.deletingLastPathComponent().appending(path: "purge-support")
    try Config(library: f.library.path, zoteroData: f.zotero.path, roots: [:]).save(to: support)
    let l = try Library(support: support, create: true), t = f.library.deletingLastPathComponent().appending(path: "purge-trash")
    #expect(try l.importFromZotero().items.added == 3)
    try l.deleteRecords(["AAAA1111"])
    try FileManager.default.createDirectory(at: t, withIntermediateDirectories: true)
    let trash = Trash { u in let to = t.appending(path: UUID().uuidString); try FileManager.default.moveItem(at: u, to: to); return to }
    let gone = try l.purge(l.purgePlan(), trash: trash)
    #expect(try l.importFromZotero().items == .init(unchanged: 2))
    try l.restore(gone)
    #expect(try l.importFromZotero().items == .init(unchanged: 3))
}
