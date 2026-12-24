import Foundation

/// Moves a file to the Trash and returns where it is now. Replaced in tests.
public struct Trash: Sendable {
    public var move: @Sendable (URL) throws -> URL
    public init(move: @escaping @Sendable (URL) throws -> URL) { self.move = move }

    public static let system = Trash { url in
        var now: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &now)
        guard let now else { throw TSBibError("ゴミ箱での場所が分かりません: \(url.lastPathComponent)") }
        return now as URL
    }
}

/// Where a file was, and where it is in the Trash.
public struct TrashedFile: Codable, Equatable, Sendable { public var from, to: String }

/// What deleting together with the files would do; shown before it is done.
public struct TrashPlan: Sendable {
    public struct File: Sendable {
        /// The record in whose layer the file is stored; differs from the shown one after merging.
        public var owner: String
        public var attachment: Attachment
        public var url: URL
        public var size: Int64
        /// Among the files added in TSBib to its record.
        public var position: Int?
    }
    public var files: [File] = []
    /// Files that stay where they are, and why.
    public var kept: [(name: String, reason: String)] = []
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }
}

extension Library {
    /// What can go to the Trash of some records' shown files, or with `only` of that one file. Only
    /// TSBib's own copies go: never a file of Zotero's, one that something else uses, or one that
    /// is not on this Mac.
    public func trashPlan(records ids: [String], only: String? = nil) throws -> TrashPlan {
        var users: [String: Set<String>] = [:]
        func use(_ a: Attachment, _ path: String?) {
            if a.root == FileRoot.organized || a.root == FileRoot.added, let path { users[a.root! + "/" + Audit.fold(path), default: []].insert(a.id) }
        }
        for o in try store.loadOverlays().records {
            for a in o.files ?? [] { use(a, a.path) }
            for (id, path) in o.organized ?? [:] { users[FileRoot.organized + "/" + Audit.fold(path), default: []].insert(id) }
        }
        let some = try ids.flatMap { id in
            let e = try entry(id)
            return e.item.attachments.filter { $0.kind == .file && (only == nil || $0.id == only) }.map { (e.owners[$0.id] ?? id, $0) }
        }
        let mine = Set(some.map(\.1.id))
        var plan = TrashPlan(), seen: Set<String> = []
        for (owner, a) in some {
            func keep(_ why: String) { plan.kept.append((a.fileName, why)) }
            guard a.root == FileRoot.organized || a.root == FileRoot.added, let path = a.path, let url = url(root: a.root, path: path) else { keep("Zotero のファイルです"); continue }
            guard let here = Self.isDownloaded(url) else { keep("ファイルがありません"); continue }
            guard here else { keep("オンラインのみで、この Mac にありません"); continue }
            let key = a.root! + "/" + Audit.fold(path)
            guard users[key, default: []].isSubset(of: mine) else { keep("ほかの文献でも使っています"); continue }
            guard seen.insert(key).inserted else { continue }
            let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64 ?? 0
            plan.files.append(.init(owner: owner, attachment: a, url: url, size: size,
                                    position: try store.overlay(owner).files?.firstIndex { $0.id == a.id }))
        }
        return plan
    }

    /// Moves all or none.
    private func discard(_ files: [URL], _ trash: Trash) throws -> [TrashedFile] {
        var done: [TrashedFile] = []
        do { for u in files { done.append(TrashedFile(from: u.path, to: try trash.move(u).path)) } }
        catch {
            for f in done { try? FileManager.default.moveItem(atPath: f.to, toPath: f.from) }
            throw TSBibError("ゴミ箱へ移せないため、何も削除しませんでした: \(error.localizedDescription)")
        }
        return done
    }

    /// Deletes records and moves the files of the plan to the Trash.
    public func deleteRecords(_ ids: [String], trashing plan: TrashPlan, trash: Trash = .system) throws -> [TrashedFile] {
        for id in ids { _ = try store.item(id) }
        return try exclusively {
            let before = try ids.map { try store.overlay($0) }
            return try trashing(plan, trash, before) { for var o in before { o.deleted = true; try store.save(o) } }
        }
    }

    /// Takes one file off its record and moves it to the Trash.
    public func removeFile(trashing plan: TrashPlan, trash: Trash = .system) throws -> [TrashedFile] {
        guard plan.files.count == 1, let f = plan.files.first else { throw TSBibError("ゴミ箱へ移せるファイルがありません") }
        return try exclusively {
            let before = try store.overlay(f.owner), id = f.attachment.id
            return try trashing(plan, trash, [before]) {
                var o = before
                if o.files?.contains(where: { $0.id == id }) == true {
                    o.files = o.files!.filter { $0.id != id }
                    if o.files!.isEmpty { o.files = nil }
                    o.labels?[id] = nil
                    if o.labels?.isEmpty == true { o.labels = nil }
                } else { o.removedFiles = Set(o.removedFiles ?? []).union([id]).sorted() }
                try store.save(o)
            }
        }
    }

    private func trashing(_ plan: TrashPlan, _ trash: Trash, _ before: [Overlay], _ change: () throws -> Void) throws -> [TrashedFile] {
        let done = try discard(plan.files.map(\.url), trash)
        do { try change() } catch {
            for o in before { try? store.save(o) }
            for f in done { try? FileManager.default.moveItem(atPath: f.to, toPath: f.from) }
            throw error
        }
        // The folder a file had to itself.
        for f in plan.files where f.attachment.root == FileRoot.added { rmdir(f.url.deletingLastPathComponent().path) }
        return done
    }

    /// Moves files from the Trash to where they were. Returns those that could not be: no longer in
    /// the Trash, or their place is taken.
    public func putBack(_ files: [TrashedFile]) -> [TrashedFile] {
        let fm = FileManager.default
        return files.filter { f in
            if !fm.fileExists(atPath: f.to), fm.fileExists(atPath: f.from) { return false }
            do {
                try fm.createDirectory(at: URL(filePath: f.from).deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(atPath: f.to, toPath: f.from)      // never replaces a file
                return false
            } catch { return true }
        }
    }

    public static func notPutBack(_ files: [TrashedFile]) -> TSBibError {
        TSBibError("ゴミ箱から戻せないファイルが \(files.count) 個あります。Finder のゴミ箱で右クリックし、「戻す」を選んでください。\n"
                   + files.prefix(8).map { ($0.from as NSString).lastPathComponent }.joined(separator: "\n") + (files.count > 8 ? "\nほか" : ""))
    }

    /// Undoes `deleteRecords(_:trashing:)`. The records come back even if files cannot.
    public func restoreRecords(_ ids: [String], from files: [TrashedFile]) throws {
        let lost = putBack(files)
        try restoreRecords(ids)
        if !lost.isEmpty { _ = try reindex(); throw Self.notPutBack(lost) }
    }

    /// Undoes `removeFile(trashing:)`.
    public func putBackFile(_ f: TrashPlan.File, from files: [TrashedFile]) throws {
        let lost = putBack(files)
        guard lost.isEmpty else { throw Self.notPutBack(lost) }
        try putBackFile(f.attachment, to: f.owner, at: f.position)
    }
}
