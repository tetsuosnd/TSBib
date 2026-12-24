import Foundation

/// A file in TSBib's or Zotero's folders that no shown record has.
public struct UnlinkedFile: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// Nothing refers to it.
        case unknown
        /// Taken off a record that is still there.
        case removed
        /// Belongs to a deleted record.
        case deleted
        public var label: String {
            switch self {
            case .unknown: "記録なし"
            case .removed: "文献から外した"
            case .deleted: "削除した文献"
            }
        }
    }
    public enum Place: String, CaseIterable, Sendable {
        case zotero, papers, library
        public var label: String {
            switch self {
            case .zotero: "Zotero"
            case .papers: "papers"
            case .library: "ライブラリ内"
            }
        }
    }
    public var id: String { url.path }
    public var url: URL
    public var place: Place
    /// Below the folder of its place.
    public var path: String
    public var kind: Kind
    /// Title of the record it belonged to.
    public var record: String?
    public var size: Int64
    public var modified: Date
    /// Not on this Mac; opening it would download it.
    public var onlineOnly: Bool
    var changed: Date
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
}

extension Library {
    /// Lists the files without reading them. Identical copies that are only hidden count as linked,
    /// and so do Zotero's originals of organized files.
    public func unlinkedFiles() throws -> [UnlinkedFile] {
        // References from the weakest to the strongest: a file that anything shows is linked.
        var known: [String: (kind: UnlinkedFile.Kind, title: String?)] = [:], linked: Set<String> = []
        func paths(_ a: Attachment) -> [String] {
            guard a.kind == .file else { return [] }
            return [url(root: a.root, path: a.path), a.original.flatMap { url(root: $0.root, path: $0.path) }].compactMap { $0.map { Audit.fold($0.path) } }
        }
        func title(_ e: Entry) -> String { SearchText.plainTitle(e.item.title ?? "（題名なし）") }
        for e in try store.loadEntries(deleted: true).entries {
            for p in (e.item.attachments + e.removedFiles).flatMap(paths) { known[p] = (.deleted, title(e)) }
        }
        for e in try store.loadEntries().entries {
            let off = Set(try ([e.item.id] + e.merged).flatMap { try store.overlay($0).removedFiles ?? [] })
            for a in e.removedFiles {
                if off.contains(a.id) { for p in paths(a) { known[p] = (.removed, title(e)) } } else { linked.formUnion(paths(a)) }
            }
            linked.formUnion(e.item.attachments.flatMap(paths))
        }
        var folders: [(UnlinkedFile.Place, URL, String)] = [(.papers, store.organizedURL, ""), (.library, store.filesURL, "files/"), (.library, store.removedFilesURL, "files-removed/")]
        if let papers, papers.standardizedFileURL.path != store.organizedURL.standardizedFileURL.path { folders.insert((.zotero, papers, ""), at: 0) }
        var out: [UnlinkedFile] = []
        for (place, root, prefix) in folders where FileManager.default.fileExists(atPath: root.path) {
            for f in try Audit.files(under: root) {
                let url = root.appending(path: f.path), key = Audit.fold(url.path)
                guard !linked.contains(key), f.path != "Icon\r" else { continue }
                var s = stat()
                guard stat(url.path, &s) == 0 else { continue }
                let was = known[key] ?? (prefix == "files-removed/" ? (.removed, nil) : (.unknown, nil))
                func date(_ t: timespec) -> Date { Date(timeIntervalSince1970: Double(t.tv_sec)) }
                out.append(UnlinkedFile(url: url, place: place, path: prefix + f.path, kind: was.kind, record: was.title, size: s.st_size, modified: date(s.st_mtimespec),
                                        onlineOnly: f.onlineOnly || s.st_flags & UInt32(SF_DATALESS) != 0, changed: date(s.st_ctimespec)))
            }
        }
        return out.sorted { ($0.place.rawValue, $0.path) < ($1.place.rawValue, $1.path) }
    }

    public struct UnlinkedReport: Sendable {
        public var moved: [TrashedFile] = []
        /// Left alone, with the reason.
        public var kept: [(file: UnlinkedFile, reason: String)] = []
        /// What was moved, for putting it back.
        public var log: URL?
    }

    /// Moves the unlinked files that `wanted` accepts to the Trash. Files that arrived in TSBib's own
    /// folders within `settling` seconds stay: their record may still be on its way from the other Mac.
    /// Online-only files stay too, unless `downloading`: the Trash needs the file itself.
    public func trashUnlinked(downloading: Bool = false, settling: TimeInterval = 24 * 3600, trash: Trash = .system, _ wanted: (UnlinkedFile) -> Bool) throws -> UnlinkedReport {
        try exclusively {
            // A record that is missing or unreadable would make its files look unlinked.
            guard try store.state().notDownloaded == 0 else { throw TSBibError("ライブラリの同期が終わっていません。終わってからやり直してください。") }
            guard try store.loadEntries().strayFiles.isEmpty, try conflicts().isEmpty else { throw TSBibError("読めない記録か、編集の衝突があります。先に解決してください。") }
            var r = UnlinkedReport(), failure: Error?
            for f in try unlinkedFiles() where wanted(f) {
                if f.onlineOnly, !downloading { r.kept.append((f, "オンラインのみ")); continue }
                if f.place != .zotero, f.changed.timeIntervalSinceNow > -settling { r.kept.append((f, "置かれてから1日たっていない")); continue }
                if failure != nil { r.kept.append((f, "中断")); continue }
                if f.onlineOnly {
                    // Reading makes Dropbox fetch the file.
                    let h = try? FileHandle(forReadingFrom: f.url)
                    _ = try? h?.read(upToCount: 1)
                    try? h?.close()
                    guard Self.isDownloaded(f.url) == true else { r.kept.append((f, "ダウンロードできない")); continue }
                }
                do { r.moved.append(TrashedFile(from: f.url.path, to: try trash.move(f.url).path)) }
                catch { failure = error; r.kept.append((f, "移せない: \(error.localizedDescription)")) }
            }
            if !r.moved.isEmpty {
                try FileManager.default.createDirectory(at: trashLogs, withIntermediateDirectories: true)
                let log = trashLogs.appending(path: "\(Int(Date().timeIntervalSince1970 * 1_000_000)).json")
                try LibraryStore.encode(r.moved).write(to: log, options: .atomic)
                r.log = log
            }
            return r
        }
    }

    private var trashLogs: URL { support.appending(path: "trashed") }

    /// Undoes the last `trashUnlinked` that has not been undone. Returns how many files came back.
    public func putBackUnlinked() throws -> (back: Int, lost: [TrashedFile]) {
        try exclusively {
            let logs = ((try? FileManager.default.contentsOfDirectory(at: trashLogs, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
            guard let last = logs.max(by: { $0.lastPathComponent < $1.lastPathComponent }) else { throw TSBibError("元に戻せる記録がありません") }
            let files = try JSONDecoder().decode([TrashedFile].self, from: Data(contentsOf: last)), lost = putBack(files)
            // What could not be put back can be tried again.
            if lost.isEmpty { try FileManager.default.removeItem(at: last) } else { try LibraryStore.encode(lost).write(to: last, options: .atomic) }
            return (files.count - lost.count, lost)
        }
    }
}
