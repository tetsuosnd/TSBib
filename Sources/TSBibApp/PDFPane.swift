import PDFKit
import SwiftUI
import TSBibCore

struct PDFPane: NSViewRepresentable {
    var url: URL
    var page: Int?
    var patterns: [NSRegularExpression]

    final class Coordinator { var url: URL?; var target: String? }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        return v
    }

    func updateNSView(_ v: PDFView, context: Context) {
        let c = context.coordinator
        if c.url != url {
            c.url = url; c.target = nil
            v.document = PDFDocument(url: url)
            v.autoScales = true
        }
        let target = "\(page ?? 0) \(patterns.map(\.pattern))"
        guard c.target != target else { return }
        c.target = target
        v.highlightedSelections = nil
        guard let page, let doc = v.document, let p = doc.page(at: page - 1) else { return }
        let found = Self.selections(on: p, patterns)
        v.highlightedSelections = found
        // After layout, or a freshly set document ignores the jump.
        DispatchQueue.main.async {
            // Show the page from its top; scroll further only if the first match is still out of view.
            v.go(to: p)
            if let first = found.first {
                v.setCurrentSelection(first, animate: false)
                v.scrollSelectionToVisible(nil)
                v.clearSelection()
            }
        }
    }

    static func selections(on page: PDFPage, _ patterns: [NSRegularExpression]) -> [PDFSelection] {
        guard let text = page.string else { return [] }
        return patterns.flatMap { $0.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)) }
            .sorted { $0.range.location < $1.range.location }
            .compactMap {
                let s = page.selection(for: $0.range)
                s?.color = .systemYellow
                return s
            }
    }
}
