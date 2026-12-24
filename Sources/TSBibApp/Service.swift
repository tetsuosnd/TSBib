import Foundation
import TSBibCore

struct DeletedRecord: Identifiable, Sendable { var id, title: String }

/// Database access off the main thread. Connections are opened once and used only in here.
actor Service {
    let library: Library
    private let index: Index
    private let fullText: FullText

    init(_ library: Library) throws {
        self.library = library
        index = try library.index()
        fullText = try library.fullText()
    }

    struct Contents: Sendable {
        var rows: [ItemRow]
        var tree: [CollectionNode]
        var members: [String: Set<String>]
        var updates: Set<String>
        var groups: [DuplicateGroup]
        var conflicts: [Conflict]
        var deleted: [DeletedRecord]
    }

    func contents() throws -> Contents {
        try Contents(rows: index.rows(), tree: index.collectionTree(), members: index.members(), updates: index.publicationUpdates(),
                     groups: Searcher(index: index, fullText: fullText).duplicates(distinct: library.distinctPairs()),
                     conflicts: library.conflicts(), deleted: library.store.deletedRecords().map { DeletedRecord(id: $0.id, title: $0.title) })
    }

    func search(_ text: String) throws -> [SearchHit] {
        try Searcher(index: index, fullText: fullText).search(Query(text))
    }

    func entry(_ id: String) throws -> Entry { try library.entry(id) }
    func entries(_ ids: [String]) throws -> [Entry] { try ids.map { try library.entry($0) } }
    func bibtex(_ ids: [String]) throws -> String { try BibTeX.file(entries(ids)) }

    /// Pages matching the query and the excerpt of the best one.
    func matches(in item: Item, hit: SearchHit?, query text: String) throws -> (pages: [PageMatch], best: SearchHit?) {
        guard !text.isEmpty, let query = try? Query(text) else { return ([], nil) }
        let searcher = Searcher(index: index, fullText: fullText)
        let paths = item.attachments.compactMap(\.textKey)
        return (try searcher.pages(paths: paths, query: query), try hit.map { try searcher.detail($0, query: query) })
    }
}
