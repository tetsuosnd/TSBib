import SwiftUI
import TSBibCore

struct MainView: View {
    @Bindable var model: AppModel

    var body: some View {
        NavigationSplitView {
            Sidebar(model: model).navigationSplitViewColumnWidth(min: 150, ideal: 210)
        } content: {
            Group { if model.showsUnlinked { UnlinkedList(model: model) } else if model.showsDeleted { DeletedList(model: model) } else if model.showsConflicts { ConflictList(model: model) } else if model.showsDuplicates { GroupList(model: model) } else { ItemList(model: model) } }
                .navigationSplitViewColumnWidth(min: 320, ideal: 600)
        } detail: {
            Group { if model.showsUnlinked { UnlinkedDetail(file: model.unlinkedFile) } else if model.showsConflicts || model.showsDeleted { Color.clear } else if model.showsDuplicates { GroupView(model: model) } else { DetailView(model: model) } }
                .navigationSplitViewColumnWidth(min: 340, ideal: 560)
        }
        .overlay { if let p = model.openProblem { WelcomeView(model: model, problem: p) } }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: "書誌・メモ・PDF 本文を検索")
        .toolbar { toolbar }
        .sheet(isPresented: $model.editing) {
            if let e = model.entry { EditView(entry: e) { model.saveEdits(e.item.id, from: $0, to: $1) } }
        }
        .sheet(isPresented: $model.choosingInspire) {
            if let e = model.entry { InspireSheet(entry: e, find: model.inspireFinder(e.item.id)) { model.apply($0, keepingEdits: $1) } }
        }
        .sheet(item: $model.namePrompt) { NameSheet($0) }
        .sheet(item: $model.noteDraft) { d in NoteSheet(d) { model.saveNote(d, $0) } }
        .sheet(isPresented: $model.addingReferences) { AddView { model.add($0, pdf: $1) } }
        .alert("同じファイルがあります", isPresented: Binding { model.identical != nil } set: { if !$0 { model.identical = nil } }, presenting: model.identical) { f in
            let verb = f.record == nil ? "登録" : "追加"
            if f.urls.count == 1 {
                if let there = f.elsewhere.first { Button("その文献を開く") { model.showRecord(there.recordID) } }
                Button("それでも\(verb)") { model.takeIn(f.allowed, for: f.record) }
            } else {
                if !f.others.isEmpty { Button("同じものを除いて\(verb)（\(f.others.count) 個）") { model.takeIn(f.others, for: f.record) } }
                Button("すべて\(verb)（\(f.allowed.count) 個）") { model.takeIn(f.allowed, for: f.record) }
            }
            Button("やめる", role: .cancel) {}
        } message: { Text($0.message) }
        .alert(model.trashing?.title ?? "", isPresented: Binding { model.trashing != nil } set: { if !$0 { model.trashing = nil } }, presenting: model.trashing) { q in
            if !q.plan.files.isEmpty { Button("ゴミ箱へ移す", role: .destructive) { model.trash(q) } }
            else if let a = q.file { Button("ファイルを残して外す", role: .destructive) { model.removeFile(a) } }
            else { Button("文献だけ削除", role: .destructive) { model.deleteRecords(Set(q.records)) } }
            Button("やめる", role: .cancel) {}
        } message: { Text($0.message) }
        .alert("TSBib", isPresented: Binding { model.alert != nil } set: { if !$0 { model.alert = nil } }) {
            if let page = model.articlePage { Link("論文のページを開く", destination: page) }
            Button("OK") {}
        } message: { Text(model.alert ?? "") }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            if let activity = model.activity {
                HStack(spacing: 6) { ProgressView().controlSize(.small); Text(activity).font(.callout) }.padding(.horizontal, 6)
            }
            Menu {
                Button("URL・DOI から登録…") { model.addingReferences = true }
                Button("ファイルから登録…") { model.chooseNew() }
                Divider()
                Button("ブラウザのボタンを設定…") { model.showBrowserSetup() }
            } label: { Label("登録", systemImage: "plus") }
                .disabled(model.activity != nil).help("新しい文献を登録")
            Menu {
                UpdateCommands(model: model)
            } label: { Label("更新", systemImage: "arrow.clockwise") }
                .disabled(model.activity != nil)
                .help(model.library?.config.canImport == false ? "索引と書誌の更新" : "Zotero からの取り込みと索引の更新")
            Button { model.openExternally() } label: { Label("外部アプリで開く", systemImage: "arrow.up.forward.app") }
                .disabled(model.attachment == nil)
                .help("既定のアプリで開く")
            Button { model.revealInFinder() } label: { Label("Finder に表示", systemImage: "folder") }
                .disabled(model.attachment == nil)
                .help("Finder に表示")
        }
    }
}

