import Foundation

/// Bibliographic data taken over from INSPIRE. They cover Zotero's and lie under the user's edits.
extension Remote {
    public struct Record: Codable, Equatable, Sendable {
        /// nil: INSPIRE says nothing more precise than the record itself.
        public var type: String?
        public var fields: [String: String]
        public var creators: [Creator]
        /// These are all the data there are: nothing of the record's own shows through.
        public var whole: Bool? = nil

        static let journalFields = ["publicationTitle", "volume", "issue", "pages"]

        func applied(to item: Item) -> Item {
            var i = item
            if whole == true {
                for f in Draft.allFields { i.fields[f.id] = nil }
                i.sortDate = nil
                i.creators = []
            }
            // Volume, issue and pages only make sense together with their journal.
            if fields["publicationTitle"] != nil { for k in Self.journalFields { i.fields[k] = nil } }
            i.fields.merge(fields) { $1 }
            if let date = fields["date"] { i.sortDate = Dates.sortable(date) ?? i.sortDate }
            i.type = type ?? i.type
            if !creators.isEmpty { i.creators = creators }
            return i
        }
    }
}

extension Lookup.Record {
    private static func number(_ s: String?) -> String? {
        s.flatMap { $0.firstMatch(of: /\d+/) }.map { String($0.output.drop { $0 == "0" }) }
    }

    /// INSPIRE lists an erratum under the paper it corrects. A record of the erratum alone must not
    /// be turned into one of the paper.
    func isErratum(_ item: Item) -> Bool {
        let notice = /^\W*(erratum|errata|corrigendum|addendum|publisher.s note|editorial note|retraction)\b/.ignoresCase()
        if let t = item.title, SearchText.plainTitle(t).firstMatch(of: notice) != nil,
           titles?.contains(where: { ($0.text ?? "").firstMatch(of: notice) != nil }) != true { return true }
        guard let v = Self.number(item.fields["volume"]), let p = Self.number(item.fields["pages"]) else { return false }
        let here = (publication_info ?? []).filter { Self.number($0.journal_volume) == v && Self.number($0.page_start ?? $0.artid) == p }
        return !here.isEmpty && here.allSatisfy { ["erratum", "addendum"].contains($0.material) }
    }

    /// The data for an existing record, or nil if they describe another publication.
    /// `asPaper`: of the paper, although the record is one of its erratum.
    func described(for item: Item, asPaper: Bool = false) -> Remote.Record? {
        var item = item
        if asPaper { for k in ["title", "volume", "pages", "DOI", "url"] { item.fields[k] = nil } }
        guard asPaper || !isErratum(item) else { return nil }
        var r = self
        // Published more than once: the place the record names.
        if let v = Self.number(item.fields["volume"]), let p = Self.number(item.fields["pages"]),
           let n = publication_info?.firstIndex(where: {
               $0.journal_title != nil && Self.number($0.journal_volume) == v && Self.number($0.page_start ?? $0.artid) == p
           }) {
            var own = r.publication_info!.remove(at: n)
            own.material = nil
            r.publication_info!.insert(own, at: 0)
        }
        // Old INSPIRE titles are often all capitals.
        func shouts(_ t: String) -> Bool { let l = t.filter(\.isLetter); return l.count(where: \.isUppercase) * 4 > l.count * 3 }
        r.titles = (titles ?? []).filter { !shouts($0.text ?? "") } + (titles ?? []).filter { shouts($0.text ?? "") }
        if let t = r.titles?.first?.text, shouts(t), let own = item.title, !shouts(own) {
            func letters(_ s: String) -> String { SearchText.plainTitle(s).lowercased().filter { $0.isLetter || $0.isNumber } }
            if letters(own) == letters(t) { r.titles = [.init(title: SearchText.plainTitle(own))] }
        }
        let f = r.fetched, hasJournal = f.fields["publicationTitle"] != nil
        var fields = f.fields
        for key in ["url", "repository"] where !(item.fields[key] ?? "").isEmpty { fields[key] = nil }
        if let own = item.doi, let d = dois?.first(where: { $0.value.lowercased() == own }), !own.hasPrefix("10.48550/") { fields["DOI"] = d.value }
        // Without a journal INSPIRE's kind of document is a guess where Zotero's is more specific.
        let vague = ["journalArticle", "preprint", "webpage", "document", "manuscript"].contains(item.type)
        let published = !(item.fields["volume"] ?? "").isEmpty
        let keepsType = !hasJournal && (f.type == "journalArticle" || f.type == "preprint") && (!vague || published || f.type == item.type)
        return Remote.Record(type: keepsType ? nil : f.type, fields: fields, creators: f.creators)
    }
}

