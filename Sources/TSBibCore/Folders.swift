import Foundation

/// The folders a Mac's settings name, and changing them: by moving what is in them, or by pointing
/// to a folder that is there already. Works without an open library, so that a lost one can be found again.
public enum Folder: String, CaseIterable, Sendable {
    /// The records, the organized files, and Zotero's files.
    case library, papers, zotero

    public func url(in c: Config) -> URL? {
        switch self {
        case .library: c.store.url
        case .papers: c.store.organizedURL
        case .zotero: c.roots[FileRoot.papers].map { URL(filePath: $0) }
        }
    }
}

public struct MovePlan: Sendable {
    public var folder: Folder
    public var from, to: URL
    public var files: Int
    public var size: Int64
}

public struct MoveReport: Sendable {
    public var files: Int
    /// Where the old content is now.
    public var old: URL
}

extension Library {
    /// For comparing places. Foundation resolves links only in paths that exist, so what does not
    /// exist yet is added to its nearest folder that does.
    static func key(_ u: URL) -> String {
        var at = (u.path as NSString).standardizingPath, rest: [String] = []
        while true {
            if let real = realpath(at, nil) {
                defer { free(real) }
                at = String(cString: real)
                break
            }
            guard at != "/", !at.isEmpty else { break }
            rest.insert((at as NSString).lastPathComponent, at: 0)
            at = (at as NSString).deletingLastPathComponent
        }
        return Audit.fold(rest.reduce(at) { ($0 as NSString).appendingPathComponent($1) })
    }
    private static func isInside(_ a: URL, _ b: URL) -> Bool { key(a) == key(b) || key(a).hasPrefix(key(b) + "/") }

    /// The three folders must not contain one another.
    private static func checkApart(_ c: Config) throws {
        let all = Folder.allCases.compactMap { $0.url(in: c) }
        for (n, a) in all.enumerated() {
            for (m, b) in all.enumerated() where n != m && isInside(a, b) { throw TSBibError("書誌データ・ファイル・Zotero の PDF は、別々のフォルダにしてください:\n\(a.path)\n\(b.path)") }
        }
    }

    private static func savedConfig(_ support: URL) throws -> Config {
        guard let c = try Config.load(from: support) else { throw TSBibError("この Mac はまだ設定されていません（tsbib setup）。") }
        return c
    }

    private struct Seen: Equatable { var isFile: Bool; var size: Int64; var seconds, nanoseconds: Int }
    /// Everything below a folder, except what the Finder keeps for itself.
    private static func listing(_ root: URL) throws -> (all: [String: Seen], onlineOnly: Int) {
        guard let e = FileManager.default.enumerator(atPath: root.path) else { throw TSBibError("フォルダを読めません: \(root.path)") }
        var out: [String: Seen] = [:], waiting = 0
        while let p = e.nextObject() as? String {
            if (p as NSString).lastPathComponent == ".DS_Store" { continue }
            var s = stat()
            guard lstat(root.path + "/" + p, &s) == 0 else { throw TSBibError("読めません: \(root.path)/\(p)") }
            let isFolder = s.st_mode & S_IFMT == S_IFDIR
            if s.st_flags & UInt32(SF_DATALESS) != 0 { waiting += 1 }
            out[p] = isFolder ? Seen(isFile: false, size: 0, seconds: 0, nanoseconds: 0)
                : Seen(isFile: true, size: s.st_size, seconds: s.st_mtimespec.tv_sec, nanoseconds: s.st_mtimespec.tv_nsec)
        }
        return (out, waiting)
    }

    private static func moved(_ c: Config, _ folder: Folder, to new: URL) -> Config {
        var c = c
        switch folder {
        case .library:
            // The files stay where they are.
            let papers = c.store.organizedURL
            c.library = new.path
            c.papers = key(papers) == key(LibraryStore.usualPapers(for: new)) ? nil : papers.path
        case .papers: c.papers = key(new) == key(LibraryStore.usualPapers(for: c.store.url)) ? nil : new.path
        case .zotero: c.roots[FileRoot.papers] = new.path
        }
        return c
    }

