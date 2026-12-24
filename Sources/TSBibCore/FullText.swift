import CryptoKit
import Foundation

/// Page-level text of the PDFs, kept apart from `index.sqlite` because it is slow to rebuild.
/// Text is stored once per distinct file content, so duplicate PDFs cost nothing.
public final class FullText {
    static let schemaVersion = 2
    /// rowid of a page = docID << pageBits | page (0-based)
    static let pageBits = 20
    /// Pages with fewer characters than this are treated as having no text layer.
    static let minimumText = 50
    /// Starts the names of files that lie in the library instead of the papers folder.
    static let addedPrefix = "@files/", organizedPrefix = "@papers/"
    static let tokenizer = "tokenize='porter unicode61 remove_diacritics 2'"

    public let db: SQLiteDB

    public init(path: URL) throws {
        db = try SQLiteDB(path: path.path)
        try db.execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL")
        var version = try db.scalar("PRAGMA user_version")
        if version == 0 {
            try db.transaction {
                try db.execute("""
                    CREATE TABLE docs (id INTEGER PRIMARY KEY, hash TEXT NOT NULL UNIQUE, status TEXT NOT NULL,
                        pages INTEGER NOT NULL, textPages INTEGER NOT NULL, chars INTEGER NOT NULL);
                    CREATE TABLE files (path TEXT PRIMARY KEY, size INTEGER NOT NULL, mtime INTEGER NOT NULL,
                        docID INTEGER NOT NULL REFERENCES docs(id)) WITHOUT ROWID;
                    CREATE INDEX files_doc ON files(docID);
                    CREATE TABLE pageText (id INTEGER PRIMARY KEY, text TEXT NOT NULL);
                    CREATE VIRTUAL TABLE pages USING fts5(text, content='', contentless_delete=1, \(Self.tokenizer));
                    PRAGMA user_version=1;
                    """)
            }
            version = 1
        }
        if version == 1 {
            try db.transaction {
                // One row per page that OCR has finished with, including pages it found empty.
                try db.execute("CREATE TABLE ocr (id INTEGER PRIMARY KEY, chars INTEGER NOT NULL, alternative TEXT NOT NULL); PRAGMA user_version=2")
            }
            version = 2
        }
        if version != Self.schemaVersion {
            throw TSBibError("全文索引の形式が違います（v\(version)）。\(path.path) を削除して作り直してください。")
        }
    }

    public struct Report: Sendable {
        public var total = 0, upToDate = 0, extracted = 0, sharedContent = 0, removedDocuments = 0
        public var missing: [String] = [], onlineOnly: [String] = []
        public var failed: [(path: String, status: ExtractedText.Status)] = []
    }

    struct FileState { var path: String; var size: Int; var mtime: Int }

