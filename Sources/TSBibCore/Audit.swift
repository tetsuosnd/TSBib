import Foundation

/// Compares attachment records with the files on disk. Read-only; does not trigger downloads of
/// online-only (cloud placeholder) files because it only looks at metadata.
public struct Audit: Sendable {
    public struct Reference: Sendable { public var itemID, attachmentID, root, path: String }
    public var checked = 0
    public var missing: [Reference] = []
    /// Same name up to letter case: opens fine on this Mac, breaks on a case-sensitive volume.
    public var caseMismatch: [Reference] = []
    /// Root is not configured or its folder does not exist, so nothing could be checked.
    public var unresolvable: [Reference] = []
    /// Files under `papers` that no record refers to.
    public var orphans: [String] = []
    public var onlineOnly: [String] = []
    /// Paths used by more than one attachment.
    public var shared: [String: [Reference]] = [:]

    public init(items: [Item], roots: [String: URL]) throws {
        var disk: [String: [String: String]] = [:]     // root -> folded path -> NFC path
        for (name, url) in roots {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let files = try Self.files(under: url)
            disk[name] = Dictionary(files.map { (Self.fold($0.path), $0.path) }, uniquingKeysWith: { a, _ in a })
            if name == FileRoot.papers { onlineOnly = files.filter(\.onlineOnly).map(\.path).sorted() }
        }
        var used: [String: [Reference]] = [:]
        for i in items {
            for a in i.attachments where a.kind == .file {
                checked += 1
                // Zotero still uses the file an organized copy was made from.
                if let o = a.original, o.root == FileRoot.papers, let p = o.path {
                    used[Self.fold(p), default: []].append(Reference(itemID: i.id, attachmentID: a.id, root: FileRoot.papers, path: p))
                }
                let ref = Reference(itemID: i.id, attachmentID: a.id, root: a.root ?? "", path: a.path ?? "")
                guard let path = a.path else { missing.append(ref); continue }
                guard let root = a.root else {
                    if !FileManager.default.fileExists(atPath: path) { missing.append(ref) }
                    continue
                }
                guard let files = disk[root] else { unresolvable.append(ref); continue }
                let nfc = path.precomposedStringWithCanonicalMapping
                guard let found = files[Self.fold(nfc)] else { missing.append(ref); continue }
                if found != nfc { caseMismatch.append(ref) }
                if root == FileRoot.papers { used[Self.fold(nfc), default: []].append(ref) }
            }
        }
        orphans = (disk[FileRoot.papers] ?? [:]).filter { used[$0.key] == nil }.map(\.value).sorted()
        for refs in used.values where refs.count > 1 { shared[refs[0].path] = refs }
    }

    static func fold(_ s: String) -> String { s.precomposedStringWithCanonicalMapping.lowercased() }

    static func files(under root: URL) throws -> [(path: String, onlineOnly: Bool)] {
        guard let e = FileManager.default.enumerator(atPath: root.path) else {
            throw TSBibError("フォルダを読めません: \(root.path)")
        }
        var out: [(String, Bool)] = []
        while let p = e.nextObject() as? String {
            var s = stat()
            guard lstat(root.path + "/" + p, &s) == 0, s.st_mode & S_IFMT == S_IFREG,
                  !(p as NSString).lastPathComponent.hasPrefix(".") else { continue }
            out.append((p.precomposedStringWithCanonicalMapping, s.st_size > 0 && s.st_blocks == 0))
        }
        return out
    }
}
