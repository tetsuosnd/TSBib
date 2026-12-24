import SwiftUI
import TSBibCore

/// Naming the INSPIRE paper of a record, and looking at what changes before it is stored.
struct InspireSheet: View {
    let entry: Entry
    let find: @Sendable (Reference) async throws -> InspireChoice
    let apply: (InspireChoice, _ keepingEdits: Bool) -> Void
    @State var text = ""
    @State var choice: InspireChoice?
    @State private var asked = ""
    @State private var keepsEdits = false
    @State private var problem: String?
    @State private var search: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("INSPIRE の論文を指定").font(.headline)
            Text("この文献の書誌を、指定した論文のもので上書きします。ファイル・メモ・タグ・コレクションは変わりません。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("URL", text: $text, prompt: Text(verbatim: "https://inspirehep.net/literature/…")).labelsHidden().onSubmit(ask)
                Button("調べる", action: ask).disabled(Library.inspireReference(text) == nil || search != nil)
            }
            Group {
                if search != nil { HStack { ProgressView().controlSize(.small); Text("INSPIRE に問い合わせ中…") } }
                else if let problem { Text(problem).foregroundStyle(.red) }
                else if !text.isEmpty, Library.inspireReference(text) == nil { Text("INSPIRE の URL か番号を1つ入れてください").foregroundStyle(.red) }
            }.font(.callout)
            if let choice, text == asked || asked.isEmpty { preview(choice) } else { Spacer() }
            HStack {
                Text("⌥⌘Z で元に戻せます").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("上書き") { if let choice { dismiss(); apply(choice, keepsEdits) } }
                    .buttonStyle(.borderedProminent).disabled(choice == nil || search != nil || !(text == asked || asked.isEmpty))
            }
        }
        .padding(20).frame(width: 720, height: 560)
        .onDisappear { search?.cancel() }
    }

    @ViewBuilder private func preview(_ c: InspireChoice) -> some View {
        let changes = c.changes(keepingEdits: keepsEdits)
        VStack(alignment: .leading, spacing: 8) {
            Text(c.title).font(.title3.bold()).lineLimit(2).textSelection(.enabled)
            if let o = c.other {
                Label("この論文は、別の文献として登録済みです：\(o.title)。上書きすると重複の候補に出ます。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if !c.edits.isEmpty { Toggle("自分で編集した項目は残す（\(c.edits.joined(separator: "、"))）", isOn: $keepsEdits) }
            if changes.isEmpty { Text("書誌の内容は変わりません").foregroundStyle(.secondary) }
            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: 12, verticalSpacing: 8) {
                    if !changes.isEmpty { GridRow { Text(""); Text("今の書誌"); Text("上書きした後") }.font(.callout.bold()) }
                    ForEach(changes) { x in
                        Divider()
                        GridRow {
                            Text(x.label).foregroundStyle(.secondary).fixedSize()
                            value(x.old).foregroundStyle(.secondary)
                            value(x.new)
                        }.font(.callout)
                    }
                }.frame(maxWidth: .infinity, alignment: .topLeading)
            }.frame(maxHeight: .infinity)
        }
    }

    private func value(_ s: String) -> some View {
        Text(s.isEmpty ? "（なし）" : s).lineLimit(4).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ask() {
        guard search == nil, let r = Library.inspireReference(text) else { return }
        asked = text; choice = nil; problem = nil
        search = Task {
            do { choice = try await find(r) } catch { problem = "\(error)" }
            search = nil
        }
    }
}
