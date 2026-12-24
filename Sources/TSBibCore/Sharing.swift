import Foundation

/// One library in Dropbox, used from two Macs. Each Mac keeps its own index; changes by the other
/// are noticed by comparing the library files with the state they were indexed in.
extension LibraryStore {
    /// Directories whose files determine the index.
    var recordFolders: [URL] { [itemsURL, collectionsURL, newItemsURL, overlaysURL, remotesURL, localCollectionsURL] }

    struct State { var fingerprint: String; var notDownloaded: Int }

    func state() throws -> State {
        var hash: UInt64 = 0, count = 0, waiting = 0
        for dir in recordFolders {
            for name in try FileManager.default.contentsOfDirectory(atPath: dir.path) where name.hasSuffix(".json") {
                var s = stat()
                guard stat(dir.path + "/" + name, &s) == 0 else { continue }
                if s.st_flags & UInt32(SF_DATALESS) != 0 { waiting += 1 }
                // FNV-1a per file, summed so that the listing order does not matter.
                var h: UInt64 = 0xcbf29ce484222325
                for b in "\(dir.lastPathComponent)/\(name) \(s.st_size) \(s.st_mtimespec.tv_sec) \(s.st_mtimespec.tv_nsec) \(s.st_ino)".utf8 {
                    h = (h ^ UInt64(b)) &* 0x100000001b3
                }
                hash = hash &+ h
                count += 1
            }
        }
        return State(fingerprint: "\(Index.schemaVersion) \(url.path) \(count) \(String(hash, radix: 16))", notDownloaded: waiting)
    }
}

extension Overlay {
    /// What it says, for showing two versions side by side.
    public var summary: [(label: String, value: String)] {
        var out: [(String, String)] = []
        for f in Draft.allFields { if let v = fields?[f.id] { out.append((f.label, v.isEmpty ? "（空にする）" : v)) } }
        if let type { out.append(("種類", Draft.types.first { $0.id == type }?.label ?? type)) }
        if let creators { out.append(("著者", creators.map(\.displayName).joined(separator: ", "))) }
        if let mergedInto { out.append(("まとめ先", mergedInto)) }
        if let distinctFrom { out.append(("別の文献", distinctFrom.joined(separator: ", "))) }
        if let files { out.append(("追加したファイル", files.map(\.fileName).joined(separator: "\n"))) }
        if let ownData, ownData { out.append(("書誌", "INSPIRE の内容を使わない")) }
        if let inspire { out.append(("INSPIRE の論文", "\(inspire)")) }
        if let describesPaper, describesPaper { out.append(("書誌", "正誤表ではなく、元の論文のもの")) }
        if let identicalTo { out.append(("同一なので隠したファイル", "\(identicalTo.count) 件")) }
        if let organized { out.append(("整理した写し", organized.values.sorted().joined(separator: "\n"))) }
        if let removedFiles { out.append(("削除したファイル", "\(removedFiles.count) 件")) }
        if let collectionChanges { out.append(("コレクション", "追加 \(collectionChanges.count { $0.value }) 件・外す \(collectionChanges.count { !$0.value }) 件")) }
        if let tagChanges { out.append(("タグ", tagChanges.sorted { $0.key < $1.key }.map { ($0.value ? "＋" : "－") + $0.key }.joined(separator: ", "))) }
        if let notes { out.append(("メモ", notes.map { SearchText.readableNote($0.html) }.joined(separator: "\n"))) }
        if let removedNotes { out.append(("削除したメモ", "\(removedNotes.count) 件")) }
        if let deleted, deleted { out.append(("文献", "削除")) }
        if let labels { out.append(("ファイルの種類", labels.values.sorted().joined(separator: ", "))) }
        if let mainFile { out.append(("最初に開くファイル", mainFile)) }
        return out
    }

