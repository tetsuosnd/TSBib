import AppKit
import SwiftUI
import TSBibCore

extension Folder {
    var label: String {
        switch self {
        case .library: "書誌データ"
        case .papers: "ファイルの実体"
        case .zotero: "Zotero の PDF"
        }
    }
    var explanation: String {
        switch self {
        case .library: "文献の記録、メモ、タグなど"
        case .papers: "出版年ごとに整理した PDF やスライド"
        case .zotero: "Zotero が使っていた元のファイル。無くてもかまいません"
        }
    }
}

/// What is asked before folders are moved.
struct FolderQuestion: Sendable {
    var plans: [MovePlan]
    var leavesDropbox: Bool

    static func isShared(_ u: URL) -> Bool { u.path.hasPrefix(URL.homeDirectory.path + "/Library/CloudStorage/") || u.path.hasPrefix(URL.homeDirectory.path + "/Library/Mobile Documents/") }

    var message: String {
        var lines = plans.map { "\($0.folder.label)：\($0.files) 個（\($0.size.formatted(.byteCount(style: .file)))）\n→ \(SettingsView.short($0.to))" }
        lines.append("写してから中身を比べ、すべて同じだったときだけ切り替えます。" + (plans.contains { $0.folder == .papers } ? "元のファイルは残るので、確認後に消してください。" : ""))
        lines.append("始める前に、もう1台の Mac の TSBib を閉じてください。")
        if leavesDropbox { lines.append("⚠️ 移す先は Dropbox などの同期フォルダの外です。2台で共有できなくなります。") }
        return lines.joined(separator: "\n\n")
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel

    nonisolated static func short(_ u: URL) -> String { (u.path as NSString).abbreviatingWithTildeInPath }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("「library」と「papers」の入ったフォルダを1つ選ぶと、下の書誌データとファイルがまとめて決まります。新しい Mac では、フォルダを同期してからこれだけを行ってください。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("親フォルダを選ぶ…") { model.chooseParent() }
                        Button("両方をまとめて移す…") { model.chooseTarget([.library, .papers]) }.disabled(model.library == nil)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("新しい Mac へ移る前に、全文索引の写しも同じフォルダに置いておくと、本文の読み取りと文字認識のやり直しが要りません。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("全文索引の写しを置く") { model.shareText() }.disabled(model.library == nil)
                        Text(model.sharedTextDate.map { "前回：" + $0.formatted(date: .numeric, time: .shortened) } ?? "まだありません").font(.callout).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("まとめて設定・新しい Mac への移行") }
            Section {
                ForEach(Folder.allCases, id: \.self) { row($0) }
            } header: { Text("フォルダ") } footer: { footer }
        }
        .formStyle(.grouped)
        .disabled(!model.canChangeFolders)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let a = model.activity {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(a).font(.callout) }.padding(8).frame(maxWidth: .infinity).background(.bar)
            }
        }
        .frame(width: 620, height: 620)
        .onAppear { model.countAbsent() }
        .alert("フォルダを移しますか？", isPresented: Binding { model.folderQuestion != nil } set: { if !$0 { model.folderQuestion = nil } }, presenting: model.folderQuestion) { q in
            Button("移す") { model.move(q) }
            Button("やめる", role: .cancel) {}
        } message: { Text($0.message) }
        .alert("フォルダの設定", isPresented: Binding { model.folderMessage != nil } set: { if !$0 { model.folderMessage = nil } }) { Button("OK") {} } message: { Text(model.folderMessage ?? "") }
    }

    private func row(_ f: Folder) -> some View {
        let url = model.config.flatMap { f.url(in: $0) }, there = url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(f.label).font(.headline)
                Text(f.explanation).font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                if let url { Text(Self.short(url)).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(url.path) }
                else { Text("未設定").foregroundStyle(.secondary) }
                if url != nil, !there { Label("見つかりません", systemImage: "exclamationmark.triangle").foregroundStyle(f == .zotero ? Color.secondary : .orange).font(.callout) }
            }
            HStack {
                if f != .zotero { Button("移す…") { model.chooseTarget([f]) }.disabled(!there) }
                Button("すでにあるフォルダを使う…") { model.chooseExisting(f) }.disabled(model.config == nil)
                Button("Finder に表示") { if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }.disabled(!there)
            }.controlSize(.small)
        }.padding(.vertical, 2)
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("場所の設定は Mac ごとです。移したら、もう1台でも新しい場所を選んでください。")
            if let a = model.absent, a.missing + a.onlineOnly > 0 {
                Text("この Mac に無いファイル：" + [a.missing > 0 ? "見つからない \(a.missing) 個" : nil, a.onlineOnly > 0 ? "オンラインのみ \(a.onlineOnly) 個" : nil].compactMap { $0 }.joined(separator: "、"))
            }
        }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown while there is no library: on a new Mac, or when its folder is gone.
struct WelcomeView: View {
    @Bindable var model: AppModel
    /// Empty on a new Mac.
    let problem: String

    var body: some View {
        ContentUnavailableView {
            Label(problem.isEmpty ? "TSBib へようこそ" : "ライブラリを開けません", systemImage: problem.isEmpty ? "books.vertical" : "exclamationmark.triangle")
        } description: {
            if !problem.isEmpty { Text(problem) }
            Text("Dropbox の同期が終わってから、「library」と「papers」の入ったフォルダ（TSBib）を選んでください。")
        } actions: {
            Button("親フォルダを選ぶ…") { model.chooseParent() }.buttonStyle(.borderedProminent).disabled(model.activity != nil)
            SettingsLink { Text("設定を開く") }
            if let a = model.activity { HStack { ProgressView().controlSize(.small); Text(a).font(.callout) } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
        .alert("フォルダの設定", isPresented: Binding { model.openProblem != nil && model.folderMessage != nil } set: { if !$0 { model.folderMessage = nil } }) { Button("OK") {} } message: { Text(model.folderMessage ?? "") }
    }
}
