import Foundation
import TSBibCore

/// What is asked when files to be taken in are in the library already.
struct IdenticalFiles: Sendable {
    var urls: [URL]
    var existing: [URL: [ExistingFile]]
    /// The record they are to be attached to; nil for new records.
    var record: String?

    /// Files the library has, and those it has not.
    var known: [URL] { urls.filter { existing[$0] != nil } }
    var others: [URL] { urls.filter { existing[$0] == nil } }
    private func isHere(_ u: URL) -> Bool { record != nil && existing[u]?.contains { $0.recordID == record } == true }
    /// Attaching a file twice to one record is never wanted.
    var allowed: [URL] { urls.filter { !isHere($0) } }
    /// Records other than this one that have a file the user may still want.
    var elsewhere: [ExistingFile] { known.filter { !isHere($0) }.compactMap { existing[$0]?.first } }

    var message: String {
        let shown = 8
        var lines = known.prefix(shown).map { u in
            let name = urls.count == 1 ? "このファイル" : "『\(u.lastPathComponent)』"
            return isHere(u) ? "\(name)は、この文献にすでに付いています" : "\(name)と全く同じファイルが、\(existing[u]![0].description)に付いています"
        }
        if known.count > shown { lines.append("ほか \(known.count - shown) 個") }
        return lines.joined(separator: "\n")
    }
}