    /// Brings the index in line with `paths` ; `locate` says where each one is. Interrupting it is safe: finished
    /// files are kept and the next run continues from there.
    public func update(paths: Set<String>, locate: @escaping @Sendable (String) -> URL, executable: URL, jobs: Int,
                       progress: @Sendable @escaping (Int, Int) -> Void) throws -> Report {
        var report = Report()
        report.total = paths.count
        let known = Dictionary(uniqueKeysWithValues: try db.query("SELECT path,size,mtime FROM files") {
            ($0.text(0)!, ($0.int(1)!, $0.int(2)!))
        })
        var pending: [FileState] = []
        for p in paths.sorted() {
            var s = stat()
            guard stat(locate(p).path, &s) == 0 else { report.missing.append(p); continue }
            let state = FileState(path: p, size: Int(s.st_size), mtime: Int(s.st_mtimespec.tv_sec))
            if let k = known[p], k == (state.size, state.mtime) { report.upToDate += 1; continue }
            // Reading a cloud placeholder would download it, which is not ours to decide.
            if s.st_size > 0 && s.st_blocks == 0 { report.onlineOnly.append(p); continue }
            pending.append(state)
        }
        if report.missing.count > 20, report.missing.count * 2 > paths.count {
            throw TSBibError("PDF の半分以上が見つかりません。Dropbox の状態を確認してください（索引は変更していません）。")
        }

        let hashes = try Self.parallelMap(pending, jobs: jobs) { try Self.hash(locate($0.path)) }
        var docIDs = Dictionary(uniqueKeysWithValues: try db.query("SELECT hash,id FROM docs") { ($0.text(0)!, $0.int(1)!) })
        var groups: [String: [FileState]] = [:]
        for (f, h) in zip(pending, hashes) { groups[h, default: []].append(f) }
        let insertFile = "INSERT OR REPLACE INTO files VALUES (?,?,?,?)"
        try db.transaction {
            let stmt = try db.prepare(insertFile)
            for (h, files) in groups {
                guard let id = docIDs[h] else { continue }
                for f in files { try stmt.run(.text(f.path), .int(f.size), .int(f.mtime), .int(id)) }
                report.sharedContent += files.count
                groups[h] = nil
            }
        }

        // Largest first, so that one long book does not run alone at the end.
        let work = groups.map { (hash: $0.key, files: $0.value) }
            .sorted { ($0.files[0].size, $0.hash) > ($1.files[0].size, $1.hash) }
        var nextID = (docIDs.values.max() ?? 0) + 1
        var done = 0
        try Self.parallelForEach(work, jobs: jobs, context: { Worker(executable: executable, mode: .extract) }) { worker, w in
            try worker.extract(locate(w.files[0].path).path)
        } consume: { w, text in
            let id = nextID
            nextID += 1
            docIDs[w.hash] = id
            try self.store(text, id: id, hash: w.hash, files: w.files)
            if text.status == .ok { report.extracted += 1 } else { report.failed.append((w.files[0].path, text.status)) }
            report.sharedContent += w.files.count - 1
            done += 1
            progress(done, work.count)
        }

        try db.transaction {
            let drop = try db.prepare("DELETE FROM files WHERE path=?")
            for p in Set(known.keys).subtracting(paths).union(report.missing) { try drop.run(.text(p)) }
            let unused = try db.query("SELECT id FROM docs WHERE id NOT IN (SELECT docID FROM files)") { $0.int(0)! }
            let range = "BETWEEN ? AND ?"
            let a = try db.prepare("DELETE FROM pages WHERE rowid \(range)")
            let b = try db.prepare("DELETE FROM pageText WHERE id \(range)")
            let c = try db.prepare("DELETE FROM docs WHERE id=?")
            let o = try db.prepare("DELETE FROM ocr WHERE id \(range)")
            for id in unused {
                let lo = id << Self.pageBits, hi = lo | (1 << Self.pageBits - 1)
                try a.run(.int(lo), .int(hi)); try b.run(.int(lo), .int(hi)); try c.run(.int(id))
                try o.run(.int(lo), .int(hi))
            }
            report.removedDocuments = unused.count
        }
        return report
    }

    func store(_ t: ExtractedText, id: Int, hash: String, files: [FileState]) throws {
        let text = t.pages.prefix(1 << Self.pageBits)
        try db.transaction {
            try db.prepare("INSERT INTO docs VALUES (?,?,?,?,?,?)").run(
                .int(id), .text(hash), .text(t.status.rawValue), .int(text.count),
                .int(text.count { $0.count >= Self.minimumText }), .int(text.reduce(0) { $0 + $1.count }))
            let raw = try db.prepare("INSERT INTO pageText VALUES (?,?)")
            let fts = try db.prepare("INSERT INTO pages(rowid,text) VALUES (?,?)")
            for (n, page) in text.enumerated() where !page.isEmpty {
                let rowid = id << Self.pageBits | n
                try raw.run(.int(rowid), .text(page))
                try fts.run(.int(rowid), .text(SearchText.indexForm(page)))
            }
            let file = try db.prepare("INSERT OR REPLACE INTO files VALUES (?,?,?,?)")
            for f in files { try file.run(.text(f.path), .int(f.size), .int(f.mtime), .int(id)) }
        }
    }

    public struct Textless: Sendable { public var path: String; public var pages, textPages: Int; public var status: String }

