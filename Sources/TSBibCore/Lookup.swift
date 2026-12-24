import Foundation

/// Queries INSPIRE, arXiv, doi.org and Crossref, and gets PDFs. Only DOIs, arXiv numbers and INSPIRE ids are sent.
public struct Lookup: Sendable {
    public typealias Transport = @Sendable (URL) async throws -> (Data, status: Int)
    let transport: Transport
    /// INSPIRE allows 15 requests in 5 seconds.
    let pause: Duration
    static let batchSize = 40

    public init(transport: @escaping Transport = Lookup.network, pause: Duration = .milliseconds(400)) {
        self.transport = transport
        self.pause = pause
    }

    public static let network: Transport = { url in
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("bibliography-client/1.0", forHTTPHeaderField: "User-Agent")
        if url.host() == "doi.org", !url.path.hasPrefix("/api/") {
            request.setValue("application/vnd.citationstyles.csl+json", forHTTPHeaderField: "Accept")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func get(_ url: URL) async throws -> (Data, status: Int) {
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: pause * 12 * attempt) }
            guard let r = try? await transport(url) else { continue }
            if r.status != 429, r.status < 500 { return r }
        }
        throw TSBibError("応答がありません: \(url.host() ?? "")。ネットワークを確かめて、やり直してください。")
    }

    /// Full DOI for a short one; nil if it does not exist.
    func resolve(shortDOI: String) async throws -> String? {
        struct Reply: Decodable {
            struct Value: Decodable { struct Body: Decodable { var value: String? }; var type: String; var data: Body }
            var values: [Value]?
        }
        guard let path = shortDOI.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://doi.org/api/handles/\(path)?type=HS_ALIAS") else { return nil }
        let (data, status) = try await get(url)
        if status == 404 { return nil }
        guard status == 200 else { throw TSBibError("doi.org の応答: \(status)") }
        return try JSONDecoder().decode(Reply.self, from: data).values?.first { $0.type == "HS_ALIAS" }?.data.value?.lowercased()
    }

    // MARK: INSPIRE

    struct Record: Decodable, Sendable {
        struct Value: Decodable, Sendable { var value: String }
        struct Publication: Decodable, Sendable {
            var journal_title, journal_volume, journal_issue, artid, page_start, page_end, material: String?
            var year: Int?
        }
        var control_number: Int
        var texkeys: [String]?
        var dois, arxiv_eprints: [Value]?
        var publication_info: [Publication]?

        // Only asked for when a new record is made.
        struct Text: Decodable, Sendable {
            var title, value, source: String?
            var text: String? { title ?? value }
        }
        struct Author: Decodable, Sendable { var full_name: String; var inspire_roles: [String]? }
        struct Imprint: Decodable, Sendable { var publisher, place, date: String? }
        struct Thesis: Decodable, Sendable {
            struct Institution: Decodable, Sendable { var name: String? }
            var institutions: [Institution]?
            var date: String?
        }
        var titles, abstracts: [Text]?
        var authors: [Author]?
        var corporate_author, document_type: [String]?
        var collaborations, isbns: [Value]?
        var imprints: [Imprint]?
        var thesis_info: Thesis?
        var preprint_date, earliest_date: String?

        var journal: Remote.Journal? {
            guard let p = publication_info?.first(where: { $0.journal_title != nil && $0.journal_volume != nil && ($0.material ?? "publication") == "publication" })
            else { return nil }
            let pages = p.page_start.map { s in p.page_end.map { "\(s)-\($0)" } ?? s } ?? p.artid
            return .init(title: p.journal_title!, volume: p.journal_volume, issue: p.journal_issue, pages: pages, year: p.year,
                         doi: dois?.first { !$0.value.lowercased().hasPrefix("10.48550/") }?.value)
        }
    }

    private static func literature(_ query: String, _ extra: [URLQueryItem]) -> URL {
        var c = URLComponents(string: "https://inspirehep.net/api/literature")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "size", value: "250")] + extra
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    /// Records for the given terms (`doi:"…"`, `arxiv:"…"`). If INSPIRE rejects a batch, it is split
    /// until the offending term stands alone; that one counts as not found.
    func records(_ terms: [String], complete: Bool = false) async throws -> [Record] {
        struct Reply: Decodable { struct Hits: Decodable { struct Hit: Decodable { var metadata: Record }; var hits: [Hit] }; var hits: Hits }
        guard !terms.isEmpty else { return [] }
        let fields = "control_number,texkeys,dois.value,arxiv_eprints.value,publication_info"
            + (complete ? ",titles,abstracts,authors.full_name,authors.inspire_roles,corporate_author,document_type,collaborations,isbns,imprints,thesis_info,preprint_date,earliest_date" : "")
        let (data, status) = try await get(Self.literature(terms.joined(separator: " or "), [URLQueryItem(name: "fields", value: fields)]))
        try await Task.sleep(for: pause)
        if status == 200 { return try JSONDecoder().decode(Reply.self, from: data).hits.hits.map(\.metadata) }
        guard status == 400 || status == 414 else { throw TSBibError("INSPIRE の応答: \(status)") }
        guard terms.count > 1 else { return [] }
        let half = terms.count / 2
        return try await records(Array(terms[..<half]), complete: complete) + records(Array(terms[half...]), complete: complete)
    }

    /// BibTeX entries by citation key.
    func bibtex(_ recids: [Int]) async throws -> [String: String] {
        guard !recids.isEmpty else { return [:] }
        let query = recids.map { "recid:\($0)" }.joined(separator: " or ")
        let (data, status) = try await get(Self.literature(query, [URLQueryItem(name: "format", value: "bibtex")]))
        try await Task.sleep(for: pause)
        guard status == 200 else { throw TSBibError("INSPIRE の応答: \(status)") }
        return BibTeX.split(String(decoding: data, as: UTF8.self))
    }
}