    /// Checks whether a folder can be moved into `parent`, where it will be called `library` or `papers`.
    public static func planMove(_ folder: Folder, into parent: URL, support: URL = Config.supportDirectory) throws -> MovePlan {
        let c = try savedConfig(support), fm = FileManager.default
        guard folder != .zotero, let old = folder.url(in: c) else { throw TSBibError("Zotero のフォルダは移せません") }
        let new = parent.appending(path: folder.rawValue)
        guard fm.fileExists(atPath: old.path) else { throw TSBibError("いまのフォルダがありません: \(old.path)") }
        guard key(new) != key(old) else { throw TSBibError("いまと同じ場所です: \(new.path)") }
        guard !isInside(new, old) else { throw TSBibError("いまのフォルダの中へは移せません: \(new.path)") }
        guard !fm.fileExists(atPath: new.path) else { throw TSBibError("すでにあります: \(new.path)\nこれを使うときは「すでにあるフォルダを使う」を選んでください。") }
        try checkApart(moved(c, folder, to: new))
        let (all, waiting) = try listing(old)
        guard waiting == 0 else { throw TSBibError("この Mac に無い（オンラインのみの）ファイルが \(waiting) 個あります。Finder で「オフラインアクセスを許可」にして、同期が終わってからやり直してください。") }
        let size = all.values.reduce(0) { $0 + $1.size }
        var there = parent
        while !fm.fileExists(atPath: there.path), there.path != "/" { there.deleteLastPathComponent() }
        if let free = try there.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, free < size + 1_000_000_000 {
            throw TSBibError("空き容量が足りません（必要 \(size.formatted(.byteCount(style: .file)))、空き \(free.formatted(.byteCount(style: .file)))）")
        }
        return MovePlan(folder: folder, from: old, to: new, files: all.values.count(where: \.isFile), size: size)
    }

    /// Several folders into one. All are checked before anything is moved.
    public static func planMoves(_ folders: [Folder], into parent: URL, support: URL = Config.supportDirectory) throws -> [MovePlan] {
        let c = try savedConfig(support)
        // The files first: a library moved alone would point back to them.
        return try [Folder.papers, .library].filter { folders.contains($0) }
            .filter { folders.count == 1 || $0 != .papers || FileManager.default.fileExists(atPath: c.store.organizedURL.path) && key(c.store.organizedURL) != key(parent.appending(path: "papers")) }
            .map { try planMove($0, into: parent, support: support) }
    }

    public static func move(_ plans: [MovePlan], support: URL = Config.supportDirectory, progress: (Int, Int) -> Void = { _, _ in }) throws -> [MoveReport] {
        let total = plans.reduce(0) { $0 + $1.files }
        var before = 0
        return try plans.map { p in
            defer { before += p.files }
            return try move(p, support: support) { done, _ in progress(before + done, total) }
        }
    }

    /// Copies all files, compares each one, and only then switches to the copy. The old library goes
    /// next to this Mac's settings; the old files stay where they are.
    public static func move(_ plan: MovePlan, support: URL = Config.supportDirectory, progress: (Int, Int) -> Void = { _, _ in }) throws -> MoveReport {
        let fd = try lockForWriting(support)
        defer { unlock(fd) }
        // Once more: something may have changed since the plan was made.
        let plan = try planMove(plan.folder, into: plan.to.deletingLastPathComponent(), support: support)
        let fm = FileManager.default, before = try listing(plan.from).all
        try fm.createDirectory(at: plan.to.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: plan.to, withIntermediateDirectories: false)
        do {
            var n = 0
            for (p, s) in before.sorted(by: { $0.key < $1.key }) {
                let a = plan.from.path + "/" + p, b = plan.to.path + "/" + p
                guard s.isFile else { try fm.createDirectory(atPath: b, withIntermediateDirectories: true); continue }
                try fm.copyItem(atPath: a, toPath: b)
                guard fm.contentsEqual(atPath: a, andPath: b) else { throw TSBibError("写しが元と一致しません: \(p)") }
                n += 1
                if n % 20 == 0 || n == plan.files { progress(n, plan.files) }
            }
            let copy = try listing(plan.to).all
            guard try listing(plan.from).all == before, copy.keys.sorted() == before.keys.sorted() else { throw TSBibError("移している間に、元のフォルダの中身が変わりました。同期が終わってからやり直してください。") }

            let c = try savedConfig(support), changed = moved(c, plan.folder, to: plan.to)
            guard plan.folder == .library else {
                try changed.save(to: support)
                return MoveReport(files: n, old: plan.from)
            }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
            let backup = support.appending(path: "library-backup-" + f.string(from: Date()))
            // Moved out of the way first: a running app that still uses the old place then fails loudly.
            try fm.moveItem(at: plan.from, to: backup)
            do { try changed.save(to: support) } catch { try? fm.moveItem(at: backup, to: plan.from); throw error }
            return MoveReport(files: n, old: backup)
        } catch {
            // Made here, and not in use.
            try? fm.removeItem(at: plan.to)
            throw TSBibError("移せませんでした。設定は元のままです。\n\((error as? TSBibError)?.description ?? error.localizedDescription)")
        }
    }

