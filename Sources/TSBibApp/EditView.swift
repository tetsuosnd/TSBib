import SwiftUI
import TSBibCore

/// Form for correcting bibliographic data. Nothing is stored until 保存.
struct EditView: View {
    private struct Name: Identifiable { let id = UUID(); var role, last, first: String }

    let entry: Entry
    let save: (_ initial: Draft, _ draft: Draft) -> Void
    @Environment(\.dismiss) private var dismiss
    private let initial: Draft
    @State private var draft: Draft
    @State private var names: [Name]
    /// Large collaborations have thousands of authors; the rest is kept as it is.
    private static let shownNames = 60

    init(entry: Entry, save: @escaping (Draft, Draft) -> Void) {
        self.entry = entry
        self.save = save
        initial = Draft(entry)
        _draft = State(initialValue: initial)
        _names = State(initialValue: initial.creators.prefix(Self.shownNames).map { Name(role: $0.role, last: $0.last, first: $0.first ?? "") })
    }

    private var result: Draft {
        var d = draft
        d.creators = names.map { Creator(role: $0.role, first: $0.first, last: $0.last) } + initial.creators.dropFirst(Self.shownNames)
        d.normalize()
        return d
    }

    var body: some View {
        let result = result, problem = result.problem(comparedTo: initial)
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("種類", selection: $draft.type) {
                        ForEach(Draft.types, id: \.id) { Text($0.label).tag($0.id) }
                        if !Draft.types.contains(where: { $0.id == draft.type }) { Text(draft.type).tag(draft.type) }
                    }
                    TextField("題名", text: value("title"), axis: .vertical)
                    ForEach(Draft.fields(for: draft.type)) { f in TextField(f.label, text: value(f.id)) }
                }
                Section("著者") {
                    ForEach($names) { $n in
                        HStack {
                            Picker("役割", selection: $n.role) {
                                ForEach(Draft.roles, id: \.id) { Text($0.label).tag($0.id) }
                                if !Draft.roles.contains(where: { $0.id == n.role }) { Text(n.role).tag(n.role) }
                            }.fixedSize()
                            TextField("姓", text: $n.last, prompt: Text("姓・団体名"))
                            TextField("名", text: $n.first, prompt: Text("名"))
                            Button { move(n.id, -1) } label: { Image(systemName: "arrow.up") }.disabled(names.first?.id == n.id).help("上へ")
                            Button { move(n.id, 1) } label: { Image(systemName: "arrow.down") }.disabled(names.last?.id == n.id).help("下へ")
                            Button { names.removeAll { $0.id == n.id } } label: { Image(systemName: "minus.circle") }.help("削除")
                        }.labelsHidden().buttonStyle(.borderless)
                    }
                    if initial.creators.count > Self.shownNames {
                        Text("ほか \(initial.creators.count - Self.shownNames) 名はそのまま残ります").foregroundStyle(.secondary)
                    } else {
                        Button("著者を追加") { names.append(Name(role: "author", last: "", first: "")) }
                    }
                }
                Section("要旨") { TextEditor(text: value("abstractNote")).font(.body).frame(height: 130) }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Text(problem).foregroundStyle(.red) }
                else if entry.remote?.bibtex != nil { Text("BibTeX は INSPIRE のものを使うので、変更は反映されません").foregroundStyle(.secondary) }
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save(initial, result); dismiss() }.keyboardShortcut("s")
                    .buttonStyle(.borderedProminent).disabled(problem != nil || result == initial)
            }.font(.callout).padding(12)
        }
        .frame(minWidth: 640, idealWidth: 680, minHeight: 560, idealHeight: 720)
    }

    private func value(_ key: String) -> Binding<String> { Binding { draft.values[key] ?? "" } set: { draft.values[key] = $0 } }

    private func move(_ id: UUID, _ by: Int) {
        guard let i = names.firstIndex(where: { $0.id == id }), names.indices.contains(i + by) else { return }
        names.swapAt(i, i + by)
    }
}

/// The files of a record, with what each of them is.
struct FileList: View {
    let entry: Entry
    let model: AppModel
    @State private var naming: Attachment?
    @State private var name = ""
    @State private var isTarget = false

    var body: some View {
        let files = model.pdfs(of: entry.item)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("ファイル").font(.subheadline.bold())
                Button("追加…") { model.chooseFiles() }.disabled(model.activity != nil)
                Button("PDF を取得") { model.fetchPDF() }.disabled(model.activity != nil || (entry.doi == nil && entry.arxivID == nil))
                    .help("arXiv と出版社から取得します")
                Text("ここにドロップしても追加できます").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(files, id: \.id) { a in
                HStack(alignment: .firstTextBaseline) {
                    Menu(a.label ?? "種類なし") { labelMenu(a) }.fixedSize().disabled(model.activity != nil)
                    Text([FileRoot.papers, FileRoot.organized].contains(a.root) ? a.path! : a.fileName).frame(maxWidth: .infinity, alignment: .leading)
                    Menu {
                        Button("表示") { model.show(a) }
                        Button("外部アプリで開く") { model.open(a) }
                        Button("Finder に表示") { model.reveal(a) }
                        Divider()
                        Button("最初に開くファイルにする") { model.setMain(a) }.disabled(files.first?.id == a.id || model.activity != nil)
                        Divider()
                        Button(a.root == FileRoot.added ? "削除" : "削除（元のファイルは残ります）", role: .destructive) { model.removeFile(a) }.disabled(model.activity != nil)
                        Button("削除してゴミ箱へ…", role: .destructive) { model.askToTrash([entry.item.id], file: a) }.disabled(model.activity != nil)
                    } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize()
                }
            }
            if !entry.removedFiles.isEmpty {
              DisclosureGroup("表示していないファイル（削除・同一）\(entry.removedFiles.count) 件") { ForEach(entry.removedFiles, id: \.id) { a in
                HStack {
                    Text(a.fileName).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Button("戻す") { model.restoreFile(a) }.disabled(model.activity != nil)
                }
              } }.font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(isTarget ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04)))
        .dropDestination(for: URL.self) { urls, _ in
            let local = urls.filter(\.isFileURL)
            model.addFiles(local)
            return !local.isEmpty
        } isTargeted: { isTarget = $0 }
        .alert("ファイルの種類", isPresented: Binding { naming != nil } set: { if !$0 { naming = nil } }) {
            TextField("例：講演版", text: $name)
            Button("決定") { if let a = naming { model.setLabel(name, of: a) } }
            Button("キャンセル", role: .cancel) {}
        }
    }

    @ViewBuilder private func labelMenu(_ a: Attachment) -> some View {
        ForEach(Library.suggestedLabels, id: \.self) { l in Button(l) { model.setLabel(l, of: a) } }
        Divider()
        Button("ほかの名前…") { name = a.label ?? ""; naming = a }
        if a.label != nil { Button("種類なし") { model.setLabel(nil, of: a) } }
    }
}
