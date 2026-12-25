import AppKit
import PDFKit
import SwiftUI
import TSBibCore

/// Development aid: renders the window to a PNG without showing anything on screen.
/// TSBibApp --snapshot out.png [--search text] [--select n|id] [--pane info|pdf] [--collection name]
@MainActor
enum Snapshot {
    static func run(_ args: [String]) {
        func value(_ name: String) -> String? {
            args.firstIndex(of: name).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let model = AppModel()
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1400, height: 860),
                              styleMask: [.titled, .fullSizeContentView, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: MainView(model: model).background(Color(nsColor: .windowBackgroundColor)))
        Task {
            await model.open()
            if let name = value("--collection") { model.collection = model.tree.first { $0.name == name }?.id }
            if let v = value("--view") { model.collection = "*" + v }      // duplicates | publications
            if let text = value("--search") { model.searchText = text }
            try? await Task.sleep(for: .seconds(2))
            if let g = value("--group").flatMap(Int.init) { model.groupID = model.groups[g].id }
            if let s = value("--select") { model.selection = Int(s).map { model.visible[$0].id } ?? s }
            try? await Task.sleep(for: .seconds(2))
            // What the browser's bookmark does; changes the library.
            if let u = value("--open").flatMap(URL.init(string:)) {
                model.receive(u)
                repeat { try? await Task.sleep(for: .seconds(1)) } while model.activity != nil
                try? await Task.sleep(for: .seconds(1))
            }
            // Files as if dropped: on the list, or with --attach on the selected record. Changes the
            // library unless it asks first; --answer takes them all then.
            if let some = value("--files") {
                let urls = some.split(separator: ":").map { URL(filePath: String($0)) }
                @MainActor func settle() async { repeat { try? await Task.sleep(for: .milliseconds(500)) } while model.activity != nil }
                if args.contains("--attach") { model.addFiles(urls) } else { model.register(urls) }
                await settle()
                if let q = model.identical {
                    print("asks: \(q.message)\n  others \(q.others.count) allowed \(q.allowed.count) elsewhere \(q.elsewhere.map(\.recordID))")
                    if args.contains("--answer") { model.identical = nil; model.takeIn(q.allowed, for: q.record); await settle() }
                }
            }
            // Deletes the selection, or with --file n that file of it, once --answer is given; then undoes it.
            if args.contains("--trash") {
                @MainActor func settle() async { repeat { try? await Task.sleep(for: .milliseconds(500)) } while model.activity != nil }
                let file = value("--file").flatMap(Int.init).flatMap { n in model.item.map { model.pdfs(of: $0)[n] } }
                model.askToTrash(model.selected, file: file)
                await settle()
                if let q = model.trashing {
                    print("asks: \(q.title)\n\(q.message)")
                    model.trashing = nil
                    if args.contains("--answer") { model.trash(q); await settle(); print("rows \(model.rows.count) alert \(model.alert ?? "-")") }
                    if args.contains("--undo") { model.performUndo(); await settle() }
                }
            }
            // Asks about erasing all deleted records, or one; --answer does it, --undo takes it back.
            if let id = value("--purge") {
                @MainActor func settle() async { repeat { try? await Task.sleep(for: .milliseconds(500)) } while model.activity != nil; try? await Task.sleep(for: .seconds(2)) }
                model.askToPurge(id == "all" ? nil : [id]); await settle()
                if let p = model.purging {
                    print("asks: \(p.question)\n\(p.message)")
                    model.purging = nil
                    if args.contains("--answer") { model.purge(p); await settle(); print("deleted \(model.deleted.count) rows \(model.rows.count) alert \(model.alert ?? "-")") }
                    if args.contains("--undo") { model.performUndo(); await settle(); print("undone: deleted \(model.deleted.count)") }
                }
            }
            if let n = value("--unlinked").flatMap(Int.init), let f = model.unlinked { model.unlinkedID = f[n].id }
            // Changes the settings: --use-parent folder, --use library|papers|zotero:folder, --move library|papers|both:folder.
            @MainActor func wait() async { repeat { try? await Task.sleep(for: .milliseconds(300)) } while model.activity != nil; if let m = model.folderMessage { print("folders: \(m)") }; model.folderMessage = nil }
            if let f = value("--use-parent") { model.use(parent: URL(filePath: f)); await wait(); print("after: \(model.alert ?? "-")") }
            @MainActor func pair(_ name: String) -> (String, URL)? { value(name).map { $0.split(separator: ":", maxSplits: 1).map(String.init) }.map { ($0[0], URL(filePath: $0[1])) } }
            if let (f, u) = pair("--use") { model.use(Folder(rawValue: f)!, at: u); await wait() }
            if let (f, u) = pair("--move") {
                model.askToMove(f == "both" ? [.library, .papers] : [Folder(rawValue: f)!], into: u); await wait()
                if let q = model.folderQuestion { print("asks: \(q.message)"); model.folderQuestion = nil; model.move(q); await wait() }
            }
            if args.contains("--share-text") { model.shareText(); await wait() }
            if args.contains("--settings") {
                model.countAbsent()
                window.setContentSize(NSSize(width: 620, height: 620))
                window.contentView = NSHostingView(rootView: SettingsView(model: model).background(Color(nsColor: .windowBackgroundColor)))
                try? await Task.sleep(for: .seconds(1))
            }
            if let p = value("--pane") { model.pane = p == "pdf" ? .pdf : .info }
            for _ in 0..<(value("--next").flatMap(Int.init) ?? 0) { model.step(1) }
            try? await Task.sleep(for: .seconds(2))
            if let text = value("--add") {
                window.contentView = NSHostingView(rootView: AddView(submit: { _, _ in }, text: text).background(Color(nsColor: .windowBackgroundColor)))
                try? await Task.sleep(for: .seconds(1))
            }
            // Asks INSPIRE for the paper and shows the sheet; --answer stores it, --undo takes it back.
            if let u = value("--inspire"), let r = Library.inspireReference(u), let e = model.entry {
                do {
                    let c = try await model.inspireFinder(e.item.id)(r)
                    print("changes \(c.changes(keepingEdits: false).map(\.label)) edits \(c.edits) other \(c.other?.id ?? "-")")
                    if args.contains("--answer") {
                        model.apply(c, keepingEdits: false); await wait(); try? await Task.sleep(for: .seconds(2)); print("now \(model.entry?.remote?.recid ?? 0) chosen \(model.entry?.chosen ?? 0)")
                        if args.contains("--undo") { model.performUndo(); await wait(); try? await Task.sleep(for: .seconds(2)); print("undone \(model.entry?.remote?.recid ?? 0)") }
                    } else {
                        window.setContentSize(NSSize(width: 720, height: 560))
                        window.contentView = NSHostingView(rootView: InspireSheet(entry: e, find: model.inspireFinder(e.item.id), apply: { _, _ in }, text: u, choice: c).background(Color(nsColor: .windowBackgroundColor)))
                    }
                } catch { print("\(error)") }
                try? await Task.sleep(for: .seconds(1))
            }
            if args.contains("--edit"), let e = model.entry {
                window.contentView = NSHostingView(rootView: EditView(entry: e) { _, _ in }.background(Color(nsColor: .windowBackgroundColor)))
                try? await Task.sleep(for: .seconds(1))
            }
            print("visible \(model.visible.count) matches \(model.matches.count) page \(model.currentMatch?.page ?? 0) alert \(model.alert ?? "-")")
            let v = window.contentView!
            // PDFView draws its pages asynchronously and stays blank here, so report its state and
            // render the current page separately.
            if let pdf = find(PDFView.self, in: v), let page = pdf.currentPage {
                let marks = pdf.highlightedSelections ?? []
                print("pdf page \(page.label ?? "?") index \((pdf.document?.index(for: page) ?? -1) + 1) of \(pdf.document?.pageCount ?? 0) highlights \(marks.compactMap(\.string))")
                let box = page.bounds(for: .cropBox)
                let image = NSImage(size: box.size, flipped: false) { _ in
                    guard let c = NSGraphicsContext.current?.cgContext else { return false }
                    c.setFillColor(.white); c.fill(box)
                    page.draw(with: .cropBox, to: c)
                    c.setBlendMode(.multiply); c.setFillColor(NSColor.systemYellow.cgColor)
                    for m in marks { c.fill(m.bounds(for: page)) }
                    return true
                }
                if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(filePath: args[0] + ".page.png"))
                }
            }
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])!.write(to: URL(filePath: args[0]))
            exit(0)
        }
        app.run()
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }
}