    /// Both sets of changes together, or nil if they contradict each other.
    static func combining(_ a: Overlay, _ b: Overlay) -> Overlay? {
        func one<T: Equatable>(_ x: T?, _ y: T?) -> T?? { x == nil ? .some(y) : y == nil || x == y ? .some(x) : .none }
        func both<T: Equatable>(_ x: [String: T]?, _ y: [String: T]?) -> [String: T]?? {
            guard let x, let y else { return .some(x ?? y) }
            return x.contains { k, v in y[k].map { $0 != v } ?? false } ? .none : .some(x.merging(y) { $1 })
        }
        guard a.id == b.id, let merged = one(a.mergedInto, b.mergedInto), let type = one(a.type, b.type),
              let creators = one(a.creators, b.creators), let main = one(a.mainFile, b.mainFile),
              let fields = both(a.fields, b.fields), let own = one(a.ownData, b.ownData), let labels = both(a.labels, b.labels),
              let collections = both(a.collectionChanges, b.collectionChanges), let tags = both(a.tagChanges, b.tagChanges),
              let notes = both(a.notes.map { Dictionary($0.map { ($0.id, $0) }) { $1 } }, b.notes.map { Dictionary($0.map { ($0.id, $0) }) { $1 } }),
              let deleted = one(a.deleted, b.deleted), let paper = one(a.describesPaper, b.describesPaper),
              let inspire = one(a.inspire, b.inspire) else { return nil }
        var o = a
        o.mergedInto = merged; o.type = type; o.creators = creators; o.mainFile = main; o.fields = fields; o.labels = labels
        o.collectionChanges = collections; o.tagChanges = tags; o.deleted = deleted
        o.notes = notes?.values.sorted { ($0.dateAdded, $0.id) < ($1.dateAdded, $1.id) }
        let noNotes = Set(a.removedNotes ?? []).union(b.removedNotes ?? [])
        o.removedNotes = noNotes.isEmpty ? nil : noNotes.sorted()
        let distinct = Set(a.distinctFrom ?? []).union(b.distinctFrom ?? [])
        o.distinctFrom = distinct.isEmpty ? nil : distinct.sorted()
        o.ownData = own; o.describesPaper = paper; o.inspire = inspire
        let same = (a.identicalTo ?? [:]).merging(b.identicalTo ?? [:]) { mine, _ in mine }
        o.identicalTo = same.isEmpty ? nil : same
        let tidy = (a.organized ?? [:]).merging(b.organized ?? [:]) { mine, _ in mine }
        o.organized = tidy.isEmpty ? nil : tidy
        let removed = Set(a.removedFiles ?? []).union(b.removedFiles ?? [])
        o.removedFiles = removed.isEmpty ? nil : removed.sorted()
        let files = (a.files ?? []) + (b.files ?? []).filter { f in !(a.files ?? []).contains { $0.id == f.id } }
        o.files = files.isEmpty ? nil : files
        return o
    }
}

/// The same record was changed on both Macs before Dropbox had synchronized.
public struct Conflict: Identifiable, Equatable, Sendable {
    public var id: String { file }
    /// Name of Dropbox's conflicted copy.
    public var file: String
    public var recordID: String
    /// nil if the record's regular file is gone.
    public var current, other: Overlay?
    public var canCombine: Bool { current.flatMap { c in other.flatMap { Overlay.combining(c, $0) } } != nil }
}

extension Library {
    public enum Resolution: Sendable { case keepCurrent, useOther, combine }

    /// Names Dropbox gives to conflicted copies contain a parenthesis; ids never do.
    private func conflictedCopies(in dir: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
            .filter { $0.hasSuffix(".json") && $0.contains("(") }.map { dir.appending(path: $0) }
    }

    public func conflicts() throws -> [Conflict] {
        try conflictedCopies(in: store.overlaysURL).map { url in
            let other = try JSONDecoder().decode(Overlay.self, from: Data(contentsOf: url))
            let exists = FileManager.default.fileExists(atPath: store.overlaysURL.appending(path: other.id + ".json").path)
            return Conflict(file: url.lastPathComponent, recordID: other.id, current: exists ? try store.overlay(other.id) : nil, other: other)
        }
    }

