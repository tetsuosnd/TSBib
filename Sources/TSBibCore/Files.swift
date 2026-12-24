import Foundation
import UniformTypeIdentifiers

/// Several files per record: arXiv and journal version, supplements, slides.
extension Library {
    public static let suggestedLabels = ["雑誌版", "arXiv 版", "受理原稿", "補足資料", "正誤表", "スライド"]

    public func url(of a: Attachment) -> URL? {
        guard let url = url(root: a.root, path: a.path) else { return nil }
        // Until Dropbox has brought the organized copy, the original serves as well.
        if let o = a.original, !FileManager.default.fileExists(atPath: url.path), let old = self.url(root: o.root, path: o.path) { return old }
        return url
    }

    func url(root: String?, path: String?) -> URL? {
        guard let path else { return nil }
        switch root {
        case FileRoot.organized: return store.organizedURL.appending(path: path)
        case nil: return URL(filePath: path)
        case FileRoot.added: return store.filesURL.appending(path: path)
        case let root?: return config.roots[root].map { URL(filePath: $0).appending(path: path) }
        }
    }

    /// Copies a file into the library and attaches it to the record. The original is left alone.
    @discardableResult
    public func addFile(_ source: URL, to id: String, label: String? = nil) throws -> Attachment {
        let e = try entry(id)
        guard FileManager.default.fileExists(atPath: source.path) else { throw TSBibError("ファイルがありません: \(source.path)") }
        let key = UUID().uuidString, name = source.lastPathComponent.precomposedStringWithCanonicalMapping
        let now = Self.timestamp()
        var a = Attachment(id: key, kind: .file, title: name,
                           contentType: UTType(filenameExtension: source.pathExtension)?.preferredMIMEType,
                           root: FileRoot.organized, path: nil, url: nil, note: nil, tags: [], annotations: [],
                           dateAdded: now, dateModified: now)
        a.label = label.flatMap { $0.isEmpty ? nil : $0 }
        guard let tidy = TidyName(e.item, a, first: !e.item.attachments.contains { $0.kind == .file }, ext: source.pathExtension) else { throw TSBibError("題名の無い文献です。先に題名を入力してください。") }
        try exclusively {
            let path = freePath(tidy, for: key, try store.organizedPaths()), target = try makeFolder(for: path)
            try FileManager.default.copyItem(at: source, to: target)
            a.path = path
            do {
                var o = try store.overlay(id), plain = a
                plain.label = nil
                o.files = (o.files ?? []) + [plain]
                if let label = a.label { o.labels = (o.labels ?? [:]).merging([key: label]) { $1 } }
                try store.save(o)
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
        }
        return a
    }

    /// Takes a file off the record. One added in TSBib is put aside in `files-removed`; one from
    /// Zotero is only no longer shown, because Zotero still refers to it.
    public func removeFile(_ attachmentID: String, from owner: String) throws {
        guard let a = try store.overlay(owner).files?.first(where: { $0.id == attachmentID }) else {
            guard try store.item(owner).attachments.contains(where: { $0.id == attachmentID }) else { throw TSBibError("ファイルの記録がありません") }
            try edit([owner]) { $0.removedFiles = Set($0.removedFiles ?? []).union([attachmentID]).sorted() }
            return
        }
        let folder = store.filesURL.appending(path: attachmentID)
        try edit([owner]) { o in
            let rest = o.files?.filter { $0.id != attachmentID } ?? []
            o.files = rest.isEmpty ? nil : rest
            o.labels?[attachmentID] = nil
            if o.labels?.isEmpty == true { o.labels = nil }
        }
        if a.root == FileRoot.organized, let file = url(of: a), FileManager.default.fileExists(atPath: file.path) {
            let aside = store.removedFilesURL.appending(path: attachmentID)
            try FileManager.default.createDirectory(at: aside, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: aside.appending(path: file.lastPathComponent))
        } else if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: store.removedFilesURL, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: folder, to: store.removedFilesURL.appending(path: attachmentID))
        }
    }

    /// Undoes `removeFile`. `position` is the file's place among those added in TSBib; the last if nil.
    public func putBackFile(_ a: Attachment, to owner: String, at position: Int? = nil) throws {
        if let gone = try store.overlay(owner).removedFiles, gone.contains(a.id) {
            let rest = gone.filter { $0 != a.id }
            try edit([owner]) { $0.removedFiles = rest.isEmpty ? nil : rest }
            return
        }
        if try store.overlay(owner).identicalTo?[a.id] != nil {
            try edit([owner]) { o in
                o.identicalTo?[a.id] = nil
                if o.identicalTo?.isEmpty == true { o.identicalTo = nil }
            }
            return
        }
        let aside = store.removedFilesURL.appending(path: a.id)
        var plain = a
        if a.root == FileRoot.organized, let old = a.path {
            let file = aside.appending(path: a.fileName)
            if FileManager.default.fileExists(atPath: file.path) {
                // Another file may have taken the name meanwhile.
                let used = try store.organizedPaths(), ext = (old as NSString).pathExtension, stem = (old as NSString).deletingPathExtension
                var path = old, n = 2
                while used[Audit.fold(path)] != nil || FileManager.default.fileExists(atPath: store.organizedURL.appending(path: path).path) {
                    path = stem + " (\(n))" + (ext.isEmpty ? "" : "." + ext)
                    n += 1
                }
                try FileManager.default.moveItem(at: file, to: makeFolder(for: path))
                rmdir(aside.path)
                plain.path = path
            }
        } else if FileManager.default.fileExists(atPath: aside.path) {
            try FileManager.default.createDirectory(at: store.filesURL, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: aside, to: store.filesURL.appending(path: a.id))
        }
        plain.label = nil
        try edit([owner]) { o in
            var files = (o.files ?? []).filter { $0.id != a.id }
            files.insert(plain, at: min(position ?? files.count, files.count))
            o.files = files
            if let l = a.label { o.labels = (o.labels ?? [:]).merging([a.id: l]) { $1 } }
        }
    }

    public struct IdenticalReport: Sendable {
        /// Records that had identical files, and files now hidden.
        public var records = 0, hidden = 0
        /// Not on this Mac, so not compared.
        public var skipped = 0
    }

    /// Of a record's files with exactly the same content, shows only one. The files stay where they
    /// are, and all are shown again when the records they came with are separated.
    public func hideIdenticalFiles() throws -> IdenticalReport {
        try exclusively {
            var report = IdenticalReport(), changes: [String: [String: String]] = [:]
            for e in try store.loadEntries().entries where e.item.attachments.count(where: { $0.kind == .file }) > 1 {
                let main = try store.overlay(e.item.id).mainFile
                var bySize: [Int64: [(a: Attachment, url: URL)]] = [:]
                for a in e.item.attachments where a.kind == .file {
                    guard let url = url(of: a) else { continue }
                    var s = stat()
                    guard stat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { continue }
                    if s.st_flags & UInt32(SF_DATALESS) != 0 { report.skipped += 1; continue }
                    bySize[s.st_size, default: []].append((a, url))
                }
                /// The one to keep: chosen by the user, marked up, or first.
                func rank(_ a: Attachment) -> Int { a.id == main ? 0 : !a.annotations.isEmpty ? 1 : a.label != nil ? 2 : 3 }
                var hidden = 0
                for size in bySize.keys.sorted() {
                    let same = bySize[size]!.enumerated().sorted { (rank($0.element.a), $0.offset) < (rank($1.element.a), $1.offset) }.map(\.element)
                    var kept: [(a: Attachment, url: URL)] = []
                    for f in same {
                        // Annotations belong to one attachment, so such a file always stays.
                        if f.a.annotations.isEmpty,
                           let k = kept.first(where: { $0.url == f.url || FileManager.default.contentsEqual(atPath: $0.url.path, andPath: f.url.path) }) {
                            changes[e.owners[f.a.id]!, default: [:]][f.a.id] = k.a.id
                            hidden += 1
                        } else { kept.append(f) }
                    }
                }
                if hidden > 0 { report.records += 1; report.hidden += hidden }
            }
            for (id, same) in changes {
                var o = try store.overlay(id)
                o.identicalTo = (o.identicalTo ?? [:]).merging(same) { $1 }
                try store.save(o)
            }
            _ = try rebuildIndex()
            return report
        }
    }

    /// Shows all files again that `hideIdenticalFiles` has hidden.
    public func showIdenticalFiles() throws -> Int {
        try exclusively {
            let some = try store.loadOverlays().records.filter { $0.identicalTo != nil }
            for var o in some { o.identicalTo = nil; try store.save(o) }
            _ = try rebuildIndex()
            return some.reduce(0) { $0 + ($1.identicalTo?.count ?? 0) }
        }
    }

    public func setLabel(_ label: String?, of attachmentID: String, owner: String) throws {
        let text = label?.trimmingCharacters(in: .whitespaces) ?? ""
        try edit([owner]) { o in
            var l = o.labels ?? [:]
            l[attachmentID] = text.isEmpty ? nil : text
            o.labels = l.isEmpty ? nil : l
        }
    }

    /// Chooses the file that opens first; nil goes back to the original order.
    public func setMainFile(_ attachmentID: String?, of id: String) throws { try edit([id]) { $0.mainFile = attachmentID } }
}