struct UpdateCommands: View {
    let model: AppModel
    var body: some View {
        Button(model.library?.config.canImport == false ? "索引を更新" : "Zotero から取り込んで索引を更新") { model.update() }
        Button("INSPIRE の情報を取得（未取得の文献）") { model.lookUp() }
        Button("出版情報を調べ直す（掲載誌の無い arXiv 論文）") { model.lookUp(refresh: true) }
        Button("ファイルを整理（出版年/著者-題名）") { model.organize() }
        Button("同一のファイルを1つにまとめる") { model.hideIdentical() }
        Button("スキャンを文字認識（時間がかかります）") { model.recognizeScans() }
    }
}

struct Sidebar: View {
    @Bindable var model: AppModel

    var body: some View {
        List(selection: $model.collection) {
            Label("すべて", systemImage: "books.vertical").badge(model.rows.count).tag(AppModel.all)
            Section("整理") {
                Label("重複の候補", systemImage: "square.on.square").badge(model.groups.count).tag(AppModel.duplicates)
                Label("出版情報あり", systemImage: "arrow.up.doc").badge(model.updates.count).tag(AppModel.publications)
                if !model.ownIDs.isEmpty { Label("TSBib で登録", systemImage: "tray.and.arrow.down").badge(model.ownIDs.count).tag(AppModel.own) }
                if !model.deleted.isEmpty { Label("削除した文献", systemImage: "trash").badge(model.deleted.count).tag(AppModel.removed) }
                Label("紐付かないファイル", systemImage: "questionmark.folder").tag(AppModel.loose).help("どの書誌にも紐付かないファイル")
                if !model.conflicts.isEmpty { Label("編集の衝突", systemImage: "exclamationmark.triangle").badge(model.conflicts.count).tag(AppModel.conflicting) }
            }
            Section {
                OutlineGroup(model.tree, children: \.children) { c in
                    Label(c.name, systemImage: "folder").badge(c.count).tag(c.id)
                        .dropDestination(for: String.self) { texts, _ in model.drop(texts, on: c.id) }
                        .contextMenu { menu(c) }
                }
            } header: {
                HStack {
                    Text("コレクション")
                    Spacer()
                    Button { model.newCollection() } label: { Image(systemName: "plus") }.buttonStyle(.borderless).disabled(model.activity != nil).help("新しいコレクション")
                }
            }
        }
        .confirmationDialog("「\(deleting?.name ?? "")」を削除しますか？", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, presenting: deleting) { c in
            Button("削除", role: .destructive) { model.deleteCollection(c.id) }
        } message: { c in Text((c.children == nil ? "" : "中のコレクションも削除されます。") + "文献は残ります。") }
    }

    @State private var deleting: CollectionNode?

    @ViewBuilder private func menu(_ c: CollectionNode) -> some View {
        Group {
            Button("この中に新しく作る…") { model.newCollection(in: c.id) }
            Button("名前を変更…") { model.renameCollection(c.id) }
            Menu("移動") {
                Button("いちばん上の階層") { model.moveCollection(c.id, into: nil) }
                Divider()
                ForEach(model.flatTree.filter { $0.node.id != c.id }, id: \.node.id) { t in
                    Button(String(repeating: "　", count: t.depth) + t.node.name) { model.moveCollection(c.id, into: t.node.id) }
                }
            }
            Divider()
            Button("削除…", role: .destructive) { deleting = c }
        }.disabled(model.activity != nil)
    }
}

struct ItemList: View {
    @Bindable var model: AppModel

