import Foundation

/// The editable part of a record, as filled into the form.
public struct Draft: Equatable, Sendable {
    public var type: String
    public var values: [String: String]
    public var creators: [Creator]

    public struct Field: Identifiable, Sendable {
        public var id, label: String
    }

    public static let types: [(id: String, label: String)] = [
        ("journalArticle", "論文"), ("preprint", "プレプリント"), ("book", "本"), ("bookSection", "本の章"),
        ("conferencePaper", "会議録"), ("thesis", "学位論文"), ("report", "報告書"), ("presentation", "発表"),
        ("document", "文書"), ("webpage", "ウェブページ"), ("manuscript", "原稿")]
    public static let roles: [(id: String, label: String)] = [
        ("author", "著者"), ("editor", "編者"), ("translator", "訳者"), ("presenter", "発表者"),
        ("bookAuthor", "本の著者"), ("seriesEditor", "叢書の編者")]

    private static let labels = [
        "title": "題名", "publicationTitle": "掲載誌", "bookTitle": "本の題名", "proceedingsTitle": "会議録名", "volume": "巻",
        "issue": "号", "pages": "ページ", "series": "叢書", "edition": "版", "publisher": "出版社", "university": "大学",
        "institution": "機関", "place": "場所", "meetingName": "会議名", "date": "発行日", "DOI": "DOI", "arXiv": "arXiv",
        "ISBN": "ISBN", "url": "URL", "abstractNote": "要旨"]

    /// Every editable field in the order of the forms.
    static let allFields: [Field] = ["title", "publicationTitle", "bookTitle", "proceedingsTitle", "series", "volume", "issue", "pages",
        "edition", "publisher", "university", "institution", "meetingName", "place", "date", "DOI", "arXiv", "ISBN", "url", "abstractNote"]
        .map { Field(id: $0, label: labels[$0]!) }

    /// Fields to show for a type, except title and abstract.
    public static func fields(for type: String) -> [Field] {
        let own: [String] = switch type {
        case "journalArticle": ["publicationTitle", "volume", "issue", "pages"]
        case "book": ["series", "volume", "edition", "publisher", "place", "ISBN"]
        case "bookSection": ["bookTitle", "series", "volume", "pages", "publisher", "place", "ISBN"]
        case "conferencePaper": ["proceedingsTitle", "volume", "pages", "publisher", "place", "ISBN"]
        case "thesis": ["university", "place"]
        case "report": ["institution", "place"]
        case "presentation": ["meetingName", "place"]
        case "document": ["publisher", "place"]
        default: []
        }
        return (own + ["date", "DOI", "arXiv", "url"]).map { Field(id: $0, label: labels[$0]!) }
    }

    public init(_ e: Entry) {
        type = e.item.type
        values = [:]
        for key in Self.labels.keys { values[key] = e.item.fields[key] ?? "" }
        values["DOI"] = e.doi ?? e.item.fields["DOI"] ?? ""
        values["arXiv"] = e.arxivID ?? ""
        creators = e.item.creators
        normalize()
    }

    /// Removes surrounding blanks and empty names.
    public mutating func normalize() {
        values = values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        creators = creators.compactMap { c in
            let last = c.last.trimmingCharacters(in: .whitespaces), first = (c.first ?? "").trimmingCharacters(in: .whitespaces)
            if last.isEmpty { return first.isEmpty ? nil : Creator(role: c.role, first: nil, last: first) }
            return Creator(role: c.role, first: first.isEmpty ? nil : first, last: last)
        }
    }

    /// Why this cannot be saved, looking only at what was changed.
    public func problem(comparedTo initial: Draft) -> String? {
        var d = self
        d.normalize()
        func changed(_ key: String) -> String? {
            let v = d.values[key] ?? ""
            return v == initial.values[key] || v.isEmpty ? nil : v
        }
        if d.values["title"] == "", initial.values["title"] != "" { return "題名が空です" }
        if let v = changed("date"), Dates.sortable(v) == nil { return "発行日から年を読み取れません（例：2024-05-14、2024）" }
        if let v = changed("DOI"), Identifiers.doi(in: ["DOI": v]) == nil { return "DOI の形ではありません（例：10.1103/PhysRevD.36.2474）" }
        if let v = changed("arXiv"), Identifiers.arxiv(in: ["arXiv": v]) == nil { return "arXiv 番号の形ではありません（例：2401.07838）" }
        return nil
    }
}

enum Dates {
    /// `YYYY-MM-DD` with 00 for unknown parts, from what people type; nil without a year.
    static func sortable(_ s: String) -> String? {
        func numbers(_ pattern: String) -> [Int]? {
            guard let m = Patterns.compiled(pattern).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).flatMap { Int(s[$0]) } ?? 0 }
        }
        var y = 0, m = 0, d = 0
        if let n = numbers(#"(?<!\d)(\d{4})\s*[-/.年]\s*(\d{1,2})(?!\d)(?:\s*[-/.月]\s*(\d{1,2})(?!\d))?"#) { (y, m, d) = (n[0], n[1], n[2]) }
        else if let n = numbers(#"(?<!\d)(\d{1,2})/(\d{4})(?!\d)"#) { (m, y) = (n[0], n[1]) }
        else if let n = numbers(#"(?<!\d)(\d{4})(?!\d)"#) { y = n[0] }
        guard y > 0 else { return nil }
        if !(1...12).contains(m) { (m, d) = (0, 0) }
        if !(1...31).contains(d) { d = 0 }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }
}

extension Overlay {
    /// Whether bibliographic data was changed (as opposed to merging).
    public var hasEdits: Bool { fields != nil || type != nil || creators != nil }

    mutating func takeEdits(from o: Overlay) { fields = o.fields; type = o.type; creators = o.creators }
}

extension Library {
    /// Stores what differs between `initial` and `draft`. A value set back to Zotero's is no longer
    /// an edit. Returns the previous state for `restoreEdits`.
    @discardableResult
    public func saveEdits(_ id: String, from initial: Draft, to draft: Draft) throws -> Overlay {
        var draft = draft
        draft.normalize()
        if let p = draft.problem(comparedTo: initial) { throw TSBibError(p) }
        let base = try Draft(entry(id, ignoringEdits: true))
        let before = try store.overlay(id), remote = try store.remote(id)
        try edit([id]) { o in
            var f = o.fields ?? [:]
            for (key, value) in draft.values where value != initial.values[key] {
                f[key] = value == base.values[key] ? nil : value
            }
            o.fields = f.isEmpty ? nil : f
            // Another number typed in means another paper than the one chosen.
            let known = [remote?.doi, remote?.journal?.doi?.lowercased(), remote?.arxiv?.lowercased()].compactMap { $0 }
            for key in ["DOI", "arXiv"] {
                if let v = f[key], !v.isEmpty, v != initial.values[key], !known.contains(v.lowercased()) { o.inspire = nil }
            }
            if draft.type != initial.type { o.type = draft.type == base.type ? nil : draft.type }
            if draft.creators != initial.creators { o.creators = draft.creators == base.creators ? nil : draft.creators }
        }
        return before
    }

    /// Puts the bibliographic edits back to an earlier state; merging is not affected.
    public func restoreEdits(_ earlier: Overlay) throws { try edit([earlier.id]) { $0.takeEdits(from: earlier); $0.inspire = earlier.inspire } }

    /// Back to Zotero's data.
    @discardableResult
    public func discardEdits(_ id: String) throws -> Overlay {
        let before = try store.overlay(id)
        try edit([id]) { $0.takeEdits(from: Overlay(id: id)) }
        return before
    }
}