    /// Switches to a folder that exists already. The user may also choose the one it is in. Returns
    /// how many files the records name that are not in it.
    @discardableResult
    public static func use(_ folder: Folder, at chosen: URL, support: URL = Config.supportDirectory) throws -> Int {
        let fd = try lockForWriting(support)
        defer { unlock(fd) }
        let old = try savedConfig(support), fm = FileManager.default
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: chosen.path, isDirectory: &isFolder), isFolder.boolValue else { throw TSBibError("フォルダがありません: \(chosen.path)") }
        if folder == .library {
            let new = try findLibrary(chosen)
            var c = old
            c.library = new.path
            // The files need not have moved along.
            if old.papers == nil, !fm.fileExists(atPath: c.store.organizedURL.path), fm.fileExists(atPath: old.store.organizedURL.path) { c.papers = old.store.organizedURL.path }
            try checkReady(c)
            try c.save(to: support)
            return 0
        }
        // What the records expect there.
        var wanted: Set<String>
        if folder == .papers { wanted = Set(try old.store.organizedPaths().keys) } else {
            wanted = Set(try old.store.loadItems().records.flatMap(\.attachments).filter { $0.kind == .file && $0.root == FileRoot.papers }.compactMap { $0.path.map(Audit.fold) })
        }
        func missing(in u: URL) throws -> Int { wanted.subtracting(try Audit.files(under: u).map { Audit.fold($0.path) }).count }
        var new = chosen, lost = try missing(in: chosen)
        let inner = chosen.appending(path: folder == .papers ? "papers" : "zotero")
        if lost * 2 > wanted.count, fm.fileExists(atPath: inner.path) { new = inner; lost = try missing(in: inner) }
        guard lost * 2 <= wanted.count else { throw TSBibError("記録にあるファイル \(wanted.count) 個のうち \(lost) 個がありません。別のフォルダか、同期の途中です: \(new.path)") }
        let c = moved(old, folder, to: new)
        try checkApart(c)
        try c.save(to: support)
        return lost
    }

    /// The library that is in a folder, or is the folder itself.
    static func findLibrary(_ chosen: URL) throws -> URL {
        guard let u = [chosen, chosen.appending(path: "library")].first(where: { FileManager.default.fileExists(atPath: $0.appending(path: "manifest.json").path) }) else {
            throw TSBibError("TSBib の書誌データ（library フォルダ）がありません。別のフォルダか、同期の途中です: \(chosen.path)")
        }
        return u
    }

    static func checkReady(_ c: Config) throws {
        try checkApart(c)
        guard isDownloaded(c.store.manifestURL) == true else { throw notSynced(c) }
        try c.store.open(create: false)
        guard try c.store.state().notDownloaded == 0 else { throw notSynced(c) }
    }
    private static func notSynced(_ c: Config) -> TSBibError { TSBibError("書誌データの同期が終わっていません。Finder で「オフラインアクセスを許可」にして、終わってからやり直してください: \(c.library)") }

    /// Uses the records and the files in one folder. Also sets up a Mac that has no settings yet.
    public static func use(parent: URL, support: URL = Config.supportDirectory) throws {
        guard var c = try Config.load(from: support) else { _ = try setUp(support: support, library: parent); return }
        let fd = try lockForWriting(support)
        defer { unlock(fd) }
        c.library = try findLibrary(parent).path
        c.papers = nil
        guard FileManager.default.fileExists(atPath: c.store.organizedURL.path) else { throw TSBibError("ファイルのフォルダがありません。同期の途中か、別の場所にあります: \(c.store.organizedURL.path)") }
        try checkReady(c)
        try c.save(to: support)
    }

    /// Files that records shown in the list have, but that are not where they should be: gone, or not on this Mac.
    public func absentFiles() throws -> (missing: Int, onlineOnly: Int) {
        var missing = 0, waiting = 0
        let files = try index().db.query("SELECT root,path FROM attachments WHERE kind='file' AND path IS NOT NULL") { ($0.text(0), $0.text(1)!) }
        for (root, path) in files {
            switch url(root: root, path: path).flatMap(Self.isDownloaded) {
            case nil: missing += 1
            case false?: waiting += 1
            case true?: break
            }
        }
        return (missing, waiting)
    }

    /// Moves records and files together: `folder/library` and `folder/papers`.
    public func move(to folder: URL) throws -> (library: Library, files: Int, backup: URL) {
        let hasPapers = FileManager.default.fileExists(atPath: store.organizedURL.path)
        let r = try Self.move(Self.planMoves([.library, .papers], into: folder, support: support), support: support).last!
        if !hasPapers {
            var c = try Self.savedConfig(support)
            c.papers = nil
            try c.save(to: support)
        }
        return (try Library(support: support), r.files, r.old)
    }
}
