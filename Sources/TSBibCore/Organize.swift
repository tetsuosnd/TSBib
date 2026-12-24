import Foundation

/// PDFs in order: `papers/<year>/<authors>-<title>.pdf`, next to the library unless set otherwise. Files from Zotero are
/// copied there, because Zotero finds its own only under their old names; files added in TSBib live
/// there and nowhere else.
extension LibraryStore {
    /// Every organized path in use, folded, with the attachment it belongs to.
    func organizedPaths() throws -> [String: String] {
        var out: [String: String] = [:]
        for o in try loadOverlays().records {
            for (id, path) in o.organized ?? [:] { out[Audit.fold(path)] = id }
            for a in o.files ?? [] where a.root == FileRoot.organized { if let p = a.path { out[Audit.fold(p)] = a.id } }
        }
        return out
    }
}

/// Folder and name a file should have.
struct TidyName: Equatable {
    static let unknownYear = "年不明"
    /// Bytes of UTF-8; leaves room for the label, a number and the extension within 255.
    static let maximum = 180
    var folder: String
    /// Authors and title.
    var base: String
    /// What the file is, if that belongs into the name.
    var label: String?
    /// The plain name says enough, although the file has a label.
    var mayBePlain: Bool
    var ext: String

    /// nil without a title.
    init?(_ item: Item, _ a: Attachment, first: Bool, ext: String) {
        let title = Self.clean(item.title ?? "")
        guard !title.isEmpty else { return nil }
        let people = item.creators.filter { $0.role == "author" }
        let names = (people.isEmpty ? item.creators.filter { $0.role == "editor" } : people).map { Self.clean($0.shortName) }.filter { !$0.isEmpty }
        let japanese = names.first?.range(of: #"[\u3041-\u30FF\u3400-\u9FFF]"#, options: .regularExpression) != nil
        let who = switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: names.joined(separator: japanese ? "・" : " and ")
        default: names[0] + (japanese ? " ほか" : " et al.")
        }
        folder = item.year.map(String.init) ?? Self.unknownYear
        base = Self.shorten([who, title].filter { !$0.isEmpty }.joined(separator: "-"))
        let l = a.label.map(Self.clean).flatMap { $0.isEmpty ? nil : $0 }
        mayBePlain = l == nil || ["雑誌版", "arXiv 版", "受理原稿"].contains(l)
        label = first && mayBePlain ? nil : l
        self.ext = ext.isEmpty ? "" : "." + ext.lowercased()
        given = l
    }
    private var given: String?

    func path(_ n: Int) -> String {
        let extra = [label, n > 1 ? String(n) : nil].compactMap { $0 }.joined(separator: " ")
        return folder + "/" + base + (extra.isEmpty ? "" : " (\(extra))") + ext
    }

    /// Whether a file may keep its name, so that names do not change with the order of files.
    func fits(_ path: String) -> Bool {
        let head = folder + "/" + base
        guard path.hasPrefix(head), path.hasSuffix(ext), path.count >= head.count + ext.count else { return false }
        let rest = String(path.dropFirst(head.count).dropLast(ext.count))
        if rest.isEmpty { return mayBePlain }
        guard rest.hasPrefix(" ("), rest.hasSuffix(")") else { return false }
        let inner = String(rest.dropFirst(2).dropLast())
        func isNumber(_ s: Substring) -> Bool { !s.isEmpty && s.allSatisfy(\.isNumber) }
        if mayBePlain, isNumber(inner[...]) { return true }
        guard let given, inner.hasPrefix(given) else { return false }
        let tail = inner.dropFirst(given.count)
        return tail.isEmpty || tail.first == " " && isNumber(tail.dropFirst())
    }

    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"</?[A-Za-z][^<>]*>"#, with: "", options: .regularExpression)
        for (pattern, with) in [(#"\\(rm|mathrm|text|textrm|bf|mathbf|it|cal|mathcal|left|right|boldmath)\b\s*"#, ""), (#"\\overline\s*"#, "anti-"), (#"\\(to|rightarrow)\b"#, "→"), (#"\s*\\(times|otimes)(?![A-Za-z])\s*"#, "×"), (#"\\sqrt(?![A-Za-z])\s*"#, "√"),
                                (#"[${}\\^]"#, ""), (#"\s*[:：]\s+"#, " - "), (#"[/:|*\x00-\x1F]"#, "-"), (#"\s+"#, " ")] {
            t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " .")).precomposedStringWithCanonicalMapping
    }

    static func shorten(_ s: String) -> String {
        guard s.utf8.count > maximum else { return s }
        var t = ""
        for c in s { if t.utf8.count + c.utf8.count > maximum { break }; t.append(c) }
        if let space = t.lastIndex(of: " "), t.distance(from: space, to: t.endIndex) < 40 { t = String(t[..<space]) }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " .,-"))
    }
}

