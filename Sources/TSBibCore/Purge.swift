import Foundation

/// What erasing deleted records for good would do; shown before it is done.
public struct PurgePlan: Sendable {
    public struct Record: Equatable, Sendable {
        public var id, title: String
        /// The records merged into it, which go with it.
        public var merged: [String]
    }
    public struct File: Equatable, Sendable {
        public var url: URL
        public var size: Int64
    }
    public var records: [Record] = []
    public var files: [File] = []
    /// Records that cannot go now, and why.
    public var skipped: [(id: String, title: String, reason: String)] = []
    /// Files that stay where they are, and why.
    public var kept: [(name: String, reason: String)] = []
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }
}

/// What was erased, for undoing.
public struct Purged: Sendable {
    public var ids: [String] = []
    public var files: [TrashedFile] = []
    public init() {}
}

extension LibraryStore {
    /// Ids of Zotero's records erased in TSBib, as names of files: an import must not bring them back.
    var purgedURL: URL { url.appending(path: "local/purged") }

    func purgedIDs() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: purgedURL.path) else { return [] }
        // A record taken out of the Trash by hand counts again.
        return Set(try FileManager.default.contentsOfDirectory(atPath: purgedURL.path).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
            .filter { !FileManager.default.fileExists(atPath: itemsURL.appending(path: $0 + ".json").path) })
    }

    /// The files that make up a record, the one that lists it last: until that has gone, the record
    /// is still among the deleted ones and can be erased again.
    fileprivate func recordFiles(_ id: String) -> [URL] {
        [remotesURL, newItemsURL, deletedItemsURL, itemsURL, overlaysURL].map { $0.appending(path: id + ".json") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

extension Library {
    /// What erasing some of the deleted records, or all, would do. Zotero's own files never go.
    public func purgePlan(_ ids: [String]? = nil) throws -> PurgePlan {
        guard try store.state().notDownloaded == 0 else { throw TSBibError("ライブラリの同期が終わっていません。終わってからやり直してください。") }
        guard try store.loadEntries().strayFiles.isEmpty, try conflicts().isEmpty else { throw TSBibError("読めない記録か、編集の衝突があります。先に解決してください。") }
        let deleted = try store.deletedRecords(), known = Set(deleted.map(\.id))
        if let bad = ids?.first(where: { !known.contains($0) }) { throw TSBibError("「削除した文献」にありません: \(bad)") }
        let entries = Dictionary(uniqueKeysWithValues: try store.loadEntries(deleted: true).entries.map { ($0.item.id, $0) })
        let overlays = Dictionary(uniqueKeysWithValues: try store.loadOverlays().records.map { ($0.id, $0) })
        let wanted = ids.map(Set.init) ?? known
        var plan = PurgePlan()

        /// TSBib's files of a record, shown or not: folder, path below it.
        func files(_ id: String) -> [(root: String, path: String)] {
            guard let o = overlays[id] else { return [] }
            return (o.organized ?? [:]).values.sorted().map { (FileRoot.organized, $0) }
                + (o.files ?? []).compactMap { a in a.path.flatMap { p in a.root.map { ($0, p) } } }.filter { [FileRoot.organized, FileRoot.added].contains($0.0) }
        }
        func key(_ f: (root: String, path: String)) -> String { f.root + "/" + Audit.fold(f.path) }

        for r in deleted where wanted.contains(r.id) {
            if entries[r.id] == nil, let into = overlays[r.id]?.mergedInto, (try? store.item(into)) != nil {
                plan.skipped.append((r.id, r.title, "ほかの文献にまとめられています"))
                continue
            }
            let merged = entries[r.id]?.merged ?? []
            let waiting = ([r.id] + merged).flatMap(files).contains { f in url(root: f.root, path: f.path).flatMap(Self.isDownloaded) == false }
            if waiting { plan.skipped.append((r.id, r.title, "ファイルがオンラインのみで、この Mac にありません")); continue }
            plan.records.append(.init(id: r.id, title: r.title, merged: merged))
        }

        let going = Set(plan.records.flatMap { [$0.id] + $0.merged })
        let needed = Set(overlays.keys.filter { !going.contains($0) }.flatMap(files).map(key))
        var seen: Set<String> = []
        for f in plan.records.flatMap({ [$0.id] + $0.merged }).flatMap(files) where seen.insert(key(f)).inserted {
            guard let u = url(root: f.root, path: f.path), Self.isDownloaded(u) == true else { continue }
            if needed.contains(key(f)) { plan.kept.append((u.lastPathComponent, "ほかの文献でも使っています")); continue }
            plan.files.append(.init(url: u, size: try FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int64 ?? 0))
        }
        return plan
    }

    /// Moves everything about the records of the plan to the Trash, or nothing. Call `reindex` afterwards.
    public func purge(_ plan: PurgePlan, trash: Trash = .system) throws -> Purged {
        try exclusively {
            let now = try purgePlan(plan.records.map(\.id))
            guard !now.records.isEmpty, now.records == plan.records, now.files == plan.files else { throw TSBibError("確認した後に内容が変わったので、何も削除しませんでした。もう一度やり直してください。") }
            let ids = plan.records.flatMap { $0.merged + [$0.id] }
            var done = Purged()
            done.ids = ids
            done.files = try discard(plan.files.map(\.url) + ids.flatMap(store.recordFiles), trash)
            do {
                let imported = ids.filter { !Item.isOwn($0) }
                if !imported.isEmpty { try FileManager.default.createDirectory(at: store.purgedURL, withIntermediateDirectories: true) }
                for id in imported { try LibraryStore.encode(["id": id]).write(to: store.purgedURL.appending(path: id + ".json"), options: .atomic) }
            } catch {
                _ = putBack(done.files)
                forget(ids)
                throw error
            }
            // The folder a file had to itself.
            for f in plan.files where f.url.path.hasPrefix(store.filesURL.path + "/") { rmdir(f.url.deletingLastPathComponent().path) }
            return done
        }
    }

    /// Undoes `purge`: the records are among the deleted ones again.
    public func restore(_ p: Purged) throws {
        let lost = try exclusively {
            let lost = putBack(p.files)
            forget(p.ids.filter { id in !lost.contains { $0.from == store.itemsURL.appending(path: id + ".json").path } })
            return lost
        }
        if !lost.isEmpty { _ = try reindex(); throw Self.notPutBack(lost) }
    }

    private func forget(_ ids: [String]) {
        for id in ids { try? FileManager.default.removeItem(at: store.purgedURL.appending(path: id + ".json")) }
    }
}
