import Foundation
import Synchronization

/// Regular expressions used for every record; compiling them each time takes longer than matching.
enum Patterns {
    private static let known = Mutex([String: NSRegularExpression]())
    static func compiled(_ pattern: String) -> NSRegularExpression {
        known.withLock { k in
            if let r = k[pattern] { return r }
            let r = try! NSRegularExpression(pattern: pattern)
            k[pattern] = r
            return r
        }
    }
}

/// One bibliographic record as stored in `zotero/items/<id>.json`.
/// The on-disk format is specified in docs/FORMAT.md; bump `LibraryStore.formatVersion` on
/// incompatible changes.
public struct Item: Codable, Equatable, Sendable {
    public var id: String
    public var type: String
    /// Zotero field name -> value, verbatim (except `date`, see `sortDate`).
    public var fields: [String: String]
    /// `YYYY-MM-DD`, with 00 for unknown month/day.
    public var sortDate: String?
    public var creators: [Creator]
    public var tags: [Tag]
    public var collections: [String]
    public var attachments: [Attachment]
    public var notes: [Note]
    /// Predicate -> target ids (`dc:replaces` records past merges in Zotero).
    public var relations: [String: [String]]
    public var dateAdded: String
    public var dateModified: String

    public var title: String? { fields["title"] }
    public var doi: String? { Identifiers.doi(in: fields) }
    public var arxivID: String? { Identifiers.arxiv(in: fields) }
    public var year: Int? { sortDate.flatMap { Int($0.prefix(4)) }.flatMap { $0 > 0 ? $0 : nil } }
}

public struct Creator: Codable, Equatable, Sendable {
    public var role: String
    public var first: String?
    /// Family name, or the whole name for single-field names such as collaborations.
    public var last: String

    public init(role: String, first: String?, last: String) {
        self.role = role
        self.first = first
        self.last = last
    }
}

public struct Tag: Codable, Equatable, Sendable {
    public var name: String
    public var automatic: Bool
}

public struct Attachment: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case file, url }
    public var id: String
    public var kind: Kind
    /// What this file is ("arXiv 版", "補足資料"); given in TSBib, never present in the Zotero layer.
    public var label: String? = nil
    /// For an organized copy, the file it was made from; never stored.
    public var original: Place? = nil
    public struct Place: Codable, Equatable, Sendable { public var root, path: String? }
    public var title: String?
    public var contentType: String?
    /// Name of a file root; each Mac maps it to a directory in its own config.
    public var root: String?
    /// Path relative to `root`, exactly as Zotero recorded it.
    public var path: String?
    public var url: String?
    public var note: String?
    public var tags: [Tag]
    public var annotations: [Annotation]
    public var dateAdded: String
    public var dateModified: String
}

public struct Annotation: Codable, Equatable, Sendable {
    public var id: String
    public var type: Int
    public var text: String?
    public var comment: String?
    public var color: String?
    public var pageLabel: String?
    public var sortIndex: String
    public var position: String
}

public struct Note: Codable, Equatable, Sendable {
    public var id: String
    public var html: String
    public var tags: [Tag]
    public var dateAdded: String
    public var dateModified: String
}

public struct Collection: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var parent: String?
    /// Deleted in TSBib; never present in the Zotero layer.
    public var deleted: Bool? = nil
}

public enum FileRoot {
    public static let papers = "papers"
    public static let zoteroStorage = "zotero-storage"
    /// Files added in TSBib, inside the library itself.
    public static let added = "files"
    /// Sorted by year and named after the paper, next to the library.
    public static let organized = "organized"
}

extension Attachment {
    /// Name of the file in the full-text index; nil if its text is not indexed.
    public var textKey: String? {
        // The text index stays with the file from Zotero: its copy may not have arrived on this Mac.
        if let original { return original.root == FileRoot.papers ? original.path : nil }
        return switch root {
        case FileRoot.papers: path
        case FileRoot.added: path.map { FullText.addedPrefix + $0 }
        case FileRoot.organized: path.map { FullText.organizedPrefix + $0 }
        default: nil
        }
    }
    public var fileName: String { ((path ?? title ?? "") as NSString).lastPathComponent }
}

public enum Identifiers {
    /// Normalised DOI. Short DOIs ("10/abc", from shortdoi.org) are kept as they are: mapping them
    /// to full DOIs needs a lookup, so a short and a full DOI of the same paper do not compare equal.
    public static func doi(in fields: [String: String]) -> String? {
        guard var s = fields["DOI"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return nil }
        for prefix in ["https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "http://dx.doi.org/", "doi:"]
        where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return s.hasPrefix("10.") || s.hasPrefix("10/") ? s : nil
    }

    /// arXiv identifier without version suffix, from the places Zotero translators put it.
    public static func arxiv(in fields: [String: String]) -> String? {
        let id = #"(\d{4}\.\d{4,5}|[a-z][a-z-]*(?:\.[A-Za-z]{2})?/\d{7})"#
        if let own = fields["arXiv"] {      // typed in TSBib
            let m = Patterns.compiled(#"(?i)^\s*(?:https?://arxiv\.org/abs/|arxiv:)?\s*"# + id + #"(?:v\d+)?\s*$"#)
                .firstMatch(in: own, range: NSRange(own.startIndex..., in: own))
            return m.flatMap { Range($0.range(at: 1), in: own) }.map { own[$0].lowercased() }
        }
        let sources: [(String, String)] = [
            ("extra", #"(?im)^\s*arxiv:\s*(?:arxiv:)?"# + id),
            ("archiveID", #"(?i)^\s*(?:arxiv:)?"# + id),
            ("DOI", #"(?i)10\.48550/arxiv\."# + id),
            ("url", #"(?i)arxiv\.org/(?:abs|pdf|html)/"# + id),
            ("publicationTitle", #"(?i)arxiv:\s*"# + id),
        ]
        for (field, pattern) in sources {
            guard let value = fields[field],
                  let m = Patterns.compiled(pattern).firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let r = Range(m.range(at: 1), in: value) else { continue }
            return String(value[r]).lowercased()
        }
        return nil
    }
}