extension Library {
    public struct InspireReport: Sendable {
        public var asked = 0, applied = 0
        /// Records of an erratum, left as they are.
        public var errata: [String] = []
        public var missing: [String] = []
    }

    /// Takes over INSPIRE's present data, BibTeX included, for every record INSPIRE is known to have,
    /// or for some of them. Everything is fetched before anything is written.
    public func adoptInspire(_ lookup: Lookup = Lookup(), only: Set<String>? = nil, progress: @Sendable @escaping (Int, Int) -> Void) async throws -> InspireReport {
        let fd = try lockForWriting()
        defer { Self.unlock(fd) }
        let chosen = Dictionary(uniqueKeysWithValues: try store.loadOverlays().records.compactMap { o in o.inspire.map { (o.id, $0) } })
        // What belongs to another paper than the chosen one is left to `lookUp`.
        let remotes = try (only.map { try $0.sorted().compactMap(store.remote) } ?? store.loadRemotes().records)
            .filter { r in r.recid != nil && chosen[r.id].map { $0 == r.recid } ?? true }
        let all = try only.map { try $0.map(store.item) } ?? store.loadAllItems().records
        let items = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let ids = Set(remotes.compactMap(\.recid)).sorted()
        var records: [Int: Lookup.Record] = [:], bibtex: [String: String] = [:]
        for start in stride(from: 0, to: ids.count, by: Lookup.batchSize) {
            let batch = ids[start..<min(start + Lookup.batchSize, ids.count)]
            async let entries = lookup.bibtex(Array(batch))
            for r in try await lookup.records(batch.map { "recid:\($0)" }, complete: true) { records[r.control_number] = r }
            bibtex.merge(try await entries) { $1 }
            progress(start + batch.count, ids.count)
        }
        var report = InspireReport(), changed = false
        for var r in remotes {
            let old = r
            guard let item = items[r.id] else { continue }
            report.asked += 1
            guard let found = records[r.recid!] else { report.missing.append(r.id); continue }
            let entry = found.texkeys?.first.flatMap { bibtex[$0] } ?? r.bibtex
            if chosen[r.id] != nil { r = Remote(id: r.id, chosen: found, for: item, bibtex: entry) }
            else { r.take(found, for: item, asPaper: try store.overlay(r.id).describesPaper == true); r.bibtex = entry }
            if r.record == nil { report.errata.append(r.id) } else { report.applied += 1 }
            if r != old { try store.save(r); changed = true }
        }
        if changed { _ = try rebuildIndex() }
        return report
    }

    public enum UpdateResult: Equatable, Sendable {
        case noIdentifier, notFound
        /// Labels of what is different now.
        case updated([String])
    }

    /// Brings one record, with those merged into it, up to date with INSPIRE.
    public func updateFromInspire(_ id: String, _ lookup: Lookup = Lookup()) async throws -> UpdateResult {
        let before = try entry(id)
        var known: Set<String> = [], unknown: Set<String> = []
        for i in [id] + before.merged {
            let raw = try store.item(i), o = try store.overlay(i), e = LibraryStore.edited(raw, o)
            if LibraryStore.applicable(try store.remote(i), raw, o)?.recid != nil { known.insert(i) }
            else if o.inspire != nil || e.doi != nil || e.arxivID != nil { unknown.insert(i) }
        }
        guard !known.isEmpty || !unknown.isEmpty else { return .noIdentifier }
        if !known.isEmpty {
            // INSPIRE may have joined the record with another one; its identifiers lead there.
            unknown.formUnion(try await adoptInspire(lookup, only: known) { _, _ in }.missing)
        }
        if !unknown.isEmpty { _ = try await lookUp(lookup, only: unknown) { _, _ in } }
        let after = try entry(id)
        guard after.remote?.recid != nil else { return .notFound }
        var changed = Draft.allFields.filter { (before.item.fields[$0.id] ?? "") != (after.item.fields[$0.id] ?? "") }.map(\.label)
        if before.item.creators != after.item.creators { changed.append("著者") }
        if before.item.type != after.item.type { changed.append("種類") }
        if before.remote?.bibtex != after.remote?.bibtex { changed.append("BibTeX") }
        return .updated(changed)
    }

    /// Back to the records' own data everywhere.
    public func dropInspire() throws -> Int {
        try exclusively {
            let some = try store.loadRemotes().records.filter { $0.record != nil }
            for var r in some { r.record = nil; try store.save(r) }
            _ = try rebuildIndex()
            return some.count
        }
    }

    /// Whether one record shows its own data instead of INSPIRE's.
    public func useOwnData(_ own: Bool, for id: String) throws { try edit([id]) { $0.ownData = own ? true : nil } }
}