    var body: some View {
        Table(of: ItemRow.self, selection: $model.selected, sortOrder: $model.sortOrder) {
            TableColumn("題名", value: \.title) { r in
                HStack(spacing: 4) {
                    Text(r.title).lineLimit(1)
                    let n = model.duplicates(of: r.id)
                    if n > 0 {
                        Text("+\(n)").font(.caption).foregroundStyle(.secondary).help("同じ文献の記録がほかに \(n) 件あります")
                    }
                }.help(r.title)
            }.width(min: 140, ideal: 203)
            TableColumn("著者", value: \.authors).width(min: 60, ideal: 95)
            TableColumn("年", value: \.year) { Text($0.year == 0 ? "" : String($0.year)).monospacedDigit() }.width(40)
            TableColumn("掲載誌", value: \.venue).width(min: 50, ideal: 75)
            TableColumn("追加日", value: \.dateAdded) { Text($0.dateAdded.prefix(10)).monospacedDigit() }.width(min: 40, ideal: 90)
        } rows: {
            ForEach(model.visible) { TableRow($0).draggable(AppModel.dragPrefix + $0.id) }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty {
                Group {
                    Menu("コレクション") { CollectionMenuItems(model: model, ids: ids) }
                    if let c = model.collection, !c.hasPrefix("*"), let name = model.collectionNames[c] {
                        Button("「\(name)」から外す") { model.setMembership(ids, in: c, false) }
                    }
                    Divider()
                    if ids.count > 1 { Button("1つにまとめる") { model.mergeRecords(ids) } }
                    Button(ids.count == 1 ? "文献を削除" : "\(ids.count) 件の文献を削除", role: .destructive) { model.deleteRecords(ids) }
                    Button("ファイルごと削除…", role: .destructive) { model.askToTrash(ids) }
                }.disabled(model.activity != nil)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let local = urls.filter(\.isFileURL)
            model.register(local)
            return !local.isEmpty
        }
        .overlay {
            if model.visible.isEmpty, model.library != nil {
                ContentUnavailableView(model.isSearching ? "見つかりません" : "文献がありません", systemImage: "magnifyingglass")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text(model.searchMessage ?? "\(model.visible.count) 件")
                Spacer()
                if model.isSearching {
                    if model.sortOrder.isEmpty { Text("関連度順") } else {
                        Button("関連度順に戻す") { model.sortByRelevance() }.buttonStyle(.link)
                    }
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.bar)
        }
        .navigationTitle("TSBib")
    }
}

struct DetailView: View {
    @Bindable var model: AppModel

    var body: some View {
        if let item = model.item {
            VStack(spacing: 0) {
                header(item)
                Divider()
                if model.pane == .pdf { pdf(item) } else { InfoView(entry: model.entry!, model: model) }
            }
        } else {
            if model.selected.count > 1 {
                ContentUnavailableView {
                    Label("\(model.selected.count) 件を選択中", systemImage: "doc.on.doc")
                } actions: {
                    Menu("コレクション") { CollectionMenuItems(model: model, ids: model.selected) }.fixedSize()
                    Button("1つにまとめる") { model.mergeRecords(model.selected) }.help("PDF・メモ・タグも1つの文献に集めます。⌥⌘Z で元に戻せます")
                    Button("削除") { model.deleteRecords(model.selected) }.help("ファイルは残ります。⌥⌘Z で元に戻せます")
                    Button("ファイルごと削除…") { model.askToTrash(model.selected) }.help("ファイルもゴミ箱へ移します")
                }.disabled(model.activity != nil)
            } else { ContentUnavailableView("文献を選んでください", systemImage: "doc.text") }
        }
    }

    private func header(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(SearchText.plainTitle(item.title ?? "（題名なし）")).font(.headline).lineLimit(3).textSelection(.enabled)
            HStack {
                Picker("表示", selection: $model.pane) {
                    ForEach(AppModel.Pane.allCases, id: \.self) { Text($0.rawValue) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                let files = model.pdfs(of: item)
                if files.count > 1 {
                    Picker("ファイル", selection: $model.attachmentID) {
                        ForEach(files, id: \.id) { Text(($0.label.map { "\($0) — " } ?? "") + $0.fileName).tag(Optional($0.id)) }
                    }.labelsHidden()
                }
                Spacer()
                if let m = model.currentMatch {
                    Text((Documents.handles(m.path) ? "ファイル内で一致" : "p.\(m.page)") + "（\(model.matchIndex + 1)/\(model.matches.count)）\(m.recognized ? " OCR" : "")")
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .help(m.recognized ? "スキャンのページなので、該当箇所の強調はできません" : "検索語のあるページ")
                    Button { model.step(-1) } label: { Image(systemName: "chevron.up") }.help("前の一致ページ")
                    Button { model.step(1) } label: { Image(systemName: "chevron.down") }.help("次の一致ページ")
                }
            }
            if let s = model.snippet, model.isSearching {
                Text(s).font(.callout).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func pdf(_ item: Item) -> some View {
        if let a = model.attachment, let url = model.url(of: a) {
            if !FileManager.default.fileExists(atPath: url.path) {
                ContentUnavailableView("ファイルがありません", systemImage: "questionmark.folder", description: Text(url.path))
            } else if url.pathExtension.lowercased() == "pdf" {
                let m = model.currentMatch.flatMap { $0.path == a.textKey ? $0 : nil }
                PDFPane(url: url, page: m?.page, patterns: m == nil ? [] : model.highlightPatterns)
            } else {
                PreviewPane(url: url)
            }
        } else {
            ContentUnavailableView("ファイルがありません", systemImage: "doc")
        }
    }
}

struct InfoView: View {
    let entry: Entry
    var item: Item { entry.item }
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 6) {
                    row("著者", item.creators.prefix(30).map(\.displayName).joined(separator: ", ") + (item.creators.count > 30 ? " ほか（全 \(item.creators.count) 名）" : ""))
                    row("掲載", Self.venue(item))
                    row("発行日", item.fields["date"])
                    link("DOI", entry.doi, "https://doi.org/")
                    link("arXiv", entry.arxivID, "https://arxiv.org/abs/")
                    if let r = entry.remote?.recid { link("INSPIRE", entry.remote?.texkey ?? "\(r)", "https://inspirehep.net/literature/\(r)", appending: false) }
                    if entry.doi == nil, entry.arxivID == nil { link("URL", item.fields["url"], "") }
                    row("ISBN", item.fields["ISBN"])
                }
                HStack {
                    Button("編集…") { model.editing = true }.disabled(!model.canEdit)
                    Button("BibTeX をコピー") { model.copyBibTeX() }
                    Menu("文献を削除") {
                        Button("削除（ファイルは残します）") { model.deleteRecords([item.id]) }
                        Button("ファイルごと削除…") { model.askToTrash([item.id]) }
                    }.fixedSize().disabled(model.activity != nil).help("⌥⌘Z で元に戻せます")
                    if entry.edited, entry.fromInspire || !item.isOwn {
                        Text("TSBib で編集済み").foregroundStyle(.secondary)
                        Button("編集を取り消す") { model.discardEdits() }.disabled(model.activity != nil)
                    }
                }
                if entry.remote?.record != nil {
                    Text((entry.fromInspire ? "書誌は INSPIRE の内容です" : "書誌は元の内容です") + (entry.chosen != nil ? "（論文を指定済み）" : "")).foregroundStyle(.secondary)
                }
                HStack {
                    if entry.remote?.recid != nil || entry.doi != nil || entry.arxivID != nil || entry.chosen != nil {
                        if entry.remote?.record != nil {
                            Button(entry.fromInspire ? "元の書誌にする" : "INSPIRE の書誌にする") { model.useOwnData(entry.fromInspire) }
                        }
                        Button("INSPIRE で更新") { model.updateFromInspire() }.help("この文献の書誌と BibTeX を、INSPIRE の最新の内容にします")
                    }
                    Button("URL を指定…") { model.choosingInspire = true }.help("この文献の書誌を、指定した論文のもので上書きします")
                    if entry.chosen != nil { Button("指定をやめる") { model.releaseInspire() }.help("INSPIRE の論文を、DOI・arXiv 番号で決めるようにします") }
                }.disabled(!model.canEdit)
                if let j = entry.publicationUpdate {
                    HStack {
                        Text("出版情報があります：\(j.text)")
                        Button("書誌に反映") { model.applyPublication() }.disabled(model.activity != nil)
                    }
                }
                FileList(entry: entry, model: model)
                if !entry.merged.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("まとめた記録").font(.subheadline.bold())
                        ForEach(entry.merged, id: \.self) { id in
                            HStack { Text(id).monospaced(); Button("分ける") { model.unmerge(id) }.disabled(model.activity != nil) }
                        }
                    }
                }
                BelongingRows(entry: entry, model: model)
                if let abstract = item.fields["abstractNote"], !abstract.isEmpty { block("要旨", SearchText.plainTitle(abstract)) }
                NoteList(entry: entry, model: model)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textSelection(.enabled)
    }

    static func typeName(_ t: String) -> String {
        ["journalArticle": "論文", "preprint": "プレプリント", "book": "本", "bookSection": "本の章", "conferencePaper": "会議録",
         "thesis": "学位論文", "report": "報告書", "document": "文書", "presentation": "発表"][t] ?? t
    }

    static func venue(_ item: Item) -> String {
        let f = item.fields
        let name = f["publicationTitle"] ?? f["proceedingsTitle"] ?? f["bookTitle"] ?? f["publisher"] ?? f["repository"] ?? ""
        return [name, f["volume"], f["issue"].map { "(\($0))" }, f["pages"].map { "p. \($0)" }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    @ViewBuilder private func row(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            GridRow { Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing); Text(value) }
        }
    }

    @ViewBuilder private func link(_ label: String, _ value: String?, _ prefix: String, appending: Bool = true) -> some View {
        if let value, let url = URL(string: appending ? prefix + value : prefix), ["http", "https"].contains(url.scheme) {
            GridRow { Text(label).foregroundStyle(.secondary); Link(value, destination: url) }
        }
    }

    private func block(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(label).font(.subheadline.bold()); Text(text) }
    }
}
