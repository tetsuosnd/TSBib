import AppKit
import Observation
import TSBibCore

@MainActor @Observable
final class AppModel {
    enum Pane: String, CaseIterable { case info = "書誌", pdf = "ファイル" }

    private(set) var service: Service?
    private(set) var library: Library?
    private(set) var rows: [ItemRow] = []
    private(set) var tree: [CollectionNode] = []
    private var members: [String: Set<String>] = [:]
    private(set) var updates: Set<String> = []
    private(set) var collectionNames: [String: String] = [:]
    private(set) var conflicts: [Conflict] = []
    private(set) var deleted: [DeletedRecord] = []
    var namePrompt: NamePrompt? { didSet { if namePrompt == nil { takeIncoming() } } }
    var noteDraft: NoteDraft? { didSet { if noteDraft == nil { takeIncoming() } } }
    /// Papers sent by the browser that wait until nothing else is going on.
    private var incoming: [Reference] = []
    /// Files the user wants to take in, some of which the library has already; waits for a decision.
    var identical: IdenticalFiles? { didSet { if identical == nil { takeIncoming() } } }
    /// Files to go to the Trash with what is deleted; waits for a decision.
    var purging: PurgePlan? { didSet { if purging == nil { takeIncoming() } } }
    var trashing: TrashQuestion? { didSet { if trashing == nil { takeIncoming() } } }
    /// Files no record has; read only when they are shown.
    private(set) var unlinked: [UnlinkedFile]?
    var unlinkedID: String?
    private var syncing = false { didSet { if !syncing { takeIncoming() } } }
    private(set) var ownIDs: Set<String> = []
    private(set) var groups: [DuplicateGroup] = []
    var groupID: String? { didSet { if groupID != oldValue { loadGroup() } } }
    private(set) var groupEntries: [Entry] = []
    /// The record of the selected group that stays.
    var keep: String?
    private(set) var undo: (label: String, action: @Sendable (Library) throws -> Void)?
    private var rowByID: [String: ItemRow] = [:]

    var collection: String? = AppModel.all { didSet { if collection != oldValue { refilter(); if showsUnlinked { loadUnlinked() } } } }
    var sortOrder: [KeyPathComparator<ItemRow>] = AppModel.newestFirst { didSet { refilter() } }
    var searchText = "" { didSet { if searchText != oldValue { scheduleSearch() } } }
    /// Rows marked in the list; details are shown for a single one.
    var selected: Set<String> = [] { didSet { if selected != oldValue { loadSelection() } } }
    var selection: String? {
        get { selected.count == 1 ? selected.first : nil }
        set { selected = newValue.map { [$0] } ?? [] }
    }
    var pane = Pane.info

    /// What the list shows.
    private(set) var visible: [ItemRow] = []
    private(set) var searchMessage: String?
    /// nil when not searching; otherwise records in order of relevance.
    private var hits: [SearchHit]?
    private var hitByID: [String: SearchHit] = [:]
    private var activeQuery = ""
    private var searchTask: Task<Void, Never>?

    private(set) var entry: Entry?
    var item: Item? { entry?.item }
    private(set) var matches: [PageMatch] = []
    private var bestSnippet: String?
    private var bestIndex = 0
    /// Excerpt of the best page; hidden once the user has moved to another one.
    var snippet: String? { matchIndex == bestIndex ? bestSnippet : nil }
    var matchIndex = 0
    var attachmentID: String?
    private var selectionTask: Task<Void, Never>?

    var editing = false { didSet { if !editing { takeIncoming() } } }
    var choosingInspire = false
    var canEdit: Bool { entry != nil && !showsDuplicates && !showsConflicts && !showsDeleted && !showsUnlinked && activity == nil }
    private(set) var activity: String? { didSet { if activity == nil { takeIncoming() } } }
    var alert: String? { didSet { if alert == nil { articlePage = nil } } }
    /// Offered together with the alert, for getting a PDF by hand.
    private(set) var articlePage: URL?
    var addingReferences = false

    static let all = "*", duplicates = "*duplicates", publications = "*publications", own = "*own", conflicting = "*conflicts", removed = "*deleted", loose = "*unlinked"
    var showsUnlinked: Bool { collection == Self.loose }
    var showsConflicts: Bool { collection == Self.conflicting }
    var showsDeleted: Bool { collection == Self.removed }
    var showsDuplicates: Bool { collection == Self.duplicates }
    static let newestFirst = [KeyPathComparator(\ItemRow.dateAdded, order: .reverse)]

    // MARK: Library

    /// Why no library is open; the settings offer to choose one.
    private(set) var openProblem: String?
    private(set) var config: Config?
    /// About the folders; shown in the settings, unlike `alert`.
    var folderMessage: String?
    var folderQuestion: FolderQuestion?
    /// Missing and online-only files, counted when the settings are shown.
    private(set) var absent: (missing: Int, onlineOnly: Int)?

    func open() async {
        config = try? Config.load(from: Config.supportDirectory)
        do {
            openProblem = nil
            let library = try Library()
            self.library = library
            do { try library.refreshIndexIfNeeded() } catch { alert = "\(error)" }
            service = try Service(library)
            try await reload()
            takeIncoming()
        } catch {
            if service == nil { library = nil; openProblem = config == nil ? "" : "\(error)" } else { alert = "\(error)" }
        }
    }