    /// The version not chosen is kept in `conflicts/`.
    public func resolve(_ c: Conflict, _ how: Resolution) throws {
        guard let other = c.other else { return }
        try exclusively {
            let copy = store.overlaysURL.appending(path: c.file)
            let combined = how == .combine ? try Overlay.combining(store.overlay(c.recordID), other) : nil
            if how == .combine, combined == nil { throw TSBibError("2つの変更が食い違うので、合わせられません。どちらかを選んでください。") }
            if how != .keepCurrent {
                let current = store.overlaysURL.appending(path: c.recordID + ".json")
                if FileManager.default.fileExists(atPath: current.path) { try putAside(current, moving: false) }
                try store.save(combined ?? other)
            }
            try putAside(copy, moving: true)
        }
    }

    private func putAside(_ file: URL, moving: Bool) throws {
        let fm = FileManager.default, dir = store.url.appending(path: "conflicts")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appending(path: "\(file.deletingPathExtension().lastPathComponent) \(UUID().uuidString.prefix(8)).json")
        if moving { try fm.moveItem(at: file, to: target) } else { try fm.copyItem(at: file, to: target) }
    }

    /// Conflicted copies of data that can be fetched again need no decision. Only the main Mac
    /// clears them, so that the two do not get in each other's way.
    func clearDerivedConflicts() throws {
        guard config.isMain else { return }
        for dir in [store.itemsURL, store.collectionsURL, store.remotesURL, store.localCollectionsURL] {
            for f in try conflictedCopies(in: dir) { try putAside(f, moving: true) }
        }
    }

    // MARK: Setting up

    /// Settings for a further Mac that uses an existing library but does not import from Zotero.
    /// `library` may also be the folder it is in, which then is all that has to be known: the files
    /// and a copy of the text index are looked for there, Zotero's files (`papers`) beside it.
    public static func setUp(support: URL = Config.supportDirectory, library chosen: URL, papers: URL? = nil, fullText: URL? = nil) throws -> Library {
        let fm = FileManager.default
        guard try Config.load(from: support) == nil else { throw TSBibError("この Mac はすでに設定されています: \(support.path)/config.json") }
        let library = try findLibrary(chosen), parent = library.deletingLastPathComponent()
        if let papers, !fm.fileExists(atPath: papers.path) { throw TSBibError("PDF のフォルダがありません: \(papers.path)") }
        let zotero = papers ?? [parent.deletingLastPathComponent().appending(path: "zotero")].first { fm.fileExists(atPath: $0.path) }
        let c = Config(library: library.path, zoteroData: "", roots: zotero.map { [FileRoot.papers: $0.path] } ?? [:], importsFromZotero: false)
        try checkReady(c)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
        let target = support.appending(path: "fulltext.sqlite")
        if let fullText {
            guard !fm.fileExists(atPath: target.path) else { throw TSBibError("全文索引がすでにあります: \(target.path)") }
            try takeText(fullText, to: target)
        } else {
            // Saves hours of reading and recognizing, but everything works without it.
            let copy = parent.appending(path: "setup/fulltext.sqlite")
            if !fm.fileExists(atPath: target.path), isDownloaded(copy) == true { try? takeText(copy, to: target) }
        }
        try c.save(to: support)
        return try Library(support: support)
    }

    private static func takeText(_ source: URL, to target: URL) throws {
        try FileManager.default.copyItem(at: source, to: target)
        do { _ = try FullText(path: target).textless() } catch { try? FileManager.default.removeItem(at: target); throw error }
    }

    /// Where a new Mac looks for the text index: in the folder that has the library.
    public var sharedTextURL: URL { store.url.deletingLastPathComponent().appending(path: "setup/fulltext.sqlite") }

    /// Puts a copy of the text index there, in place of an earlier one.
    public func shareFullText() throws {
        let fm = FileManager.default, target = sharedTextURL, new = support.appending(path: "fulltext-copy.sqlite")
        try exclusively {
            try? fm.removeItem(at: new)
            defer { try? fm.removeItem(at: new) }
            try exportFullText(to: new)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.moveItem(at: new, to: target)
        }
    }

    /// A consistent copy of the full-text index, for taking to another Mac.
    public func exportFullText(to file: URL) throws {
        guard !FileManager.default.fileExists(atPath: file.path) else { throw TSBibError("すでにあります: \(file.path)") }
        try fullText().db.prepare("VACUUM INTO ?").run(.text(file.path))
    }
}
