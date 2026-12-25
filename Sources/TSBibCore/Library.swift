import Foundation

/// Everything the command and the app do with one library, so that both behave the same.
public struct Library: Sendable {
    public let support: URL
    public let config: Config
    public var store: LibraryStore { config.store }
    public var papers: URL? { config.roots[FileRoot.papers].map { URL(filePath: $0) } }

    public static var exists: Bool { (try? Config.load(from: Config.supportDirectory)) != nil }

    /// Opens an existing library, or with `create` sets one up from this Mac's Zotero preferences.
    public init(support: URL = Config.supportDirectory, create: Bool = false) throws {
        self.support = support
        if let saved = try Config.load(from: support) {
            config = saved
        } else {
            guard create else { throw TSBibError("まだ取り込まれていません。先に Zotero から取り込むか（tsbib import）、共有のライブラリを設定してください（tsbib setup）。") }
            config = try .detect(supportDirectory: support)
            try config.save(to: support)
        }
        try store.open(create: create)
    }

    public func index() throws -> Index { try Index(path: support.appending(path: "index.sqlite")) }
    public func fullText() throws -> FullText { try FullText(path: support.appending(path: "fulltext.sqlite")) }

    /// Only one writer at a time, across the command and the app. The lock ends with the process or
    /// when the returned descriptor is closed.
    func lockForWriting() throws -> Int32 { try Self.lockForWriting(support) }
    static func lockForWriting(_ support: URL) throws -> Int32 {
        let fd = open(support.appending(path: "update.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw TSBibError("ロックファイルを作れません: \(support.path)") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw busy
        }
        return fd
    }

    /// Unlocks explicitly: a process being started at this moment may still share the descriptor,
    /// and closing alone would then keep the lock until that process runs.
    static func unlock(_ fd: Int32) {
        flock(fd, LOCK_UN)
        close(fd)
    }

    func exclusively<T>(_ body: () throws -> T) throws -> T {
        let fd = try lockForWriting()
        defer { Self.unlock(fd) }
        return try body()
    }

    /// State of the library files the index was built from.
    private var indexedState: URL { support.appending(path: "index.state") }
    /// The library was changed, here or on the other Mac, since the index was built.
    public var indexIsStale: Bool {
        guard let done = try? String(contentsOf: indexedState, encoding: .utf8), let now = try? store.state() else { return true }
        return done != now.fingerprint
    }

    static let busy = TSBibError("別の更新処理が実行中です。終わってからやり直してください。")

    /// Call before reading: rebuilds the index if it is out of date or from an older version.
    public func refreshIndexIfNeeded() throws {
        guard indexIsStale else { return }
        do { _ = try reindex() } catch let e as TSBibError where "\(e)" == "\(Self.busy)" {
            // The running update rebuilds it at the end; until then a slightly old index will do.
            guard try index().db.scalar("PRAGMA user_version") == Index.schemaVersion else { throw e }
        }
    }

    public struct ImportReport: Sendable {
        public var items, collections: LibraryStore.Changes
        public var skipped: [String: Int]
        public var warnings, strayFiles: [String]
    }

    public func importFromZotero(allowMassRemoval: Bool = false) throws -> ImportReport {
        return try exclusively {
            // Read again: it may have been stopped while the app was running.
            let config = try Config.load(from: support) ?? config
            guard config.isMain else { throw TSBibError("Zotero からの取り込みは、もう一方の Mac で行います。") }
            guard config.canImport else { throw TSBibError("Zotero からの取り込みは終了しています（再開は tsbib import --resume）。") }
            let r = try ZoteroImporter().read(dataDirectory: URL(filePath: config.zoteroData))
            let c = try store.replaceZoteroLayer(items: r.items.filter { [gone = try store.purgedIDs()] i in !gone.contains(i.id) }, collections: r.collections, allowMassRemoval: allowMassRemoval)
            return ImportReport(items: c.items, collections: c.collections, skipped: r.skipped, warnings: r.warnings,
                                strayFiles: try rebuildIndex().strayFiles)
        }
    }

    /// Ends importing for good, or allows it again. What has been imported stays as it is.
    public func setImporting(_ on: Bool) throws {
        try exclusively {
            var c = try Config.load(from: support) ?? config
            guard c.isMain else { throw TSBibError("この Mac では、もともと取り込みをしていません。") }
            c.importsFromZotero = on ? nil : false
            try c.save(to: support)
        }
    }

    public func reindex() throws -> (count: Int, strayFiles: [String]) { try exclusively { try rebuildIndex() } }

    func rebuildIndex() throws -> (count: Int, strayFiles: [String]) {
        try clearDerivedConflicts()
        // Taken before reading: a file that arrives meanwhile makes the index stale again.
        let state = try store.state()
        if state.notDownloaded > 20 {
            throw TSBibError("""
                ライブラリの \(state.notDownloaded) 個のファイルが、まだこの Mac にダウンロードされていません。
                Finder で Dropbox の TSBib フォルダを右クリックし、「オフラインアクセスを許可」にして、同期が終わるまでお待ちください。
                """)
        }
        let (entries, stray) = try store.loadEntries(), collections = try store.shownCollections()
        try index().rebuild(entries: entries, collections: collections.records)
        try state.fingerprint.write(to: indexedState, atomically: true, encoding: .utf8)
        return (entries.count, stray + collections.strayFiles)
    }

    public func entry(_ id: String, ignoringEdits: Bool = false) throws -> Entry {
        try store.entry(id, merged: index().db.query("SELECT id FROM merged WHERE primaryID=? ORDER BY id", [.text(id)]) { $0.text(0)! },
                        ignoringEdits: ignoringEdits)
    }

    // MARK: Changes by the user. They only write to `local/`; call `reindex` afterwards.

    func edit(_ ids: [String], _ change: (inout Overlay) -> Void) throws {
        try exclusively {
            for id in ids {
                var o = try store.overlay(id)
                change(&o)
                try store.save(o)
            }
        }
    }

    /// Shows `others` as part of `primary` from now on. Undone by `unmerge`.
    public func merge(_ others: [String], into primary: String) throws {
        // The kept record must not itself be hidden in one of the others.
        try edit([primary]) { $0.mergedInto = nil }
        try edit(others.filter { $0 != primary }) { $0.mergedInto = primary }
    }

    public func unmerge(_ ids: [String]) throws { try edit(ids) { $0.mergedInto = nil } }

    public func markDistinct(_ ids: [String], _ distinct: Bool = true) throws {
        for id in ids {
            let others = Set(ids).subtracting([id])
            try edit([id]) { o in
                let all = distinct ? Set(o.distinctFrom ?? []).union(others) : Set(o.distinctFrom ?? []).subtracting(others)
                o.distinctFrom = all.isEmpty ? nil : all.sorted()
            }
        }
    }

    public func distinctPairs() throws -> Set<Set<String>> {
        Set(try store.loadOverlays().records.flatMap { o in (o.distinctFrom ?? []).map { [o.id, $0] } })
    }

    /// Copies INSPIRE's journal reference into the record.
    public func applyPublication(_ journals: [(id: String, journal: Remote.Journal)]) throws {
        for (id, j) in journals {
            try edit([id]) { o in
                var f = o.fields ?? [:]
                f["publicationTitle"] = j.title
                f["volume"] = j.volume; f["issue"] = j.issue; f["pages"] = j.pages; f["DOI"] = j.doi
                o.fields = f
                o.type = "journalArticle"
            }
        }
    }

    /// Where the files of the full-text index are, by their `textKey`. That names Zotero's file; where
    /// there is none on this Mac, the organized copy, which is the same, takes its place.
    private func textLocations() throws -> @Sendable (String) -> URL {
        let copies = Dictionary(try index().db.query("SELECT textKey,path FROM attachments WHERE root='organized' AND textKey IS NOT NULL AND path IS NOT NULL") { ($0.text(0)!, $0.text(1)!) }) { a, _ in a }
        let organized = store.organizedURL, added = store.filesURL, zotero = papers
        guard [organized, zotero].contains(where: { $0.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }) || copies.isEmpty else { throw TSBibError("ファイルのフォルダがありません: \(organized.path)") }
        return { name in
            if name.hasPrefix(FullText.addedPrefix) { return added.appending(path: String(name.dropFirst(FullText.addedPrefix.count))) }
            if name.hasPrefix(FullText.organizedPrefix) { return organized.appending(path: String(name.dropFirst(FullText.organizedPrefix.count))) }
            let original = zotero?.appending(path: name)
            if let original, Self.isDownloaded(original) == true { return original }
            if let copy = copies[name].map({ organized.appending(path: $0) }), Self.isDownloaded(copy) != nil { return copy }
            return original ?? organized.appending(path: name)
        }
    }

    public static var defaultJobs: Int { max(1, ProcessInfo.processInfo.activeProcessorCount / 2) }
    public static var defaultOCRJobs: Int { min(8, ProcessInfo.processInfo.activeProcessorCount) }

    /// `executable` must hand `__…-worker` arguments to `Worker.serveIfRequested`.
    public func updateFullText(executable: URL, jobs: Int = defaultJobs,
                               progress: @Sendable @escaping (Int, Int) -> Void) throws -> FullText.Report {
        try exclusively {
            let paths = Set(try index().db.query("""
                SELECT textKey, contentType FROM attachments WHERE textKey IS NOT NULL
                """) { ($0.text(0)!, $0.text(1)) }.filter { $1 == "application/pdf" || Documents.handles($0) }.map(\.0))
            return try fullText().update(paths: paths, locate: textLocations(), executable: executable, jobs: jobs, progress: progress)
        }
    }

    public func recognize(executable: URL, jobs: Int = defaultOCRJobs,
                          progress: (Int, Int) -> Void) throws -> FullText.OCRReport {
        try exclusively { try fullText().recognize(locate: textLocations(), executable: executable, jobs: jobs, progress: progress) }
    }
}