    // MARK: Folders

    var canChangeFolders: Bool {
        activity == nil && !syncing && !editing && noteDraft == nil && namePrompt == nil && identical == nil && trashing == nil && purging == nil && !choosingInspire && !addingReferences
    }

    private func chooseFolder(_ message: String, _ prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.message = message; panel.prompt = prompt
        panel.directoryURL = config.flatMap { Folder.library.url(in: $0) }?.deletingLastPathComponent()
            ?? URL.homeDirectory.appending(path: "Library/CloudStorage")
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Asks for the folder that contains `library` and `papers`.
    func chooseParent() {
        guard canChangeFolders, let u = chooseFolder("「library」と「papers」の入っているフォルダを選んでください（例: Dropbox の TSBib）", "使う") else { return }
        use(parent: u)
    }
    func use(parent u: URL) {
        switchFolders("フォルダを切り替え中…", fillIndex: true) { _ in try Library.use(parent: u); return nil }
    }

    func chooseExisting(_ f: Folder) {
        guard canChangeFolders, let u = chooseFolder("「\(f.label)」として使うフォルダを選んでください", "使う") else { return }
        use(f, at: u)
    }
    func use(_ f: Folder, at u: URL) {
        switchFolders("フォルダを切り替え中…") { _ in
            let lost = try Library.use(f, at: u)
            return lost == 0 ? nil : "切り替えました。記録にあるファイルのうち \(lost) 個が、このフォルダにありません。"
        }
    }

    func chooseTarget(_ some: [Folder]) {
        let names = some.map { "「\($0.rawValue)」" }.joined(separator: "と")
        guard canChangeFolders, let u = chooseFolder("移す先を選んでください。その中に\(names)フォルダを作ります。", "選ぶ") else { return }
        askToMove(some, into: u)
    }
    func askToMove(_ some: [Folder], into u: URL) {
        activity = "確認中…"
        Task {
            do {
                let plans = try await Task.detached { try Library.planMoves(some, into: u) }.value
                folderQuestion = FolderQuestion(plans: plans, leavesDropbox: plans.contains { FolderQuestion.isShared($0.from) && !FolderQuestion.isShared($0.to) })
            } catch { folderMessage = "\(error)" }
            activity = nil
        }
    }
    func move(_ q: FolderQuestion) {
        switchFolders("移動中…") { report in
            let r = try Library.move(q.plans) { done, total in report("移動中… \(done)/\(total)") }
            return "\(r.map(\.files).reduce(0, +)) 個のファイルを移し、すべて元と同じことを確かめました。\n\n元のデータの場所（確認できたら消してかまいません）:\n" + r.map(\.old.path).joined(separator: "\n")
                + "\n\nもう1台の Mac でも、同期が終わってから設定で新しい場所を選んでください。"
        }
    }

    /// Runs a change of the settings and opens the library anew.
    private func switchFolders(_ text: String, fillIndex: Bool = false, _ work: @escaping @Sendable (@escaping @Sendable (String) -> Void) throws -> String?) {
        guard canChangeFolders else { return }
        activity = text
        Task {
            var changed = false
            do {
                folderMessage = try await Task.detached {
                    try work { t in Task { @MainActor in if self.activity != nil { self.activity = t } } }
                }.value
                changed = true
            } catch { folderMessage = "\(error)" }
            // Also after a failure: of two folders, one may have been moved.
            if (try? Config.load(from: Config.supportDirectory)) != config || service == nil {
                service = nil; undo = nil; unlinked = nil; absent = nil
                await open()
                countAbsent()
            }
            activity = nil
            if changed, fillIndex, service != nil { update() }
        }
    }

    func shareText() {
        guard canChangeFolders, let library else { return }
        activity = "全文索引の写しを作成中…"
        Task {
            do {
                try await Task.detached { try library.shareFullText() }.value
                folderMessage = "写しを置きました。Dropbox の同期が終わったら、新しい Mac で親フォルダを選んでください。\n\(SettingsView.short(library.sharedTextURL))"
            } catch { folderMessage = "\(error)" }
            activity = nil
        }
    }
    var sharedTextDate: Date? { library.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.sharedTextURL.path)[.modificationDate] as? Date } }

    func countAbsent() {
        guard let library else { return }
        Task { absent = try? await Task.detached { try library.absentFiles() }.value }
    }

    private func reload() async throws {
        guard let service else { return }
        let c = try await service.contents()
        rows = c.rows; tree = c.tree; members = c.members; updates = c.updates; conflicts = c.conflicts; deleted = c.deleted
        if showsUnlinked { loadUnlinked() }
        ownIDs = Set(rows.map(\.id).filter(Item.isOwn))
        if conflicts.isEmpty, showsConflicts { collection = Self.all }
        func names(_ nodes: [CollectionNode]) { for n in nodes { collectionNames[n.id] = n.name; names(n.children ?? []) } }
        collectionNames = [:]
        names(tree)
        if let c = collection, !c.hasPrefix("*"), collectionNames[c] == nil { collection = Self.all }
        if deleted.isEmpty, showsDeleted { collection = Self.all }
        setGroups(c.groups)
        rowByID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        if searchText.isEmpty { refilter() } else { await runSearch(searchText, jump: false) }
        let present = selected.filter { rowByID[$0] != nil }
        if present != selected { selected = present } else { loadSelection(jump: false) }
    }

    // MARK: List

    private func scheduleSearch() {
        searchTask?.cancel()
        let text = searchText
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(text.isEmpty ? 0 : 250))
            guard !Task.isCancelled else { return }
            await runSearch(text)
        }
    }

    private func runSearch(_ text: String, jump: Bool = true) async {
        guard let service, !text.trimmingCharacters(in: .whitespaces).isEmpty else {
            let wasSearching = hits != nil
            hits = nil; hitByID = [:]; activeQuery = ""; searchMessage = nil
            if wasSearching { sortOrder = Self.newestFirst } else { refilter() }
            loadMatches()
            return
        }
        do {
            let found = try await service.search(text)
            guard text == searchText else { return }
            let startsSearch = hits == nil
            hits = found
            activeQuery = text
            searchMessage = nil
            // An empty sort order means "by relevance".
            if startsSearch { sortOrder = [] } else { refilter() }
            loadMatches(jump: jump)
        } catch {
            guard text == searchText else { return }
            // Typically a query that is still being typed; keep the current list.
            searchMessage = "\(error)"
        }
    }

    private func refilter() {
        let allowed = collection.flatMap { $0 == Self.all || $0 == Self.duplicates || $0 == Self.conflicting || $0 == Self.removed ? nil : $0 == Self.own ? ownIDs : $0 == Self.publications ? updates : members[$0] ?? [] }
        if let hits {
            hitByID = [:]
            visible = hits.compactMap { hit in
                // Duplicates are folded into one hit; show the copy that is in this collection.
                guard let id = ([hit.itemID] + hit.duplicates).first(where: { allowed?.contains($0) ?? true }),
                      let row = rowByID[id] else { return nil }
                var h = hit
                h.itemID = id
                hitByID[id] = h
                return row
            }
        } else {
            visible = allowed.map { a in rows.filter { a.contains($0.id) } } ?? rows
        }
        if !sortOrder.isEmpty { visible.sort(using: sortOrder) }
    }

    var isSearching: Bool { hits != nil }
    func sortByRelevance() { sortOrder = [] }
    func duplicates(of id: String) -> Int { hitByID[id]?.duplicates.count ?? 0 }

    // MARK: Selection

    /// `jump`: bring up the page that matches the search.
    private func loadSelection(jump: Bool = true) {
        selectionTask?.cancel()
        guard let id = selection, let service else { entry = nil; matches = []; bestSnippet = nil; attachmentID = nil; return }
        selectionTask = Task {
            do {
                let loaded = try await service.entry(id)
                guard !Task.isCancelled else { return }
                if item?.id != id { attachmentID = pdfs(of: loaded.item).first?.id }
                entry = loaded
                loadMatches(jump: jump)
            } catch { if !Task.isCancelled { alert = "\(error)" } }
        }
    }

    private func loadMatches(jump: Bool = true) {
        guard let item, let service else { return }
        let query = activeQuery, hit = hitByID[item.id]
        Task {
            guard let r = try? await service.matches(in: item, hit: hit, query: query),
                  self.item?.id == item.id, query == activeQuery else { return }
            matches = r.pages
            bestSnippet = r.best?.snippet
            // Identical copies of a PDF are listed once, possibly under the other copy's name.
            bestIndex = r.pages.firstIndex { $0.page == r.best?.page && $0.path == r.best?.path }
                ?? r.pages.firstIndex { $0.page == r.best?.page } ?? 0
            matchIndex = bestIndex
            if let m = currentMatch {
                attachmentID = pdfs(of: item).first { $0.textKey == m.path }?.id
                if jump { pane = .pdf }
            }
        }
    }

    func pdfs(of item: Item) -> [Attachment] {
        item.attachments.filter { $0.kind == .file && $0.path != nil }
    }

    var currentMatch: PageMatch? { matches.indices.contains(matchIndex) ? matches[matchIndex] : nil }

    func step(_ by: Int) {
        guard !matches.isEmpty, let item else { return }
        matchIndex = (matchIndex + by + matches.count) % matches.count
        attachmentID = pdfs(of: item).first { $0.textKey == currentMatch?.path }?.id
        pane = .pdf
    }

    var highlightPatterns: [NSRegularExpression] {
        guard let q = try? Query(activeQuery) else { return [] }
        return q.terms.filter { !$0.excluded && $0.scope == .anywhere }.compactMap(SearchText.highlightPattern)
    }

    // MARK: Curation

    var group: DuplicateGroup? { groups.first { $0.id == groupID } }

    /// Moves on to the next group when the selected one is gone.
    private func setGroups(_ new: [DuplicateGroup]) {
        let position = groups.firstIndex { $0.id == groupID }
        groups = new
        if let position, !new.contains(where: { $0.id == groupID }) {
            groupID = new.isEmpty ? nil : new[min(position, new.count - 1)].id
        } else { loadGroup() }
    }

    private func loadGroup() {
        guard let group, let service else { groupEntries = []; keep = nil; return }
        Task {
            do {
                let e = try await service.entries(group.ids)
                guard groupID == group.id else { return }
                groupEntries = e
                if !group.ids.contains(keep ?? "") { keep = group.ids[0] }
            } catch { alert = "\(error)" }
        }
    }

    func mergeGroup(_ g: DuplicateGroup) {
        guard let keep, g.ids.contains(keep) else { return }
        let others = g.ids.filter { $0 != keep }
        change("統合", undo: { try $0.unmerge(others) }) { try $0.merge(others, into: keep); try $0.labelErrata(g.ids) }
    }

    /// Merges the marked rows; which one is kept follows from their data.
    func mergeRecords(_ some: Set<String>) {
        guard some.count > 1, let library else { return }
        do {
            let ids = try library.mergeOrder(some.sorted()), others = Array(ids.dropFirst())
            change("統合", undo: { try $0.unmerge(others) }) { try $0.merge(others, into: ids[0]); try $0.labelErrata(ids) }
            selected = [ids[0]]
        } catch { alert = "\(error)" }
    }

    func mergeAll(_ some: [DuplicateGroup]) {
        let others = some.flatMap { $0.ids.dropFirst() }
        change("\(some.count) 組の統合", undo: { try $0.unmerge(others) }) { l in
            for g in some { try l.merge(Array(g.ids.dropFirst()), into: g.ids[0]) }
        }
    }

    func markDistinct(_ g: DuplicateGroup) {
        change("別の文献", undo: { try $0.markDistinct(g.ids, false) }) { try $0.markDistinct(g.ids) }
    }

    func unmerge(_ id: String) { change("分離") { try $0.unmerge([id]) } }

    func applyPublication() {
        guard let entry, let j = entry.publicationUpdate, let before = overlay(entry.item.id) else { return }
        let id = entry.item.id
        change("出版情報", undo: { try $0.restoreEdits(before) }) { try $0.applyPublication([(id: id, journal: j)]) }
    }

    func saveEdits(_ id: String, from initial: Draft, to draft: Draft) {
        guard let before = overlay(id) else { return }
        change("書誌の編集", undo: { try $0.restoreEdits(before) }) { try $0.saveEdits(id, from: initial, to: draft) }
    }

    /// Asks INSPIRE; nothing is stored yet.
    func inspireFinder(_ id: String) -> @Sendable (Reference) async throws -> InspireChoice {
        let library = library
        return { r in
            guard let library else { throw TSBibError("ライブラリが開いていません") }
            return try await Task.detached { try await library.inspireChoice(r, for: id) }.value
        }
    }

    func apply(_ choice: InspireChoice, keepingEdits: Bool) {
        // Written by the change before anything can be undone.
        final class Before: @unchecked Sendable { var state: BeforeChoice? }
        let before = Before()
        change("INSPIRE の論文の指定", undo: { l in if let b = before.state { try l.undo(b) } }) { before.state = try $0.apply(choice, keepingEdits: keepingEdits) }
    }

    func releaseInspire() {
        guard let id = entry?.item.id, let n = entry?.chosen else { return }
        change("INSPIRE の指定の解除", undo: { try $0.restoreInspire(n, of: id) }) { try $0.releaseInspire(id) }
    }

    func discardEdits() {
        guard let id = entry?.item.id, let before = overlay(id) else { return }
        change("編集の取り消し", undo: { try $0.restoreEdits(before) }) { try $0.discardEdits(id) }
    }

    func useOwnData(_ own: Bool) {
        guard let id = entry?.item.id else { return }
        change("書誌の切り替え", undo: { try $0.useOwnData(!own, for: id) }) { try $0.useOwnData(own, for: id) }
    }

    func organize() {
        run("ファイルを整理しています…") { library, exe, show in
            let r = try library.organizeFiles { done, total in show("ファイルを整理しています… \(done)/\(total)") }
            _ = try library.updateFullText(executable: exe) { _, _ in }
            return (r.done == 0 ? "すべて整理されています" : "\(r.copied) 個を新しく整理し、\(r.renamed) 個の名前を変えました") + (r.missing > 0 ? "（手元に無い \(r.missing) 個を除く）" : "")
        }
    }

    func hideIdentical() {
        run("同一のファイルを調べています…") { library, exe, _ in
            let r = try library.hideIdenticalFiles()
            _ = try library.updateFullText(executable: exe) { _, _ in }
            return r.hidden == 0 ? "新しく見つかった同一のファイルはありません" : "\(r.records) 件の文献で、同一のファイル \(r.hidden) 個を隠しました（ファイルは残っています）"
        }
    }

    private func overlay(_ id: String) -> Overlay? {
        do { return try library?.store.overlay(id) } catch { alert = "\(error)"; return nil }
    }

    // MARK: New records

    func chooseNew() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "新しい文献として登録するファイルを選んでください。1ファイルが1件になり、ライブラリに複製されます。"
        if panel.runModal() == .OK { register(panel.urls) }
    }

    func register(_ urls: [URL]) { checkIdentical(urls, for: nil) }

    /// Goes on at once unless the library has one of the files already. `record` is the one they are
    /// to be attached to, nil for new records.
    private func checkIdentical(_ urls: [URL], for record: String?) {
        guard !urls.isEmpty, activity == nil, let library else { return }
        activity = "同じファイルがないか調べています…"
        Task {
            let found: [URL: [ExistingFile]]
            do { found = try await Task.detached { try library.existingFiles(like: urls) }.value } catch {
                alert = "\(error)"
                activity = nil
                return
            }
            let some = IdenticalFiles(urls: urls, existing: found, record: record)
            if some.known.isEmpty { activity = nil; takeIn(some.others, for: record); return }
            // Nothing to decide when all that is known is in this very record.
            if some.elsewhere.isEmpty { alert = some.message } else { identical = some }
            activity = nil
            if some.elsewhere.isEmpty { takeIn(some.others, for: record) }
        }
    }

    func takeIn(_ urls: [URL], for record: String?) {
        if let record { attach(urls, to: record) } else { registerNow(urls) }
    }

    func showRecord(_ id: String) {
        searchText = ""
        collection = Self.all
        selection = id
        pane = .info
    }

    /// One record per file; a single one is opened for entering its data.
    private func registerNow(_ urls: [URL]) {
        guard !urls.isEmpty, activity == nil, let library, let exe = Bundle.main.executableURL else { return }
        let target = collection.flatMap { $0.hasPrefix("*") ? nil : $0 }
        activity = "登録中…"
        Task {
            var ids: [String] = []
            do {
                let (made, problem) = try await Task.detached { () -> ([String], String?) in
                    var made: [String] = [], problem: String?
                    for u in urls { do { made.append(try library.register(u, collection: target)) } catch { problem = "\(u.lastPathComponent): \(error)" } }
                    _ = try library.reindex()
                    _ = try library.updateFullText(executable: exe) { _, _ in }
                    return (made, problem)
                }.value
                ids = made
                if let problem { alert = problem }
            } catch { alert = "\(error)" }
            activity = nil
            do { try await reload() } catch { alert = "\(error)" }
            guard let first = ids.first else { return }
            searchText = ""
            if target == nil { collection = Self.own }
            selection = first
            pane = .info
            if ids.count == 1, alert == nil { await selectionTask?.value; editing = entry?.item.id == first }
        }
    }

    /// Papers named by address or number; those already in the library are only brought up.
    func add(_ references: [Reference], pdf: Bool) {
        guard !references.isEmpty, activity == nil, let library, let exe = Bundle.main.executableURL else { return }
        let target = collection.flatMap { $0.hasPrefix("*") ? nil : $0 }
        activity = "書誌を取得中…"
        Task {
            var report = Library.AddReport(), page: URL?
            do {
                (report, page) = try await Task.detached {
                    let r = try await library.add(references, collection: target, pdf: pdf) { n, total in
                        Task { @MainActor in if self.activity != nil { self.activity = "書誌\(pdf ? "と PDF " : "")を取得中… \(n)/\(total)" } }
                    }
                    if !r.added.isEmpty, pdf { _ = try library.updateFullText(executable: exe) { _, _ in } }
                    let doi = r.withoutPDF.count == 1 ? try library.entry(r.withoutPDF[0]).doi : nil
                    return (r, doi.flatMap(Self.page))
                }.value
            } catch { alert = "\(error)" }
            activity = nil
            do { try await reload() } catch { alert = "\(error)" }
            var lines = report.problems
            if !report.existing.isEmpty { lines.append(references.count == 1 ? "この文献は、すでに登録されています" : "登録済み：\(report.existing.count) 件") }
            if !report.withoutPDF.isEmpty {
                lines.append((references.count == 1 ? "書誌を登録しました。" : "PDF なしで登録：\(report.withoutPDF.count) 件。") + "PDF は自動では取得できませんでした。論文のページで保存した PDF を「ファイル」の欄にドロップすると追加できます。")
            }
            lines += report.identical.map { "同じ PDF が\($0.description)にも付いています" }
            if references.count > 1, !report.added.isEmpty { lines.insert("登録：\(report.added.count) 件", at: 0) }
            if alert == nil, !lines.isEmpty { alert = lines.joined(separator: "\n"); articlePage = page }
            guard let id = report.added.first ?? report.existing.first else { return }
            searchText = ""
            if report.added.isEmpty { collection = Self.all } else if target == nil { collection = Self.own }
            selection = id
            pane = .info
        }
    }

    /// Called with the address the browser's bookmark opens.
    func receive(_ url: URL) {
        guard let r = BrowserButton.reference(from: url) else {
            alert = "このページからは論文を特定できませんでした。論文のページ（INSPIRE・arXiv・出版社）で押すか、DOI を「URL・DOI から登録」に貼り付けてください。"
            return
        }
        if !incoming.contains(r) { incoming.append(r) }
        takeIncoming()
    }

    private func takeIncoming() {
        guard !incoming.isEmpty else { return }
        Task {
            // A sheet that closes may still be about to store something.
            try? await Task.sleep(for: .milliseconds(300))
            guard !incoming.isEmpty, service != nil, activity == nil, !syncing, !editing, noteDraft == nil, namePrompt == nil, identical == nil, trashing == nil, purging == nil, !choosingInspire else { return }
            let some = incoming
            incoming = []
            add(some, pdf: UserDefaults.standard.object(forKey: "fetchPDF") as? Bool ?? true)
        }
    }

    /// Opens the page with the bookmark in the default browser.
    func showBrowserSetup() {
        let file = FileManager.default.temporaryDirectory.appending(path: "TSBib-browser.html")
        do {
            try BrowserButton.setupPage.write(to: file, atomically: true, encoding: .utf8)
            NSWorkspace.shared.open(file)
        } catch { alert = "\(error)" }
    }

    nonisolated static func page(_ doi: String) -> URL? {
        doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed).flatMap { URL(string: "https://doi.org/" + $0) }
    }

    /// Gets the PDFs of the selected record from arXiv and the publisher.
    func fetchPDF() {
        guard let id = entry?.item.id, activity == nil, let library, let exe = Bundle.main.executableURL else { return }
        activity = "PDF を取得中…"
        Task {
            do {
                let r = try await Task.detached {
                    let r = try await library.fetchPDFs(for: id)
                    if !r.added.isEmpty {
                        _ = try library.reindex()
                        _ = try library.updateFullText(executable: exe) { _, _ in }
                    }
                    return r
                }.value
                var lines: [String] = []
                if !r.added.isEmpty { lines.append("追加しました：" + r.added.compactMap(\.label).joined(separator: "、")) }
                lines += r.identical.map { "同じ PDF が\($0.description)にも付いています" }
                if !r.present.isEmpty { lines.append("すでにあります：" + r.present.joined(separator: "、")) }
                if !r.refused.isEmpty { lines.append("自動では取得できません：" + r.refused.joined(separator: "、")) }
                alert = lines.isEmpty ? "取得できる PDF がありません" : lines.joined(separator: "\n")
                articlePage = r.refused.isEmpty ? nil : r.page
            } catch { alert = "\(error)" }
            activity = nil
            do { try await reload() } catch { alert = "\(error)" }
        }
    }

    func deleteRecords(_ some: Set<String>) {
        let ids = some.sorted()
        guard !ids.isEmpty else { return }
        change("文献の削除", undo: { try $0.restoreRecords(ids) }) { try $0.deleteRecords(ids) }
    }

    /// Asks before files go to the Trash; `file` is a single one to take off its record.
    func askToTrash(_ some: Set<String>, file: Attachment? = nil) {
        guard activity == nil, let library, !some.isEmpty else { return }
        let ids = some.sorted()
        activity = "確認中…"
        Task {
            do {
                let plan = try await Task.detached { try library.trashPlan(records: ids, only: file?.id) }.value
                trashing = TrashQuestion(records: ids, file: file, plan: plan)
            } catch { alert = "\(error)" }
            activity = nil
        }
    }

    func trash(_ q: TrashQuestion) {
        let done = Moved()
        if q.file != nil {
            guard let f = q.plan.files.first else { return }
            change("ファイルの削除", undo: { try $0.putBackFile(f, from: done.files) }) { done.files = try $0.removeFile(trashing: q.plan) }
        } else {
            change("文献の削除", undo: { try $0.restoreRecords(q.records, from: done.files) }) { done.files = try $0.deleteRecords(q.records, trashing: q.plan) }
        }
    }

    /// Asks before deleted records are erased; nil for all of them.
    func askToPurge(_ ids: [String]?) {
        guard activity == nil, let library else { return }
        activity = "確認中…"
        Task {
            do { purging = try await Task.detached { try library.purgePlan(ids) }.value } catch { alert = "\(error)" }
            activity = nil
        }
    }

    func purge(_ plan: PurgePlan) {
        // Written by the change and read by its undo, which cannot run before the change has ended.
        final class Done: @unchecked Sendable { var what = Purged() }
        let done = Done()
        change("完全な削除", undo: { try $0.restore(done.what) }) { done.what = try $0.purge(plan) }
    }

    private func loadUnlinked() {
        guard let library else { return }
        // Takes a few seconds, so not in the service, which everything else waits for.
        Task {
            do { unlinked = try await Task.detached { try library.unlinkedFiles() }.value } catch { alert = "\(error)" }
        }
    }

    var unlinkedFile: UnlinkedFile? { unlinked?.first { $0.id == unlinkedID } }

    func restore(_ id: String) { change("文献を戻す", undo: { try $0.deleteRecords([id]) }) { try $0.restoreRecords([id]) } }

    // MARK: Collections, tags, notes

    /// The tree as indented lines.
    var flatTree: [(node: CollectionNode, depth: Int)] {
        func walk(_ nodes: [CollectionNode], _ depth: Int) -> [(node: CollectionNode, depth: Int)] {
            nodes.flatMap { [(node: $0, depth: depth)] + walk($0.children ?? [], depth + 1) }
        }
        return walk(tree, 0)
    }
    func contains(_ collection: String, all ids: Set<String>) -> Bool { !ids.isEmpty && ids.isSubset(of: members[collection] ?? []) }

    func newCollection(in parent: String? = nil, adding ids: Set<String> = []) {
        let id = UUID().uuidString, ids = ids.sorted()
        namePrompt = NamePrompt(title: parent.flatMap { collectionNames[$0] }.map { "「\($0)」の中に新しいコレクションを作る" } ?? "新しいコレクション") { [weak self] name in
            self?.change("コレクションの作成", undo: { l in
                _ = try l.setMembership(ids, in: id, false)
                try l.setCollectionChange(nil, for: id)
            }) { l in
                try l.createCollection(name, in: parent, id: id)
                _ = try l.setMembership(ids, in: id, true)
            }
        }
    }

    private func changeCollection(_ label: String, _ id: String, _ work: @escaping @Sendable (Library) throws -> Void) {
        guard let library else { return }
        do {
            let before = try library.collectionChange(id)
            change(label, undo: { try $0.setCollectionChange(before, for: id) }, work)
        } catch { alert = "\(error)" }
    }
    func renameCollection(_ id: String) {
        namePrompt = NamePrompt(title: "コレクションの名前を変更", text: collectionNames[id] ?? "") { [weak self] name in
            self?.changeCollection("コレクションの名前", id) { try $0.renameCollection(id, to: name) }
        }
    }
    func moveCollection(_ id: String, into parent: String?) { changeCollection("コレクションの移動", id) { try $0.moveCollection(id, into: parent) } }
    func deleteCollection(_ id: String) { changeCollection("コレクションの削除", id) { try $0.deleteCollection(id) } }

    func setMembership(_ some: Set<String>, in c: String, _ on: Bool) {
        // Only the records this changes, so that undoing leaves the others alone.
        let ids = some.filter { (members[c] ?? []).contains($0) != on }.sorted()
        guard !ids.isEmpty else { return }
        change(on ? "コレクションに追加" : "コレクションから外す", undo: { try $0.setMembership(ids, in: c, !on) }) { try $0.setMembership(ids, in: c, on) }
    }

    /// What was dragged: the marked rows if the dragged one is among them.
    func drop(_ texts: [String], on c: String) -> Bool {
        let ids = Set(texts.compactMap { $0.hasPrefix(Self.dragPrefix) ? String($0.dropFirst(Self.dragPrefix.count)) : nil }).filter { rowByID[$0] != nil }
        guard !ids.isEmpty, activity == nil else { return false }
        setMembership(ids.isDisjoint(with: selected) ? ids : ids.union(selected), in: c, true)
        return true
    }
    static let dragPrefix = "tsbib-record:"

    func setTag(_ name: String, _ on: Bool) {
        guard let id = entry?.item.id, let before = overlay(id)?.tagChanges ?? Optional([:]) else { return }
        change(on ? "タグの追加" : "タグの削除", undo: { try $0.restoreTags(before, of: id) }) { try $0.setTag([id], name, on) }
    }

    func saveNote(_ d: NoteDraft, _ text: String) {
        guard let entry, entry.item.id == d.record, let before = overlay(d.note.flatMap { entry.owners[$0.id] } ?? d.record) else { return }
        change("メモの編集", undo: { try $0.restoreNotes(before) }) { try $0.saveNote(text, note: d.note?.id, of: d.record) }
    }

    func removeNote(_ n: Note) {
        guard let entry, let before = overlay(entry.owners[n.id] ?? entry.item.id) else { return }
        let id = entry.item.id
        change("メモの削除", undo: { try $0.restoreNotes(before) }) { try $0.removeNote(n.id, of: id) }
    }

    // MARK: The other Mac

    func title(of id: String) -> String { rowByID[id]?.title ?? (try? library?.store.item(id).title).flatMap { $0 }.map(SearchText.plainTitle) ?? id }

    func resolve(_ c: Conflict, _ how: Library.Resolution) { change("衝突の解決") { try $0.resolve(c, how) } }

    /// Picks up what Dropbox has brought in from the other Mac.
    func syncFromDisk() {
        guard activity == nil, !editing, noteDraft == nil, namePrompt == nil, identical == nil, !syncing, let library, service != nil else { return }
        syncing = true
        Task {
            defer { syncing = false }
            do {
                let changed = try await Task.detached { () -> Bool in
                    guard library.indexIsStale else { return false }
                    try library.refreshIndexIfNeeded()
                    return true
                }.value
                if changed, activity == nil { try await reload() }
            } catch { alert = "\(error)" }
        }
    }

    // MARK: Files of a record

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.message = "追加するファイルを選んでください。ライブラリに複製され、元のファイルはそのまま残ります。"
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func addFiles(_ urls: [URL]) {
        guard let id = entry?.item.id else { return }
        checkIdentical(urls, for: id)
    }

    private func attach(_ urls: [URL], to id: String) {
        guard !urls.isEmpty, let exe = Bundle.main.executableURL else { return }
        change("ファイルの追加") { l in
            for u in urls { try l.addFile(u, to: id) }
            _ = try l.reindex()
            _ = try l.updateFullText(executable: exe) { _, _ in }
        }
    }

    func removeFile(_ a: Attachment) {
        guard let owner = entry?.owners[a.id] else { return }
        change("ファイルの削除", undo: { try $0.putBackFile(a, to: owner) }) { try $0.removeFile(a.id, from: owner) }
    }

    func restoreFile(_ a: Attachment) {
        guard let owner = entry?.owners[a.id] else { return }
        change("ファイルを戻す", undo: { try $0.removeFile(a.id, from: owner) }) { try $0.putBackFile(a, to: owner) }
    }

    func setLabel(_ label: String?, of a: Attachment) {
        guard let owner = entry?.owners[a.id] else { return }
        change("ファイルの種類", undo: { try $0.setLabel(a.label, of: a.id, owner: owner) }) { try $0.setLabel(label, of: a.id, owner: owner) }
    }

    func setMain(_ a: Attachment) {
        guard let id = entry?.item.id, let before = overlay(id)?.mainFile ?? Optional("") else { return }
        change("最初に開くファイル", undo: { try $0.setMainFile(before.isEmpty ? nil : before, of: id) }) { try $0.setMainFile(a.id, of: id) }
    }

    func show(_ a: Attachment) { attachmentID = a.id; pane = .pdf }
    func reveal(_ a: Attachment) {
        if let url = existingFile(a) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func performUndo() {
        guard let undo else { return }
        change("取り消し") { try undo.action($0) }
    }

    /// Writes a change of the user's and brings index and screen up to date.
    private func change(_ label: String, undo: (@Sendable (Library) throws -> Void)? = nil,
                        _ work: @escaping @Sendable (Library) throws -> Void) {
        guard activity == nil, let library else { return }
        activity = "保存中…"
        Task {
            do {
                try await Task.detached {
                    try work(library)
                    _ = try library.reindex()
                }.value
                self.undo = undo.map { (label, $0) }
            } catch { alert = "\(error)" }
            activity = nil
            do { try await reload() } catch { alert = "\(error)" }
        }
    }

    // MARK: BibTeX

    func copyBibTeX() {
        guard let entry else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(BibTeX.entry(entry) + "\n", forType: .string)
    }

    func exportBibTeX() {
        guard let service else { return }
        let ids = visible.map(\.id)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "references.bib"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await service.bibtex(ids).write(to: url, atomically: true, encoding: .utf8) } catch { alert = "\(error)" }
        }
    }

    // MARK: Files

    var attachment: Attachment? { item.flatMap { i in pdfs(of: i).first { $0.id == attachmentID } } }

    func url(of a: Attachment?) -> URL? {
        a.flatMap { library?.url(of: $0) }
    }

    func openExternally() { open(attachment) }
    func open(_ a: Attachment?) {
        guard let url = existingFile(a) else { return }
        NSWorkspace.shared.open(url)
    }
    func revealInFinder() {
        guard let url = existingFile(attachment) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    private func existingFile(_ a: Attachment?) -> URL? {
        guard let url = url(of: a) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { alert = "ファイルがありません:\n\(url.path)"; return nil }
        return url
    }

    // MARK: Updating

    func update() {
        run(library?.config.canImport == false ? "索引を更新中…" : "Zotero から取り込み中…") { library, exe, report in
            var lines: [String] = []
            if library.config.canImport {
                let i = try library.importFromZotero()
                lines.append("文献 \(i.items.total) 件（追加 \(i.items.added)・更新 \(i.items.updated)・除去 \(i.items.removed)）")
            } else { lines.append("文献 \(try library.reindex().count) 件") }
            report("PDF の本文を索引に追加中…")
            let f = try library.updateFullText(executable: exe) { done, total in report("PDF の本文を索引に追加中… \(done)/\(total)") }
            lines.append("本文を新たに \(f.extracted) 件追加")
            if !f.failed.isEmpty { lines.append("読めない PDF: \(f.failed.count) 件") }
            if !f.missing.isEmpty { lines.append("ファイルが無い: \(f.missing.count) 件") }
            return lines.joined(separator: "\n")
        }
    }

    func recognizeScans() {
        run("スキャンを文字認識中…") { library, exe, report in
            let r = try library.recognize(executable: exe) { done, total in report("スキャンを文字認識中… \(done)/\(total) ページ") }
            return "\(r.pages) ページを文字認識しました" + (r.failed.isEmpty ? "" : "\n失敗 \(r.failed.count) ページ（次回に再試行します）")
        }
    }

    /// The selected record alone.
    func updateFromInspire() {
        guard let id = entry?.item.id, activity == nil, let library else { return }
        activity = "INSPIRE に問い合わせ中…"
        Task {
            do {
                let r = try await Task.detached { try await library.updateFromInspire(id) }.value
                alert = switch r {
                case .noIdentifier: "DOI も arXiv 番号も無いので、問い合わせられません。「編集…」で入力してからお試しください。"
                case .notFound: "INSPIRE に見つかりません"
                case .updated(let c): c.isEmpty ? "すでに INSPIRE の最新の内容です" : "更新しました：" + c.joined(separator: "、")
                }
            } catch { alert = "\(error)" }
            activity = nil
            do { try await reload() } catch { alert = "\(error)" }
        }
    }

    /// `refresh`: ask again about papers without a journal reference.
    func lookUp(refresh: Bool = false) {
        guard activity == nil, let library else { return }
        activity = "INSPIRE に問い合わせ中…"
        Task {
            do {
                let r = try await Task.detached {
                    try await library.lookUp(refresh: refresh) { done, total in
                        Task { @MainActor in if self.activity != nil { self.activity = "INSPIRE に問い合わせ中… \(done)/\(total)" } }
                    }
                }.value
                alert = refresh ? "\(r.asked) 件を問い合わせ、\(r.published) 件に新しく出版情報が付きました" : r.asked == 0 ? "新しく問い合わせる文献はありません" : "\(r.asked) 件を問い合わせ、\(r.found) 件の情報を取得しました"
            } catch { alert = "\(error)" }
            activity = nil
            do { try await reload() } catch { alert = "\(error)" }
        }
    }

    private func run(_ start: String,
                     _ work: @escaping @Sendable (Library, URL, @escaping @Sendable (String) -> Void) throws -> String) {
        guard activity == nil, let library, let exe = Bundle.main.executableURL else { return }
        activity = start
        Task {
            let result: Result<String, Error> = await withCheckedContinuation { done in
                // A thread of its own: the work blocks for a long time.
                Thread.detachNewThread {
                    done.resume(returning: Result {
                        try work(library, exe) { text in Task { @MainActor in if self.activity != nil { self.activity = text } } }
                    })
                }
            }
            activity = nil
            do {
                alert = try result.get()
                try await reload()
            } catch { alert = "\(error)" }
        }
    }
}