    /// Files that search cannot (fully) see: unreadable ones, and those where fewer than half of the
    /// pages carry text, which are almost always scans.
    public func textless() throws -> [Textless] {
        try db.query("""
            SELECT min(f.path), d.pages, d.textPages, d.status FROM docs d JOIN files f ON f.docID=d.id
            WHERE d.status<>'ok' OR d.textPages*2 < d.pages OR d.pages=0 GROUP BY d.id ORDER BY 1
            """) { Textless(path: $0.text(0)!, pages: $0.int(1)!, textPages: $0.int(2)!, status: $0.text(3)!) }
            .filter { !Documents.handles($0.path) || $0.status != "ok" || $0.textPages == 0 }
    }

    static func hash(_ url: URL) throws -> String {
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue {
            // Old Keynote and Pages documents are folders.
            let parts = (FileManager.default.enumerator(atPath: url.path)?.allObjects as? [String] ?? []).sorted()
            let sums = try parts.compactMap { p -> String? in
                var d: ObjCBool = false
                let f = url.appending(path: p)
                guard FileManager.default.fileExists(atPath: f.path, isDirectory: &d), !d.boolValue else { return nil }
                return try p + " " + hash(f)
            }
            return SHA256.hash(data: Data(sums.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        var h = SHA256()
        while try autoreleasepool(invoking: {
            guard let d = try f.read(upToCount: 1 << 20), !d.isEmpty else { return false }
            h.update(data: d)
            return true
        }) {}
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Parallel helpers (plain threads: the work blocks on file and pipe I/O)

    private final class Shared<R>: @unchecked Sendable {
        let condition = NSCondition()
        var next = 0, running = 0
        var ready: [(Int, R)] = []
        var error: Error?
    }

    private struct Unchecked<T>: @unchecked Sendable { let value: T }

    /// Runs `work` on `jobs` threads, each with its own context, and `consume` on the calling thread.
    static func parallelForEach<T: Sendable, C, R>(
        _ items: [T], jobs: Int, context: @escaping @Sendable () -> C,
        work: @escaping @Sendable (C, T) throws -> R, consume: (T, R) throws -> Void) throws
    {
        let shared = Shared<R>()
        shared.running = max(1, min(jobs, items.count))
        for _ in 0..<shared.running {
            let box = Unchecked(value: shared)
            Thread.detachNewThread {
                let s = box.value, c = context()
                while true {
                    s.condition.lock()
                    // Bounded queue: extraction can outrun the database writer.
                    while s.ready.count > 64, s.error == nil { s.condition.wait() }
                    let i = s.next
                    s.next += 1
                    let stop = i >= items.count || s.error != nil
                    if stop { s.running -= 1; s.condition.broadcast() }
                    s.condition.unlock()
                    if stop { return }
                    let result = Swift.Result { try work(c, items[i]) }
                    s.condition.lock()
                    switch result {
                    case .success(let r): s.ready.append((i, r))
                    case .failure(let e): s.error = s.error ?? e
                    }
                    s.condition.broadcast()
                    s.condition.unlock()
                }
            }
        }
        do {
            while true {
                shared.condition.lock()
                while shared.ready.isEmpty, shared.running > 0, shared.error == nil { shared.condition.wait() }
                let batch = shared.ready, error = shared.error
                shared.ready = []
                shared.condition.broadcast()
                shared.condition.unlock()
                for (i, r) in batch { try consume(items[i], r) }
                if let error { throw error }
                if batch.isEmpty { return }
            }
        } catch {
            shared.condition.lock()
            shared.error = shared.error ?? error
            shared.condition.broadcast()
            shared.condition.unlock()
            throw error
        }
    }

    static func parallelMap<T: Sendable, R>(_ items: [T], jobs: Int, _ f: @escaping @Sendable (T) throws -> R) throws -> [R] {
        var out: [Int: R] = [:]
        try parallelForEach(Array(items.enumerated()).map { ($0.offset, $0.element) }, jobs: jobs, context: { () },
                            work: { _, x in try f(x.1) }, consume: { out[$0.0] = $1 })
        return items.indices.map { out[$0]! }
    }
}