extension Library {
    public struct OrganizeReport: Sendable {
        public var copied = 0, renamed = 0, unchanged = 0
        /// Not found, or not on this Mac yet.
        public var missing = 0
        /// Without a title to make a name from.
        public var unnamed = 0
        public var done: Int { copied + renamed }
    }

    static func isDownloaded(_ url: URL) -> Bool? {
        var s = stat()
        guard stat(url.path, &s) == 0 else { return nil }
        return s.st_flags & UInt32(SF_DATALESS) == 0
    }

    /// First name that no other file has.
    func freePath(_ name: TidyName, for id: String, _ used: [String: String], adopting source: URL? = nil) -> String {
        let fm = FileManager.default
        var n = 1
        while true {
            let p = name.path(n), url = store.organizedURL.appending(path: p), owner = used[Audit.fold(p)]
            if owner == id { return p }
            if owner == nil {
                if !fm.fileExists(atPath: url.path) { return p }
                // Left by a run that was interrupted before it could be recorded.
                if let source, Self.isDownloaded(url) == true, fm.contentsEqual(atPath: source.path, andPath: url.path) { return p }
            }
            n += 1
        }
    }

    func makeFolder(for path: String) throws -> URL {
        let url = store.organizedURL.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    /// Gives all shown files their place and name. Can be repeated: only what is new, or has other
    /// bibliographic data by now, is touched.
    public func organizeFiles(progress: (Int, Int) -> Void = { _, _ in }) throws -> OrganizeReport {
        try exclusively {
            guard try store.state().notDownloaded == 0 else { throw TSBibError("ライブラリの同期が終わっていません。終わってからやり直してください。") }
            guard papers?.standardizedFileURL.path != store.organizedURL.standardizedFileURL.path else { throw TSBibError("Zotero の PDF フォルダと、整理先のフォルダが同じです: \(store.organizedURL.path)") }
            let fm = FileManager.default
            var report = OrganizeReport(), used = try store.organizedPaths()
            let entries = try store.loadEntries().entries.sorted { $0.item.id < $1.item.id }
            for (n, e) in entries.enumerated() {
                if n % 100 == 0 { progress(n, entries.count) }
                var changes: [String: [(Attachment, String)]] = [:]
                for (k, a) in e.item.attachments.filter({ $0.kind == .file }).enumerated() {
                    guard let current = url(of: a), let here = Self.isDownloaded(current), here else { report.missing += 1; continue }
                    guard let name = TidyName(e.item, a, first: k == 0, ext: current.pathExtension) else { report.unnamed += 1; continue }
                    let placed = a.root == FileRoot.organized && current.path == store.organizedURL.appending(path: a.path!).path
                    if placed, name.fits(a.path!) { report.unchanged += 1; continue }
                    let path = freePath(name, for: a.id, used, adopting: placed ? nil : current)
                    let target = try makeFolder(for: path)
                    if placed || a.root == FileRoot.added {
                        // rename(2) also changes only the case of a name.
                        if target.path != current.path {
                            guard rename(current.path, target.path) == 0 else { throw TSBibError("名前を変えられません: \(current.path)（\(String(cString: strerror(errno)))）") }
                        }
                        // Fails, as it should, unless the folder is empty.
                        rmdir(current.deletingLastPathComponent().path)
                        report.renamed += 1
                    } else {
                        if !fm.fileExists(atPath: target.path) { try fm.copyItem(at: current, to: target) }
                        report.copied += 1
                    }
                    if a.root == FileRoot.organized { used[Audit.fold(a.path!)] = nil }
                    used[Audit.fold(path)] = a.id
                    changes[e.owners[a.id]!, default: []].append((a, path))
                }
                for (owner, some) in changes {
                    var o = try store.overlay(owner)
                    for (a, path) in some { o.place(a.id, at: path) }
                    try store.save(o)
                }
            }
            progress(entries.count, entries.count)
            if report.done > 0 { _ = try rebuildIndex() }
            return report
        }
    }

    /// Goes back to the files Zotero uses. The copies stay; files added in TSBib keep their place.
    public func forgetOrganizedCopies() throws -> Int {
        try exclusively {
            var n = 0
            for var o in try store.loadOverlays().records { if let some = o.organized { n += some.count; o.organized = nil; try store.save(o) } }
            _ = try rebuildIndex()
            return n
        }
    }
}

extension Overlay {
    mutating func place(_ id: String, at path: String) {
        if let n = files?.firstIndex(where: { $0.id == id }) {
            files![n].root = FileRoot.organized
            files![n].path = path
        } else { organized = (organized ?? [:]).merging([id: path]) { $1 } }
    }
}
