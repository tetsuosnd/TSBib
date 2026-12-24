import Foundation
import Synchronization

public struct TSBibError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// The library directory: one JSON file per record. This is the source of truth;
/// the SQLite index is derived from it.
public struct LibraryStore: Sendable {
    public static let formatVersion = 1
    public let url: URL
    /// Folder of the organized files.
    public let organizedURL: URL

    public init(url: URL, papers: URL? = nil) {
        self.url = url
        organizedURL = papers ?? Self.usualPapers(for: url)
    }
    static func usualPapers(for library: URL) -> URL { library.deletingLastPathComponent().appending(path: "papers") }

    var manifestURL: URL { url.appending(path: "manifest.json") }
    var itemsURL: URL { url.appending(path: "zotero/items") }
    var collectionsURL: URL { url.appending(path: "zotero/collections") }
    var removedURL: URL { url.appending(path: "zotero/removed") }

    struct Manifest: Codable { var format: String; var version: Int }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(value) + Data("\n".utf8)
    }

    /// Creates the directory layout, or checks that an existing library is one we can handle.
    public func open(create: Bool) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: manifestURL.path) {
            let m = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
            guard m.format == "tsbib-library", m.version == Self.formatVersion else {
                throw TSBibError("対応していないライブラリ形式です: \(m.format) v\(m.version)")
            }
        } else if create {
            let existing = (try? fm.contentsOfDirectory(atPath: url.path).filter { $0 != ".DS_Store" }) ?? []
            guard existing.isEmpty else {
                throw TSBibError("manifest.json が無いのに空でないフォルダです: \(url.path)")
            }
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            try Self.encode(Manifest(format: "tsbib-library", version: Self.formatVersion))
                .write(to: manifestURL, options: .atomic)
        } else {
            throw TSBibError("ライブラリがありません: \(url.path)（Dropbox にある場合は、同期が済んでいるか確かめてください）")
        }
        for dir in recordFolders {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public struct Loaded<T: Sendable>: Sendable {
        public var records: [T]
        /// Files whose name does not match the id inside, e.g. Dropbox conflicted copies.
        public var strayFiles: [String]
    }

    public func loadItems() throws -> Loaded<Item> { try load(itemsURL, id: \.id) }
    public func loadCollections() throws -> Loaded<Collection> { try load(collectionsURL, id: \.id) }

    func load<T: Decodable & Sendable>(_ dir: URL, id: (T) -> String) throws -> Loaded<T> {
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }.sorted()
        // Thousands of small files: read in parallel, kept in order of their names.
        let size = 64, results = Mutex([Int: Result<[T], TSBibError>]())
        DispatchQueue.concurrentPerform(iterations: (names.count + size - 1) / size) { n in
            let decoder = JSONDecoder()
            let part = Result { () throws(TSBibError) -> [T] in
                var out: [T] = []
                for name in names[(n * size)..<min((n + 1) * size, names.count)] {
                    let file = dir.appending(path: name)
                    do { out.append(try decoder.decode(T.self, from: Data(contentsOf: file))) }
                    catch { throw TSBibError("読めないレコードです: \(file.path): \(error)") }
                }
                return out
            }
            results.withLock { $0[n] = part }
        }
        let parts = results.withLock { $0 }
        var out = Loaded<T>(records: [], strayFiles: [])
        out.records.reserveCapacity(names.count)
        for n in parts.keys.sorted() {
            for (record, name) in zip(try parts[n]!.get(), names[(n * size)...]) {
                if id(record) + ".json" == name { out.records.append(record) } else { out.strayFiles.append(name) }
            }
        }
        return out
    }

    public struct Changes: Equatable, Sendable {
        public var added = 0, updated = 0, unchanged = 0, removed = 0
        public var total: Int { added + updated + unchanged }
    }

    /// Makes the Zotero layer equal to the given records. Only changed files are written, and
    /// records that disappeared from Zotero are moved to `zotero/removed/`, never deleted.
    public func replaceZoteroLayer(items: [Item], collections: [Collection], allowMassRemoval: Bool)
        throws -> (items: Changes, collections: Changes)
    {
        let staleItems = try stale(itemsURL, keep: Set(items.map(\.id)))
        let staleCollections = try stale(collectionsURL, keep: Set(collections.map(\.id)))
        let existing = try jsonNames(itemsURL).count
        if !allowMassRemoval, staleItems.count > 20, staleItems.count * 20 > existing {
            throw TSBibError("""
                Zotero から \(staleItems.count)/\(existing) 件が消えています。取り込みを中止しました（変更なし）。
                意図した削除なら --allow-mass-removal を付けてください。
                """)
        }
        var i = try write(items, to: itemsURL, id: \.id)
        var c = try write(collections, to: collectionsURL, id: \.id)
        i.removed = try retire(staleItems, from: itemsURL, kind: "items")
        c.removed = try retire(staleCollections, from: collectionsURL, kind: "collections")
        return (i, c)
    }

    private func jsonNames(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".json") }
    }

    private func stale(_ dir: URL, keep: Set<String>) throws -> [String] {
        try jsonNames(dir).filter { !keep.contains(String($0.dropLast(5))) }
    }

    private func write<T: Encodable>(_ records: [T], to dir: URL, id: (T) -> String) throws -> Changes {
        var changes = Changes()
        for r in records {
            let file = dir.appending(path: id(r) + ".json")
            let data = try Self.encode(r)
            if let old = try? Data(contentsOf: file) {
                if old == data { changes.unchanged += 1; continue }
                changes.updated += 1
            } else {
                changes.added += 1
            }
            try data.write(to: file, options: .atomic)
        }
        return changes
    }

    private func retire(_ names: [String], from dir: URL, kind: String) throws -> Int {
        guard !names.isEmpty else { return 0 }
        let fm = FileManager.default
        let target = removedURL.appending(path: kind)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        for name in names {
            let dst = target.appending(path: name)
            if fm.fileExists(atPath: dst.path) { try fm.removeItem(at: dst) }
            try fm.moveItem(at: dir.appending(path: name), to: dst)
        }
        return names.count
    }
}
