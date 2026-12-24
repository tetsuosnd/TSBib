import SwiftUI
import TSBibCore

struct GroupList: View {
    @Bindable var model: AppModel
    @State private var confirming = false

    var body: some View {
        let certain = model.groups.filter(\.certain), rest = model.groups.filter { !$0.certain }
        List(selection: $model.groupID) {
            section("確実（番号と題名が一致）", certain)
            section("要確認", rest)
        }
        .overlay { if model.groups.isEmpty { ContentUnavailableView("重複の候補はありません", systemImage: "checkmark.circle") } }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack {
                Text("\(model.groups.count) 組")
                Spacer()
                if let undo = model.undo { Button("元に戻す：\(undo.label)") { model.performUndo() }.buttonStyle(.link) }
                if !certain.isEmpty { Button("確実なものをすべてまとめる…") { confirming = true }.disabled(model.activity != nil) }
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 5).background(.bar)
        }
        .confirmationDialog("確実な重複 \(certain.count) 組をまとめますか？", isPresented: $confirming) {
            Button("まとめる") { model.mergeAll(certain) }
            Button("キャンセル", role: .cancel) {}
        } message: { Text("記録も PDF も消えません。Zotero 側も変わりません。あとで1件ずつ分けることもできます。") }
        .navigationTitle("重複の候補")
    }

    @ViewBuilder private func section(_ title: String, _ groups: [DuplicateGroup]) -> some View {
        if !groups.isEmpty {
            Section("\(title) \(groups.count) 組") {
                ForEach(groups) { g in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(g.title).lineLimit(1)
                        Text("\(g.ids.count) 件・" + g.evidence.map(\.label).joined(separator: "・"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.tag(g.id)
                }
            }
        }
    }
}

/// The records of one group side by side. Values that differ from the kept record are coloured.
struct GroupView: View {
    @Bindable var model: AppModel

    var body: some View {
        if let group = model.group, !model.groupEntries.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("残す記録を選んで、まとめます。ほかの記録の PDF・メモ・タグ・コレクションも引き継がれます。").font(.callout)
                    HStack {
                        Button("まとめる") { model.mergeGroup(group) }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
                        Button("別の文献") { model.markDistinct(group) }.help("今後、この組み合わせを候補に出しません")
                    }.disabled(model.activity != nil)
                }.padding(12)
                Divider()
                GeometryReader { g in
                    ScrollView([.horizontal, .vertical]) {
                        table.padding(14).frame(minWidth: g.size.width, minHeight: g.size.height, alignment: .topLeading)
                    }
                }
            }
        } else {
            ContentUnavailableView("組を選んでください", systemImage: "square.on.square")
        }
    }

    private var table: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
            GridRow {
                Text("")
                ForEach(model.groupEntries, id: \.item.id) { e in
                    let kept = e.item.id == model.keep
                    Button { model.keep = e.item.id } label: {
                        Label(kept ? "これを残す" : "こちらを残す", systemImage: kept ? "largecircle.fill.circle" : "circle")
                    }.buttonStyle(.plain).foregroundStyle(kept ? Color.accentColor : .secondary)
                }
            }
            row("題名") { SearchText.plainTitle($0.item.title ?? "") }
            row("著者") { $0.item.creators.prefix(6).map(\.shortName).joined(separator: ", ") + ($0.item.creators.count > 6 ? " ほか" : "") }
            row("種類") { InfoView.typeName($0.item.type) }
            row("掲載") { InfoView.venue($0.item) }
            row("発行日") { $0.item.fields["date"] ?? "" }
            row("DOI") { $0.doi ?? "" }
            row("arXiv") { $0.arxivID ?? "" }
            row("INSPIRE") { $0.remote?.texkey ?? "" }
            row("コレクション") { $0.item.collections.compactMap { model.collectionNames[$0] }.joined(separator: ", ") }
            row("タグ") { $0.item.tags.map(\.name).joined(separator: ", ") }
            row("メモ") { $0.item.notes.isEmpty ? "" : "\($0.item.notes.count) 件" }
            row("追加日") { String($0.item.dateAdded.prefix(10)) }
            GridRow {
                Text("PDF").foregroundStyle(.secondary)
                ForEach(model.groupEntries, id: \.item.id) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.pdfs(of: e.item), id: \.id) { a in
                            Button { model.open(a) } label: {
                                Text((a.path! as NSString).lastPathComponent).multilineTextAlignment(.leading).foregroundStyle(.link)
                            }.buttonStyle(.plain)
                        }
                    }.frame(width: 230, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func row(_ label: String, _ value: @escaping (Entry) -> String) -> some View {
        let values = model.groupEntries.map(value)
        if values.contains(where: { !$0.isEmpty }) {
            let kept = model.groupEntries.first { $0.item.id == model.keep }.map(value)
            GridRow {
                Text(label).foregroundStyle(.secondary)
                ForEach(Array(zip(model.groupEntries.map(\.item.id), values)), id: \.0) { _, v in
                    Text(v.isEmpty ? "—" : v).foregroundStyle(v == kept ? Color.primary : .orange)
                        .textSelection(.enabled).frame(width: 230, alignment: .leading)
                }
            }
        }
    }
}
