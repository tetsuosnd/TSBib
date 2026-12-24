import SwiftUI
import TSBibCore

@main
enum Main {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        // The app is its own helper for PDF extraction and OCR.
        if Worker.serveIfRequested(arguments) { return }
        signal(SIGPIPE, SIG_IGN)
        if arguments.first == "--snapshot" { Snapshot.run(Array(arguments.dropFirst())); return }
        TSBibApp.main()
    }
}

struct TSBibApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("TSBib", id: "main") {
            MainView(model: model).frame(minWidth: 900, minHeight: 500).task { await model.open() }
                .onOpenURL { model.receive($0) }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.syncFromDisk() }
        }
        .defaultSize(width: 1400, height: 860)
        .commands {
            CommandGroup(after: .newItem) {
                Button("URL・DOI から登録…") { model.addingReferences = true }.keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.activity != nil)
                Button("ファイルから登録…") { model.chooseNew() }.keyboardShortcut("n").disabled(model.activity != nil)
                Button("ブラウザのボタンを設定…") { model.showBrowserSetup() }
                UpdateCommands(model: model).disabled(model.activity != nil)
                Divider()
                Button("一覧の BibTeX を書き出す…") { model.exportBibTeX() }.disabled(model.visible.isEmpty || model.showsDuplicates)
            }
            CommandGroup(after: .pasteboard) {
                Button("書誌を編集…") { model.editing = true }.keyboardShortcut("e").disabled(!model.canEdit)
                Button("INSPIRE の URL を指定…") { model.choosingInspire = true }.disabled(!model.canEdit)
                Button("TSBib での変更を元に戻す" + (model.undo.map { "：\($0.label)" } ?? "")) { model.performUndo() }
                    .keyboardShortcut("z", modifiers: [.command, .option]).disabled(model.undo == nil || model.activity != nil)
                Divider()
                Button("BibTeX をコピー") { model.copyBibTeX() }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(model.item == nil)
            }
            CommandMenu("移動") {
                Button("次の一致ページ") { model.step(1) }.keyboardShortcut("g").disabled(model.matches.isEmpty)
                Button("前の一致ページ") { model.step(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(model.matches.isEmpty)
                Divider()
                Button("書誌を表示") { model.pane = .info }.keyboardShortcut("1")
                Button("ファイルを表示") { model.pane = .pdf }.keyboardShortcut("2")
                Divider()
                Button("外部アプリで開く") { model.openExternally() }.keyboardShortcut("o").disabled(model.attachment == nil)
                Button("Finder に表示") { model.revealInFinder() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(model.attachment == nil)
            }
        }
        Settings { SettingsView(model: model) }
    }
}
