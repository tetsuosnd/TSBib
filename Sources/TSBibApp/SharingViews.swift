import QuickLookUI
import SwiftUI
import TSBibCore

/// Slides and other documents, shown by macOS's own preview.
struct PreviewPane: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let v = QLPreviewView(frame: .zero, style: .normal)!
        v.autostarts = false
        v.previewItem = url as NSURL
        return v
    }
    func updateNSView(_ v: QLPreviewView, context: Context) {
        if (v.previewItem as? NSURL) as URL? != url { v.previewItem = url as NSURL }
    }
}

/// Records that were changed on both Macs at once.
struct ConflictList: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("2台の Mac で、同期する前に同じ文献が変更されました。どちらを使うか選んでください。選ばなかった方も、ライブラリの conflicts フォルダに残ります。")
                ForEach(model.conflicts) { c in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(model.title(of: c.recordID)).font(.headline)
                        HStack(alignment: .top, spacing: 20) {
                            version("今の内容", c.current)
                            version("もう一方の内容", c.other)
                        }
                        HStack {
                            if c.canCombine { Button("両方を合わせる") { model.resolve(c, .combine) }.buttonStyle(.borderedProminent) }
                            Button("今の内容を使う") { model.resolve(c, .keepCurrent) }
                            Button("もう一方を使う") { model.resolve(c, .useOther) }
                        }.disabled(model.activity != nil)
                        Text(c.file).font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay { if model.conflicts.isEmpty { ContentUnavailableView("衝突はありません", systemImage: "checkmark.circle") } }
        .navigationTitle("編集の衝突")
    }

    private func version(_ label: String, _ o: Overlay?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.subheadline.bold())
            let lines = o?.summary ?? []
            if lines.isEmpty { Text("変更なし").foregroundStyle(.secondary) }
            ForEach(lines, id: \.label) { l in Text("\(l.label)：\(l.value)").lineLimit(6) }
        }
        .textSelection(.enabled).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
    }
}
