import SwiftUI
import TSBibCore

/// Asks for one line of text: the name of a collection.
struct NamePrompt: Identifiable {
    let id = UUID()
    var title: String
    var text = ""
    var action: (String) -> Void
}

struct NameSheet: View {
    let prompt: NamePrompt
    @State private var text: String
    @Environment(\.dismiss) private var dismiss
    init(_ prompt: NamePrompt) { self.prompt = prompt; _text = State(initialValue: prompt.text) }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(prompt.title).font(.headline)
            TextField("名前", text: $text).onSubmit(done)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("決定", action: done).keyboardShortcut(.defaultAction).disabled(isEmpty)
            }
        }.padding(16).frame(width: 360)
    }
    private func done() { if !isEmpty { dismiss(); prompt.action(text) } }
}

struct NoteDraft: Identifiable {
    let id = UUID()
    /// nil for a new note.
    var note: Note?
    var text = ""
    var record: String
}

struct NoteSheet: View {
    let draft: NoteDraft
    let save: (String) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss
    init(_ draft: NoteDraft, save: @escaping (String) -> Void) { self.draft = draft; self.save = save; _text = State(initialValue: draft.text) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(draft.note == nil ? "メモを追加" : "メモを編集").font(.headline)
            TextEditor(text: $text).font(.body).border(.separator)
            if let n = draft.note, SearchText.isFormatted(n.html) {
                Text("このメモには書式（リンクや箇条書き）があります。保存すると文字だけになります。").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { dismiss(); save(text) }.keyboardShortcut("s").buttonStyle(.borderedProminent)
                    .disabled(text == draft.text || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(16).frame(minWidth: 520, idealWidth: 560, minHeight: 320, idealHeight: 380)
    }
}

/// All collections as a menu, for one or several records. A check mark: all of them are in it.
struct CollectionMenuItems: View {
    let model: AppModel
    let ids: Set<String>
    var body: some View {
        ForEach(model.flatTree, id: \.node.id) { c in
            let on = model.contains(c.node.id, all: ids)
            Button { model.setMembership(ids, in: c.node.id, !on) } label: {
                Text((on ? "✓ " : "　 ") + String(repeating: "　", count: c.depth) + c.node.name)
            }
        }
        if !model.flatTree.isEmpty { Divider() }
        Button("新しいコレクションに入れる…") { model.newCollection(adding: ids) }
    }
}

/// Collections and tags of the selected record.
struct BelongingRows: View {
    let entry: Entry
    let model: AppModel
    @State private var tag = ""

    var body: some View {
        let id = entry.item.id, busy = model.activity != nil
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("コレクション").font(.subheadline.bold())
                Text(entry.item.collections.compactMap { model.collectionNames[$0] }.sorted().joined(separator: "、")).foregroundStyle(.secondary)
                Menu("変更") { CollectionMenuItems(model: model, ids: [id]) }.fixedSize().disabled(busy)
            }
            HStack(alignment: .firstTextBaseline) {
                Text("タグ").font(.subheadline.bold())
                Text(entry.item.tags.map(\.name).joined(separator: "、")).foregroundStyle(.secondary)
                if !entry.item.tags.isEmpty {
                    Menu("外す") { ForEach(entry.item.tags, id: \.name) { t in Button(t.name) { model.setTag(t.name, false) } } }.fixedSize().disabled(busy)
                }
                TextField("タグを追加", text: $tag).frame(width: 110).disabled(busy)
                    .onSubmit { let t = tag; tag = ""; if !t.trimmingCharacters(in: .whitespaces).isEmpty { model.setTag(t, true) } }
            }
        }
        .onChange(of: id) { tag = "" }
    }
}

struct NoteList: View {
    let entry: Entry
    let model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("メモ").font(.subheadline.bold())
                Button("追加…") { model.noteDraft = NoteDraft(record: entry.item.id) }
            }.disabled(model.activity != nil)
            ForEach(entry.item.notes, id: \.id) { n in
                VStack(alignment: .leading, spacing: 4) {
                    Text(SearchText.readableNote(n.html))
                    HStack {
                        Button("編集…") { model.noteDraft = NoteDraft(note: n, text: SearchText.readableNote(n.html), record: entry.item.id) }
                        Button("削除") { model.removeNote(n) }.help("⌥⌘Z で元に戻せます")
                    }.controlSize(.small).disabled(model.activity != nil)
                }
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            }
        }
    }
}

struct DeletedList: View {
    let model: AppModel
    var body: some View {
        List(model.deleted) { r in
            HStack {
                Text(r.title).lineLimit(2)
                Spacer()
                Button("戻す") { model.restore(r.id) }
                Button("完全に削除…", role: .destructive) { model.askToPurge([r.id]) }
            }.disabled(model.activity != nil)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text("削除した文献のデータは残っています。ゴミ箱へ移したファイルは、Finder のゴミ箱から戻してください。").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("すべて完全に削除…", role: .destructive) { model.askToPurge(nil) }.fixedSize().disabled(model.activity != nil || model.deleted.isEmpty)
            }
                .padding(.horizontal, 10).padding(.vertical, 5).frame(maxWidth: .infinity).background(.bar)
        }
        .navigationTitle("削除した文献")
        .alert(model.purging?.question ?? "", isPresented: Binding { model.purging != nil } set: { if !$0 { model.purging = nil } }, presenting: model.purging) { p in
            if !p.records.isEmpty { Button("完全に削除", role: .destructive) { model.purge(p) } }
            Button(p.records.isEmpty ? "OK" : "やめる", role: .cancel) {}
        } message: { Text($0.message) }
    }
}

extension PurgePlan {
    var question: String {
        switch records.count {
        case 0: "完全に削除できる文献がありません"
        case 1: "「\(records[0].title.prefix(80))」を完全に削除しますか？"
        default: "\(records.count) 件の文献を完全に削除しますか？"
        }
    }
    var message: String {
        func some(_ all: [String]) -> [String] { all.prefix(6).map { "・" + $0 } + (all.count > 6 ? ["ほか \(all.count - 6)"] : []) }
        var lines: [String] = []
        if !records.isEmpty {
            lines.append("書誌・メモ・タグなどの記録が TSBib から消え、「戻す」はできなくなります。もう1台の Mac からも消えます。")
            if !files.isEmpty { lines.append("ゴミ箱へ移すファイル \(files.count) 個（\(size.formatted(.byteCount(style: .file)))）："); lines += some(files.map(\.url.lastPathComponent)) }
        }
        if !kept.isEmpty { lines.append("残すファイル："); lines += some(kept.map { "\($0.name)（\($0.reason)）" }) }
        if !skipped.isEmpty { lines.append("削除しない文献："); lines += some(skipped.map { "\($0.title.prefix(60))（\($0.reason)）" }) }
        if !records.isEmpty { lines.append("記録もゴミ箱へ移すので、直後なら ⌥⌘Z で戻せます。Zotero のフォルダにある元のファイルは残ります。") }
        return lines.joined(separator: "\n")
    }
}
