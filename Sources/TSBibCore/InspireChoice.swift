import Foundation

/// Naming the INSPIRE paper a record is about, where its identifiers lead to another one or to none.
extension Lookup.Record {
    /// The data for a record the user says is this paper. If it does not look like the same paper,
    /// nothing of the record's own data is kept.
    func chosen(for item: Item) -> Remote.Record {
        if isSamePaper(as: item), let r = described(for: item) { return r }
        let nothing = Item(id: item.id, type: "document", fields: [:], sortDate: nil, creators: [], tags: [], collections: [],
                           attachments: [], notes: [], relations: [:], dateAdded: "", dateModified: "")
        var r = described(for: nothing)!
        r.whole = true
        // An empty number says that one found elsewhere in the record is wrong.
        r.fields["arXiv"] = r.fields["arXiv"] ?? ""
        return r
    }

    private func isSamePaper(as item: Item) -> Bool {
        func plain(_ s: String) -> String { s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber } }
        guard let own = item.title.map({ plain(SearchText.plainTitle($0)) }), !own.isEmpty,
              titles?.contains(where: { plain(SearchText.plainTitle($0.text ?? "")) == own }) == true else { return false }
        if let a = item.arxivID, let all = arxiv_eprints, !all.isEmpty, !all.contains(where: { $0.value.lowercased() == a }) { return false }
        if let d = item.doi, d.hasPrefix("10."), !d.hasPrefix("10.48550/"), let all = dois, !all.isEmpty,
           !all.contains(where: { $0.value.lowercased() == d }) { return false }
        let mine = Set(item.creators.map { plain($0.last) }), theirs = Set(fetched.creators.map { plain($0.last) })
        return mine.isEmpty || theirs.isEmpty || !mine.isDisjoint(with: theirs)
    }
}

/// What a record would become, to be looked at before it is stored.
public struct InspireChoice: Sendable {
    public struct Change: Equatable, Identifiable, Sendable {
        public var label, old, new: String
        public var id: String { label }
    }
    public let id: String
    public let title: String
    public var recid: Int { remote.recid! }
    public var texkey: String? { remote.texkey }
    /// What the user has edited, except the identifiers, which INSPIRE's always replace.
    public let edits: [String]
    /// Another record that is this paper.
    public let other: (id: String, title: String)?
    let remote: Remote
    let before, keeping, replacing: Entry

    public func changes(keepingEdits: Bool) -> [Change] {
        let new = keepingEdits ? keeping : replacing, a = Draft(before), b = Draft(new)
        func type(_ t: String) -> String { Draft.types.first { $0.id == t }?.label ?? t }
        func names(_ c: [Creator]) -> String { c.prefix(8).map(\.displayName).joined(separator: ", ") + (c.count > 8 ? " ほか（全 \(c.count) 名）" : "") }
        var out: [Change] = []
        for f in Draft.allFields where a.values[f.id] != b.values[f.id] { out.append(.init(label: f.label, old: a.values[f.id] ?? "", new: b.values[f.id] ?? "")) }
        if a.creators != b.creators { out.insert(.init(label: "著者", old: names(a.creators), new: names(b.creators)), at: out.first?.label == "題名" ? 1 : 0) }
        if a.type != b.type { out.append(.init(label: "種類", old: type(a.type), new: type(b.type))) }
        if before.remote?.texkey != remote.texkey { out.append(.init(label: "引用キー", old: before.remote?.texkey ?? "", new: remote.texkey ?? "")) }
        else if before.remote?.bibtex != remote.bibtex { out.append(.init(label: "BibTeX", old: "", new: "最新の内容")) }
        return out
    }
}

/// A record before INSPIRE's paper was chosen for it.
public struct BeforeChoice: Sendable {
    let overlay: Overlay
    let remote: Remote?
}

extension Remote {
    static func chosenQuery(_ recid: Int) -> String { "inspire \(recid)" }

    init(id: String, chosen r: Lookup.Record, for item: Item, bibtex: String?) {
        self.init(id: id, query: Self.chosenQuery(r.control_number), doi: r.fetched.fields["DOI"]?.lowercased())
        take(r, for: item)
        record = r.chosen(for: item)
        self.bibtex = bibtex
    }
}

extension Overlay {
    /// INSPIRE's paper `recid` from now on.
    mutating func choose(_ recid: Int, keepingEdits: Bool) {
        inspire = recid
        ownData = nil
        if !keepingEdits { takeEdits(from: Overlay(id: id)) }
        // Identifiers typed earlier belong to what the record was taken for.
        fields?["DOI"] = nil
        fields?["arXiv"] = nil
        if fields?.isEmpty == true { fields = nil }
    }
}

