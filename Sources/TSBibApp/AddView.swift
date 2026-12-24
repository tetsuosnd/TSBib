import SwiftUI
import TSBibCore

/// Entering addresses and numbers of papers to add.
struct AddView: View {
    let submit: ([Reference], Bool) -> Void
    @State var text = ""
    @AppStorage("fetchPDF") private var pdf = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let (found, unknown) = Reference.parse(text)
        VStack(alignment: .leading, spacing: 12) {
            Text("URL・DOI から登録").font(.headline)
            Text("INSPIRE や arXiv の URL、arXiv 番号、DOI を貼り付けてください。改行や空白で区切れば、まとめて登録できます。")
                .fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text).font(.body.monospaced()).frame(height: 130)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.2)))
            VStack(alignment: .leading, spacing: 3) {
                if !found.isEmpty { Text("\(found.count) 件：" + found.prefix(6).map(\.description).joined(separator: "、") + (found.count > 6 ? " ほか" : "")) }
                if !unknown.isEmpty { Text("読み取れません：" + unknown.prefix(4).joined(separator: "、")).foregroundStyle(.red) }
            }.font(.callout).lineLimit(3).frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
            Toggle("取得できれば PDF も付ける（arXiv と出版社）", isOn: $pdf)
            HStack {
                Spacer()
                Button("キャンセル", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("登録") { dismiss(); submit(found, pdf) }.keyboardShortcut(.defaultAction).disabled(found.isEmpty)
            }
        }.padding(20).frame(width: 520)
    }
}
