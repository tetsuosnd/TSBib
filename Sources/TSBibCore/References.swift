import Foundation

/// Something the user pasted that names one paper.
public enum Reference: Hashable, Sendable, CustomStringConvertible {
    case inspire(Int), arxiv(String), doi(String)

    public var description: String {
        switch self {
        case .inspire(let n): "INSPIRE \(n)"
        case .arxiv(let a): "arXiv:\(a)"
        case .doi(let d): d
        }
    }

    /// INSPIRE and arXiv addresses, arXiv numbers and DOIs (also inside a publisher's address),
    /// separated by blanks or line breaks. `unknown` holds what is none of these.
    public static func parse(_ text: String) -> (found: [Reference], unknown: [String]) {
        var found: [Reference] = [], unknown: [String] = []
        let joined = text.replacingOccurrences(of: #"(?i)\b(doi|arxiv):\s+"#, with: "$1:", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\s)\[[A-Za-z.-]+\]"#, with: "", options: .regularExpression)      // "[hep-ph]"
        for word in joined.split(whereSeparator: \.isWhitespace).map(String.init) {
            if let r = one(word) { if !found.contains(r) { found.append(r) } } else { unknown.append(word) }
        }
        return (found, unknown)
    }

    static func one(_ word: String) -> Reference? {
        func group(_ pattern: String, _ s: String) -> String? {
            guard let m = try! NSRegularExpression(pattern: "(?i)" + pattern).firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return Range(m.range(at: 1), in: s).map { String(s[$0]) }
        }
        let s = word.trimmingCharacters(in: CharacterSet(charactersIn: ",;<>\"'、。").union(.whitespaces))
        if let n = group(#"inspirehep\.net/(?:api/)?(?:literature|record)/(\d+)"#, s).flatMap(Int.init) { return .inspire(n) }
        let id = #"(\d{4}\.\d{4,5}|[a-z][a-z-]*(?:\.[a-z]{2})?/\d{7})(?:v\d+)?"#
        if let a = group(#"^(?:https?://)?(?:[a-z]+\.)?arxiv\.org/(?:abs|pdf|html|format|ps)/"# + id, s)
            ?? group(#"10\.48550/arxiv\."# + id, s) ?? group("^(?:arxiv:)?" + id + #"\.?$"#, s) { return .arxiv(a.lowercased()) }
        let isAddress = s.lowercased().hasPrefix("http"), plain = s.removingPercentEncoding ?? s
        guard var d = group(isAddress ? #"/(10\.\d{4,9}/[^\s?#]+|10/[a-z0-9]+$)"# : #"^(?:doi:|(?:dx\.)?doi\.org/)?(10\.\d{4,9}/\S+|10/[a-z0-9]+)$"#, plain) else { return nil }
        if isAddress, group(#"^https?://(?:dx\.)?(doi)\.org/"#, s) == nil {
            d = d.replacingOccurrences(of: #"(?i)(?:\.pdf|/(?:pdf|full|abstract|meta|fulltext(?:\.html)?))$"#, with: "", options: .regularExpression)
        }
        while let last = d.last, ".,;".contains(last) { d.removeLast() }
        return .doi(d.lowercased())
    }
}

/// Bibliographic data for a new record.
struct Fetched: Sendable {
    var type = "journalArticle"
    var fields: [String: String] = [:]
    var creators: [Creator] = []
    var recid: Int?
    var record: Lookup.Record?
}

extension Lookup.Record {
    /// Prefers a text without MathML.
    private static func plain(_ all: [Text]?, preferring source: String? = nil) -> String? {
        let texts = (all ?? []).compactMap { t in t.text.map { (text: $0, source: t.source) } }
        let clean = texts.filter { !$0.text.contains("<math") }
        return (clean.first { source != nil && $0.source == source } ?? clean.first ?? texts.first)?.text
    }

    var fetched: Fetched {
        var f = Fetched()
        f.recid = control_number
        f.record = self
        let j = journal, kinds = Set(document_type ?? []), arxiv = arxiv_eprints?.first?.value
        let chapter = publication_info?.first { $0.page_start != nil }
        f.type = if kinds.contains("thesis") { "thesis" } else if kinds.contains("book") || kinds.contains("proceedings") { "book" }
            else if kinds.contains("book chapter") { "bookSection" } else if j != nil { "journalArticle" }
            else if kinds.contains("conference paper") { "conferencePaper" } else if kinds.contains("report") || kinds.contains("activity report") { "report" }
            else if arxiv != nil { "preprint" } else { "journalArticle" }
        var v: [String: String?] = ["title": Self.plain(titles), "abstractNote": Self.plain(abstracts, preferring: "arXiv"), "arXiv": arxiv,
                                    "DOI": dois?.first { !$0.value.lowercased().hasPrefix("10.48550/") }?.value]
        let printed = imprints?.first
        if let j { v["publicationTitle"] = j.title; v["volume"] = j.volume; v["issue"] = j.issue; v["pages"] = j.pages }
        switch f.type {
        case "book", "bookSection":
            v["publisher"] = printed?.publisher; v["place"] = printed?.place; v["ISBN"] = isbns?.first?.value
            if j == nil, let s = chapter?.page_start { v["pages"] = chapter?.page_end.map { "\(s)-\($0)" } ?? s }
        case "thesis": v["university"] = thesis_info?.institutions?.first?.name
        case "preprint": v["repository"] = "arXiv"
        default: break
        }
        let year: String? = j?.year.map { String($0) }
        let dates: [String?] = switch f.type {
        case "thesis": [thesis_info?.date, printed?.date, preprint_date]
        case "preprint": [preprint_date, earliest_date]
        default: [printed?.date, year, preprint_date, earliest_date]
        }
        v["date"] = dates.compactMap { $0 }.first
        v["url"] = "https://inspirehep.net/literature/\(control_number)"
        f.fields = v.compactMapValues { $0 }.filter { !$0.value.isEmpty }
        f.creators = (authors ?? []).compactMap { a in
            let roles = a.inspire_roles ?? []
            if roles.contains("supervisor") { return nil }
            let parts = a.full_name.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let last = parts.first, !last.isEmpty else { return nil }
            return Creator(role: roles.contains("editor") ? "editor" : "author", first: parts.count > 1 ? parts[1] : nil, last: last)
        } + (collaborations ?? []).map {
            Creator(role: "author", first: nil, last: $0.value.lowercased().contains("collaboration") ? $0.value : $0.value + " Collaboration")
        }
        if f.creators.isEmpty { f.creators = (corporate_author ?? []).map { Creator(role: "author", first: nil, last: $0) } }
        return f
    }
}

extension Lookup {
    /// Bibliographic data: from INSPIRE, or else from arXiv or the DOI's registration agency.
    /// nil if nobody knows the paper.
    func fetch(_ reference: Reference) async throws -> Fetched? {
        switch reference {
        case .inspire(let n): return try await records(["recid:\(n)"], complete: true).first { $0.control_number == n }?.fetched
        case .arxiv(let a):
            if let r = try await records(["arxiv:\"\(a)\""], complete: true).first(where: { $0.arxiv_eprints?.contains { $0.value.lowercased() == a } == true }) { return r.fetched }
            guard var f = try await arxivEntry(a) else { return nil }
            // arXiv knows the journal's DOI: the registered data are more complete.
            if let d = f.fields["DOI"], let published = try? await registered(d) {
                let summary = f.fields["abstractNote"]
                f = published
                f.fields["arXiv"] = a
                f.fields["abstractNote"] = f.fields["abstractNote"] ?? summary
            }
            return f
        case .doi(var d):
            if d.hasPrefix("10/") {
                guard let full = try await resolve(shortDOI: d) else { return nil }
                d = full
            }
            let quoted = d.replacingOccurrences(of: "\"", with: "")
            if let r = try await records(["doi:\"\(quoted)\""], complete: true).first(where: { $0.dois?.contains { $0.value.lowercased() == d } == true }) { return r.fetched }
            return try await registered(d)
        }
    }

    // MARK: arXiv

    func arxivEntry(_ id: String) async throws -> Fetched? {
        let (data, status) = try await get(URL(string: "https://export.arxiv.org/api/query?id_list=\(id)")!)
        if status == 400 || status == 404 { return nil }
        guard status == 200 else { throw TSBibError("arXiv の応答: \(status)") }
        guard let root = try XMLDocument(data: data, options: .nodeLoadExternalEntitiesNever).rootElement(),
              let entry = root.elements(forName: "entry").first else { return nil }
        func text(_ e: XMLElement, _ name: String) -> String? {
            e.children?.first { $0.localName == name }?.stringValue?.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        guard text(entry, "id")?.contains("/abs/") == true, let title = text(entry, "title") else { return nil }
        var f = Fetched(type: "preprint")
        f.fields = ["title": title, "arXiv": id, "repository": "arXiv", "url": "https://arxiv.org/abs/\(id)"]
        f.fields["abstractNote"] = text(entry, "summary")
        f.fields["date"] = text(entry, "published").map { String($0.prefix(10)) }
        f.fields["DOI"] = text(entry, "doi")
        f.creators = entry.elements(forName: "author").compactMap { text($0, "name") }.map { name in
            let words = name.split(separator: " ")
            return words.count < 2 || name.lowercased().contains("collaboration") ? Creator(role: "author", first: nil, last: name)
                : Creator(role: "author", first: words.dropLast().joined(separator: " "), last: String(words.last!))
        }
        return f
    }

    // MARK: Registration agencies

    private static func encoded(_ doi: String) -> String { doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? doi }

    /// What the publisher registered with Crossref, DataCite or JaLC.
    func registered(_ doi: String) async throws -> Fetched? {
        guard let url = URL(string: "https://doi.org/" + Self.encoded(doi)) else { return nil }
        let (data, status) = try await get(url)
        if status == 404 { return nil }
        guard status == 200 else { throw TSBibError("doi.org の応答: \(status)") }
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw TSBibError("この DOI の書誌データは、機械で読める形では公開されていません")
        }
        return Self.csl(d, doi: doi)
    }

    static func csl(_ d: [String: Any], doi: String) -> Fetched? {
        func text(_ key: String) -> String? {
            let v = d[key] as? String ?? (d[key] as? [String])?.first ?? (d[key] as? Int).map(String.init)
            return v.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        }
        guard let title = text("title") else { return nil }
        let types = ["journal-article": "journalArticle", "article-journal": "journalArticle", "book": "book", "monograph": "book",
                     "edited-book": "book", "reference-book": "book", "book-chapter": "bookSection", "chapter": "bookSection",
                     "proceedings-article": "conferencePaper", "paper-conference": "conferencePaper", "dissertation": "thesis", "thesis": "thesis",
                     "posted-content": "preprint", "article": "preprint", "report": "report"]
        var f = Fetched(type: types[text("type") ?? ""] ?? "document")
        let container = ["journalArticle": "publicationTitle", "bookSection": "bookTitle", "conferencePaper": "proceedingsTitle", "book": "series"][f.type]
        f.fields = ["title": title, "DOI": text("DOI") ?? doi]
        if let container { f.fields[container] = text("container-title") }
        f.fields["volume"] = text("volume"); f.fields["issue"] = text("issue"); f.fields["pages"] = text("page") ?? text("article-number")
        f.fields["ISBN"] = text("ISBN")
        if f.type != "journalArticle" { f.fields[f.type == "thesis" ? "university" : "publisher"] = text("publisher"); f.fields["place"] = text("publisher-place") }
        f.fields["abstractNote"] = text("abstract")?.replacingOccurrences(of: "</?jats:[^>]*>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        for key in ["issued", "published", "published-online", "published-print"] where f.fields["date"] == nil {
            guard let parts = ((d[key] as? [String: Any])?["date-parts"] as? [[Any]])?.first?.compactMap({ $0 as? Int ?? ($0 as? String).flatMap(Int.init) }), !parts.isEmpty else { continue }
            f.fields["date"] = parts.enumerated().map { String(format: $0.offset == 0 ? "%04d" : "%02d", $0.element) }.joined(separator: "-")
        }
        for role in ["author", "editor", "translator"] {
            for p in d[role] as? [[String: Any]] ?? [] {
                if let last = p["family"] as? String { f.creators.append(Creator(role: role, first: p["given"] as? String, last: last)) }
                else if let name = p["literal"] as? String ?? p["name"] as? String { f.creators.append(Creator(role: role, first: nil, last: name)) }
            }
        }
        return f
    }

    // MARK: PDF

    /// Where the publisher may offer the article, best first.
    func publisherPDFs(_ doi: String) async -> [URL] {
        let d = Self.encoded(doi)
        var out: [String] = []
        if doi.hasPrefix("10.1103/") { out.append("https://link.aps.org/pdf/\(d)") }
        if doi.hasPrefix("10.1007/") || doi.hasPrefix("10.1140/") { out.append("https://link.springer.com/content/pdf/\(d).pdf") }
        if let u = URL(string: "https://api.crossref.org/works/\(d)"), let (data, status) = try? await get(u), status == 200,
           let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? [String: Any] {
            for l in message["link"] as? [[String: Any]] ?? [] {
                guard let u = l["URL"] as? String, !u.contains("api.elsevier.com"),
                      l["content-type"] as? String == "application/pdf" || u.lowercased().contains("pdf") else { continue }
                out.append(u.hasPrefix("http://") ? "https://" + u.dropFirst(7) : u)
            }
        }
        var seen: Set<String> = []
        return out.filter { seen.insert($0.removingPercentEncoding ?? $0).inserted }.compactMap(URL.init(string:)).filter { $0.scheme == "https" }
    }

    /// The file at the address, or nil if the site answers with anything but a PDF.
    func pdf(_ url: URL) async -> Data? {
        guard let (data, status) = try? await transport(url), status == 200, data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil else { return nil }
        return data
    }
}

extension Library {
    public struct AddReport: Sendable {
        public var added: [String] = []
        /// Already in the library, in order of the request.
        public var existing: [String] = []
        public var problems: [String] = []
        /// Records for which no PDF could be had.
        public var withoutPDF: [String] = []
        /// Other records that have the very file just fetched.
        public var identical: [ExistingFile] = []
        public init() {}
    }

    /// Identifier -> record that is shown for it. Merged duplicates count for the one they are part of.
    private func knownPapers() throws -> [String: String] {
        var out: [String: String] = [:], shown: [String: String] = [:]
        func note(_ keys: [String], _ id: String) { for k in keys where out[k] == nil { out[k] = id } }
        for e in try store.loadEntries().entries {
            note(Self.keys(recid: e.remote?.recid, arxiv: e.arxivID, dois: [e.doi, e.item.doi, e.remote?.journal?.doi]), e.item.id)
            for m in e.merged { shown[m] = e.item.id }
        }
        for (m, id) in shown.sorted(by: { $0.key < $1.key }) {
            let e = try store.entry(m, merged: [])
            note(Self.keys(recid: e.remote?.recid, arxiv: e.arxivID, dois: [e.doi, e.item.doi]), id)
        }
        return out
    }

    private static func keys(recid: Int?, arxiv: String?, dois: [String?]) -> [String] {
        [recid.map { "recid \($0)" }, arxiv.map { "arxiv \($0.lowercased())" }].compactMap { $0 } + dois.compactMap { $0.map { "doi \($0.lowercased())" } }
    }

    /// Makes a record for each paper that is not in the library yet, and gets its PDFs if wanted.
    /// One that fails does not stop the others. The caller updates the full-text index.
    public func add(_ references: [Reference], collection: String? = nil, pdf: Bool = true, lookup: Lookup = Lookup(),
                    progress: @Sendable @escaping (Int, Int) -> Void = { _, _ in }) async throws -> AddReport {
        var report = AddReport(), known = try knownPapers()
        for (n, reference) in references.enumerated() {
            progress(n + 1, references.count)
            do {
                let own: String = switch reference {
                case .inspire(let r): "recid \(r)"
                case .arxiv(let a): "arxiv \(a)"
                case .doi(let d): "doi \(d)"
                }
                if let id = known[own] { report.existing.append(id); continue }
                guard let f = try await lookup.fetch(reference) else { report.problems.append("\(reference)：見つかりません"); continue }
                let dois = [f.fields["DOI"]] + (f.record?.dois ?? []).map { Optional($0.value) }
                let keys = Self.keys(recid: f.recid, arxiv: f.fields["arXiv"], dois: dois)
                if let id = keys.lazy.compactMap({ known[$0] }).first { report.existing.append(id); continue }

                let id = UUID().uuidString, now = Self.timestamp()
                let item = Item(id: id, type: f.type, fields: f.fields, sortDate: f.fields["date"].flatMap(Dates.sortable), creators: f.creators,
                                tags: [], collections: collection.map { [$0] } ?? [], attachments: [], notes: [], relations: [:], dateAdded: now, dateModified: now)
                var remote = Remote(id: id, query: LibraryStore.signature(item), doi: item.doi)
                if let r = f.record {
                    remote.take(r, for: item)
                    // Only for BibTeX, which can be written without it; a later lookup is not needed for that.
                    if let key = remote.texkey { remote.bibtex = try? await lookup.bibtex([r.control_number])[key] }
                }
                let new = remote
                try exclusively {
                    try LibraryStore.encode(item).write(to: store.newItemsURL.appending(path: id + ".json"), options: .atomic)
                    try store.save(new)
                }
                for k in keys + [own] { known[k] = id }
                report.added.append(id)
                if pdf {
                    let p = try await fetchPDFs(for: id, lookup: lookup)
                    if p.added.isEmpty { report.withoutPDF.append(id) }
                    report.identical += p.identical
                }
            } catch let e as TSBibError { report.problems.append("\(reference)：\(e)") }
            catch is DecodingError { report.problems.append("\(reference)：応答を読み取れません") }
        }
        if !report.added.isEmpty { _ = try reindex() }
        return report
    }

    public struct PDFReport: Sendable {
        public var added: [Attachment] = []
        /// Versions the record has already.
        public var present: [String] = []
        /// Other records that have a file just added.
        public var identical: [ExistingFile] = []
        /// Versions that exist but were not handed out.
        public var refused: [String] = []
        /// The article's page, for getting the file by hand.
        public var page: URL?
    }

    /// Gets the arXiv and the journal version, as far as the sites give them to anyone.
    public func fetchPDFs(for id: String, lookup: Lookup = Lookup()) async throws -> PDFReport {
        let e = try entry(id)
        var report = PDFReport()
        let labels = Set(e.item.attachments.compactMap(\.label)), journal = "雑誌版", preprint = "arXiv 版", accepted = "受理原稿"
        let name = [e.item.creators.first?.last, e.item.year.map(String.init)].compactMap { $0 }.joined(separator: "_")

        func keep(_ data: Data, _ label: String, _ number: String) throws {
            if try has(data, e) { report.present.append(label); return }
            let folder = FileManager.default.temporaryDirectory.appending(path: "tsbib-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: folder) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: [name, number].filter { !$0.isEmpty }.joined(separator: "_")
                .replacingOccurrences(of: #"[/:\\]"#, with: "_", options: .regularExpression) + ".pdf")
            try data.write(to: file)
            for other in try existingFiles(like: [file])[file] ?? [] where other.recordID != id && !report.identical.contains(other) { report.identical.append(other) }
            report.added.append(try addFile(file, to: id, label: label))
        }

        let arxiv = e.arxivID
        if labels.contains(preprint) { report.present.append(preprint) } else if let arxiv {
            if let data = await lookup.pdf(URL(string: "https://arxiv.org/pdf/\(arxiv)")!) { try keep(data, preprint, arxiv) } else { report.refused.append(preprint) }
        }
        // Publishers' addresses may depend on capital letters, which the normalised DOI has lost.
        let written = e.item.fields["DOI"].flatMap { $0.lowercased() == e.doi ? $0 : nil }
        if let doi = [e.remote?.journal?.doi, written, e.doi].compactMap({ $0 }).first(where: { !$0.lowercased().hasPrefix("10.48550/") && $0.hasPrefix("10.") }) {
            report.page = URL(string: "https://doi.org/" + (doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? doi))
            if labels.contains(journal) { report.present.append(journal) } else {
                var done = false
                for url in await lookup.publisherPDFs(doi) where !done {
                    // The manuscript as accepted is only worth having when arXiv has none.
                    let isManuscript = url.path.contains("/accepted/")
                    if isManuscript, arxiv != nil || labels.contains(accepted) { continue }
                    guard let data = await lookup.pdf(url) else { continue }
                    try keep(data, isManuscript ? accepted : journal, String(doi.split(separator: "/", maxSplits: 1).last ?? ""))
                    done = true
                }
                if !done { report.refused.append(journal) }
            }
        }
        return report
    }

    /// Whether one of the record's files on this Mac has exactly this content.
    private func has(_ data: Data, _ e: Entry) throws -> Bool {
        try e.item.attachments.contains { a in
            guard let url = url(of: a) else { return false }
            var s = stat()
            guard stat(url.path, &s) == 0, Int(s.st_size) == data.count, s.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
            return try Data(contentsOf: url) == data
        }
    }
}