extension Remote {
    mutating func take(_ r: Lookup.Record, for item: Item, asPaper: Bool = false) {
        record = r.described(for: item, asPaper: asPaper)
        recid = r.control_number
        texkey = r.texkeys?.first
        arxiv = r.arxiv_eprints?.first?.value
        journal = r.journal
    }
}

extension Library {
    public struct LookupReport: Sendable {
        public var asked = 0, found = 0, resolved = 0
        /// Papers whose journal reference was not known before.
        public var published = 0
        public var unresolved: [String] = []
    }

    /// Looks up records that have an identifier and have not been looked up with it yet. Saved batch
    /// by batch, so it can be interrupted. `refresh` asks again about papers without a journal reference,
    /// `only` about the given records, whatever is known.
    public func lookUp(_ lookup: Lookup = Lookup(), refresh: Bool = false, only: Set<String>? = nil,
                       progress: @Sendable @escaping (Int, Int) -> Void) async throws -> LookupReport {
        let fd = try lockForWriting()
        defer { Self.unlock(fd) }
        var report = LookupReport()
        let papers = Set(try store.loadOverlays().records.filter { $0.describesPaper == true }.map(\.id))
        let known = Dictionary(uniqueKeysWithValues: try store.loadRemotes().records.map { ($0.id, $0) })
        let overlays = Dictionary(uniqueKeysWithValues: try store.loadOverlays().records.map { ($0.id, $0) })
        var chosen: [(item: Item, recid: Int)] = []
        let todo = try store.loadAllItems().records.compactMap { raw -> Item? in
            if let n = overlays[raw.id]?.inspire {
                let k = LibraryStore.applicable(known[raw.id], raw, overlays[raw.id])
                if only?.contains(raw.id) ?? (k == nil || refresh && k!.journal == nil && k!.arxiv != nil) { chosen.append((raw, n)) }
                return nil
            }
            let i = LibraryStore.edited(raw, overlays[raw.id])
            guard i.doi != nil || i.arxivID != nil else { return nil }
            if let only { return only.contains(raw.id) ? i : nil }
            guard let k = LibraryStore.applicable(known[raw.id], raw, overlays[raw.id]) else { return i }
            return refresh && k.journal == nil && k.arxiv != nil ? i : nil
        }
        report.asked = todo.count + chosen.count
        for start in stride(from: 0, to: chosen.count, by: Lookup.batchSize) {
            let batch = chosen[start..<min(start + Lookup.batchSize, chosen.count)], ids = Set(batch.map(\.recid)).sorted()
            let records = try await lookup.records(ids.map { "recid:\($0)" }, complete: true), entries = try await lookup.bibtex(ids)
            for (item, n) in batch {
                let old = LibraryStore.applicable(known[item.id], item, overlays[item.id])
                guard let r = records.first(where: { $0.control_number == n }) else { if old != nil { report.found += 1 }; continue }
                let new = Remote(id: item.id, chosen: r, for: item, bibtex: r.texkeys?.first.flatMap { entries[$0] })
                if old != nil, old?.journal == nil, new.journal != nil { report.published += 1 }
                try store.save(new)
                report.found += 1
            }
        }
        // Records that share an identifier are asked about together and only once.
        var done = 0
        for start in stride(from: 0, to: todo.count, by: Lookup.batchSize) {
            let batch = Array(todo[start..<min(start + Lookup.batchSize, todo.count)])
            var remotes = batch.map { Remote(id: $0.id, query: LibraryStore.signature($0), doi: $0.doi) }

            let short = Set(batch.compactMap(\.doi).filter { $0.hasPrefix("10/") })
            let full = try await withThrowingTaskGroup(of: (String, String?).self) { group in
                var out: [String: String] = [:], waiting = Array(short)[...]
                for d in waiting.prefix(6) { group.addTask { (d, try await lookup.resolve(shortDOI: d)) } }
                waiting = waiting.dropFirst(6)
                while let (d, f) = try await group.next() {
                    out[d] = f
                    if let d = waiting.popFirst() { group.addTask { (d, try await lookup.resolve(shortDOI: d)) } }
                }
                return out
            }
            for n in remotes.indices {
                guard let d = remotes[n].doi, d.hasPrefix("10/") else { continue }
                if let f = full[d] { remotes[n].doi = f; report.resolved += 1 } else { report.unresolved.append(d) }
            }

            func assign(_ records: [Lookup.Record]) {
                var byDOI: [String: Lookup.Record] = [:], byArxiv: [String: Lookup.Record] = [:]
                for r in records {
                    for d in r.dois ?? [] { byDOI[d.value.lowercased()] = r }
                    for a in r.arxiv_eprints ?? [] { byArxiv[a.value.lowercased()] = r }
                }
                for n in remotes.indices where remotes[n].recid == nil {
                    guard let r = batch[n].arxivID.flatMap({ byArxiv[$0] }) ?? remotes[n].doi.flatMap({ byDOI[$0] }) else { continue }
                    remotes[n].take(r, for: batch[n], asPaper: papers.contains(remotes[n].id))
                }
            }
            func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "") + "\"" }
            // The arXiv number is asked first: it identifies the paper, whereas a DOI may be an erratum's.
            assign(try await lookup.records(Set(batch.compactMap(\.arxivID)).sorted().map { "arxiv:" + quoted($0) }, complete: true))
            let dois = Set(remotes.filter { $0.recid == nil }.compactMap(\.doi)).filter { $0.hasPrefix("10.") }
            assign(try await lookup.records(dois.sorted().map { "doi:" + quoted($0) }, complete: true))

            let entries = try await lookup.bibtex(Set(remotes.compactMap(\.recid)).sorted())
            for n in remotes.indices {
                let id = remotes[n].id, old = LibraryStore.applicable(known[id], batch[n], nil)
                // Not finding a paper again is no reason to forget what was known about it.
                if remotes[n].recid == nil, old?.recid != nil { report.found += 1; continue }
                remotes[n].bibtex = remotes[n].texkey.flatMap { entries[$0] }
                if old != nil, old?.journal == nil, remotes[n].journal != nil { report.published += 1 }
                try store.save(remotes[n])
                if remotes[n].recid != nil { report.found += 1 }
            }
            done += batch.count
            progress(done, todo.count)
        }
        _ = try rebuildIndex()
        return report
    }
}
