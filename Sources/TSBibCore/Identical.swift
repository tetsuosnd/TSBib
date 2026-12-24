import Foundation

/// Where a file about to be taken in is in the library already.
public struct ExistingFile: Equatable, Sendable {
    public var recordID: String
    public var title: String
    /// First author, if any, and year.
    public var authors: String?
    public var year: Int?
    public var fileName: String

    public var description: String {
        let by = [authors, year.map(String.init)].compactMap { $0 }.joined(separator: "、")
        return "「\(title)」" + (by.isEmpty ? "" : "（\(by)）")
    }
}

extension Library {
    /// The shown files whose content is exactly that of a source, one entry per record. Contents are
    /// read only where the sizes agree, so this takes little more than asking for all sizes. Files
    /// that are not on this Mac are not compared. Goes by the index.
    public func existingFiles(like sources: [URL]) throws -> [URL: [ExistingFile]] {
        func size(_ url: URL) -> Int64? {
            var s = stat()
            return stat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFREG ? s.st_size : nil
        }
        var bySize: [Int64: [URL]] = [:]
        for u in Set(sources) { if let n = size(u) { bySize[n, default: []].append(u) } }
        guard !bySize.isEmpty else { return [:] }

        let db = try index().db
        var out: [URL: [ExistingFile]] = [:]
        let files = try db.query("SELECT itemID,root,path FROM attachments WHERE kind='file' AND path IS NOT NULL ORDER BY itemID,id") {
            (id: $0.text(0)!, root: $0.text(1), path: $0.text(2)!)
        }
        for f in files {
            guard let url = url(root: f.root, path: f.path), let n = size(url), let same = bySize[n], Self.isDownloaded(url) == true else { continue }
            for s in same where out[s]?.contains(where: { $0.recordID == f.id }) != true && FileManager.default.contentsEqual(atPath: s.path, andPath: url.path) {
                let names = try db.query("SELECT last FROM creators WHERE itemID=? ORDER BY position", [.text(f.id)]) { $0.text(0) ?? "" }
                let (title, year) = try db.query("SELECT title,year FROM items WHERE id=?", [.text(f.id)]) { ($0.text(0), $0.int(1)) }.first ?? (nil, nil)
                out[s, default: []].append(ExistingFile(recordID: f.id, title: title ?? "（題名なし）", authors: names.first.map { $0 + (names.count > 1 ? " ほか" : "") },
                                                        year: year.flatMap { $0 == 0 ? nil : $0 }, fileName: url.lastPathComponent))
            }
        }
        return out
    }
}