extension Library {
    /// The one paper named by an INSPIRE address or number, an arXiv number or a DOI.
    public static func inspireReference(_ text: String) -> Reference? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }) { return Int(s).map(Reference.inspire) }
        let r = Reference.parse(s)
        return r.found.count == 1 && r.unknown.isEmpty ? r.found[0] : nil
    }

    /// Asks INSPIRE for a paper and works out what the record would become. Writes nothing.
    public func inspireChoice(_ reference: Reference, for id: String, _ lookup: Lookup = Lookup()) async throws -> InspireChoice {
        let raw = try store.item(id), now = try store.overlay(id), before = try entry(id)
        let found: Lookup.Record?
        switch reference {
        case .inspire(let n): found = try await lookup.records(["recid:\(n)"], complete: true).first { $0.control_number == n }
        case .arxiv(let a): found = try await lookup.records(["arxiv:\"\(a)\""], complete: true).first { $0.arxiv_eprints?.contains { $0.value.lowercased() == a } == true }
        case .doi(let short):
            let full = short.hasPrefix("10/") ? try await lookup.resolve(shortDOI: short) : short
            guard let d = full else { found = nil; break }
            found = try await lookup.records(["doi:\"\(d.replacingOccurrences(of: "\"", with: ""))\""], complete: true).first { $0.dois?.contains { $0.value.lowercased() == d } == true }
        }
        guard let r = found else { throw TSBibError("INSPIRE に見つかりません：\(reference)") }
        let entries = try await lookup.bibtex([r.control_number])
        let remote = Remote(id: id, chosen: r, for: raw, bibtex: r.texkeys?.first.flatMap { entries[$0] })

        func result(keepingEdits: Bool) throws -> Entry {
            var o = now
            o.choose(r.control_number, keepingEdits: keepingEdits)
            return try LibraryStore.combine([(raw, o, remote)] + before.merged.map { (try store.item($0), try store.overlay($0), try store.remote($0)) })
        }
        let arxiv = Set((r.arxiv_eprints ?? []).map { $0.value.lowercased() }), dois = Set((r.dois ?? []).map { $0.value.lowercased() })
        let other = try store.loadEntries().entries.first { e in
            e.item.id != id && !e.merged.contains(id) && (e.remote?.recid == r.control_number || e.arxivID.map(arxiv.contains) == true || e.doi.map { dois.contains($0.lowercased()) } == true)
        }
        var edits = Draft.allFields.filter { now.fields?[$0.id] != nil && !["DOI", "arXiv"].contains($0.id) }.map(\.label)
        if now.creators != nil { edits.append("著者") }
        if now.type != nil { edits.append("種類") }
        return InspireChoice(id: id, title: SearchText.plainTitle(r.fetched.fields["title"] ?? ""), edits: edits,
                             other: other.map { ($0.item.id, SearchText.plainTitle($0.item.title ?? "")) },
                             remote: remote, before: before, keeping: try result(keepingEdits: true), replacing: try result(keepingEdits: false))
    }

    /// Stores it. Files, notes, tags and collections stay. Call `reindex` afterwards.
    @discardableResult
    public func apply(_ choice: InspireChoice, keepingEdits: Bool) throws -> BeforeChoice {
        try exclusively {
            var o = try store.overlay(choice.id)
            let before = BeforeChoice(overlay: o, remote: try store.remote(choice.id))
            o.choose(choice.recid, keepingEdits: keepingEdits)
            // In this order an interruption leaves the record as it was, or without INSPIRE's data.
            try store.save(choice.remote)
            try store.save(o)
            return before
        }
    }

    public func undo(_ before: BeforeChoice) throws {
        let id = before.overlay.id
        try exclusively {
            var o = try store.overlay(id)
            o.takeEdits(from: before.overlay)
            o.inspire = before.overlay.inspire
            o.ownData = before.overlay.ownData
            try store.save(o)
            if let r = before.remote { try store.save(r) }
            else { try? FileManager.default.removeItem(at: store.remotesURL.appending(path: id + ".json")) }
        }
    }

    /// Goes by the record's identifiers again. Its own data show until INSPIRE is asked with them.
    public func releaseInspire(_ id: String) throws { try edit([id]) { $0.inspire = nil } }
    public func restoreInspire(_ recid: Int?, of id: String) throws { try edit([id]) { $0.inspire = recid } }
}
