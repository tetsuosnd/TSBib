import AppKit
import SwiftUI
import TSBibCore

/// What is asked before files go to the Trash.
struct TrashQuestion: Sendable {
    var records: [String]
    /// A single file to take off its record; nil when records are deleted.
    var file: Attachment?
    var plan: TrashPlan

    var title: String {
        if let file { return "「\(file.fileName)」をゴミ箱へ移しますか？" }
        return records.count == 1 ? "この文献をファイルごと削除しますか？" : "\(records.count) 件の文献をファイルごと削除しますか？"
    }
    var message: String {
        var lines: [String] = []
        if plan.files.isEmpty { lines.append("ゴミ箱へ移せるファイルはありません。") } else {
            lines.append("\(plan.files.count) 個のファイル（\(plan.size.formatted(.byteCount(style: .file)))）をゴミ箱へ移します。もう1台の Mac からも消えます。")
        }
        if !plan.kept.isEmpty {
            lines.append("移さないファイル：")
            lines += plan.kept.prefix(6).map { "\($0.name)（\($0.reason)）" }
            if plan.kept.count > 6 { lines.append("ほか \(plan.kept.count - 6) 個") }
        }
        if !plan.files.isEmpty {
            lines.append("直後なら ⌥⌘Z で戻せます。" + (plan.files.contains { $0.attachment.original != nil } ? "Zotero のフォルダにある元のファイルは残ります。" : ""))
        }
        return lines.joined(separator: "\n")
    }
}

/// Where the files went, for undoing. Written by the change and read by its undo, which cannot run
/// before the change has ended.
final class Moved: @unchecked Sendable { var files: [TrashedFile] = [] }

/// Files that no record has.
struct UnlinkedList: View {
    @Bindable var model: AppModel
    @State private var order = [KeyPathComparator(\UnlinkedFile.path)]

    var body: some View {
        let files = (model.unlinked ?? []).sorted(using: order)
        Table(files, selection: $model.unlinkedID, sortOrder: $order) {
            TableColumn("ファイル", value: \.name) { f in Text(f.name).lineLimit(1).help(f.url.path) }.width(min: 140, ideal: 230)
            TableColumn("状態", value: \.kind.label) { f in
                HStack(spacing: 4) {
                    Text(f.kind.label).lineLimit(1)
                    if f.onlineOnly { Image(systemName: "icloud").foregroundStyle(.secondary).help("オンラインのみ") }
                }.help(f.record ?? "")
            }.width(min: 60, ideal: 100)
            TableColumn("場所", value: \.place.label) { f in Text(f.place.label + (f.folder.isEmpty ? "" : "/" + f.folder)).lineLimit(1) }.width(min: 60, ideal: 110)
            TableColumn("大きさ", value: \.size) { f in Text(f.size.formatted(.byteCount(style: .file))).monospacedDigit() }.width(min: 50, ideal: 65)
            TableColumn("変更日", value: \.modified) { f in Text(f.modified.formatted(.iso8601.year().month().day())).monospacedDigit() }.width(min: 40, ideal: 80)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let f = files.first(where: { ids.contains($0.id) }) {
                Button("外部アプリで開く") { NSWorkspace.shared.open(f.url) }
                Button("Finder に表示") { NSWorkspace.shared.activateFileViewerSelecting([f.url]) }
            }
        }
        .overlay {
            if model.unlinked == nil { ProgressView() } else if files.isEmpty { ContentUnavailableView("書誌に紐付かないファイルはありません", systemImage: "checkmark.circle") }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Text("\(files.count) 個、\(files.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file)))").font(.callout).foregroundStyle(.secondary)
                .padding(.vertical, 5).frame(maxWidth: .infinity).background(.bar)
        }
        .navigationTitle("書誌に紐付かないファイル")
    }
}

struct UnlinkedDetail: View {
    let file: UnlinkedFile?

    var body: some View {
        if let f = file {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(f.name).font(.headline).lineLimit(3).textSelection(.enabled)
                    Text(f.kind.label + (f.record.map { "：\($0)" } ?? "")).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                if f.onlineOnly { ContentUnavailableView("この Mac にはありません", systemImage: "icloud.and.arrow.down", description: Text("Dropbox のオンラインのみのファイルです")).frame(maxHeight: .infinity) }
                else if f.url.pathExtension.lowercased() == "pdf" { PDFPane(url: f.url, page: nil, patterns: []) }
                else { PreviewPane(url: f.url) }
            }
        } else { ContentUnavailableView("ファイルを選んでください", systemImage: "doc") }
    }
}
