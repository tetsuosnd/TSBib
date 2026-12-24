import Foundation
import PDFKit
import Vision

struct RecognizedPage: Codable, Sendable {
    var text: String?
    /// Second reading by a different recognizer, used only to widen the index.
    var alternative: String?
    var error: String?
}

/// Child side of OCR. Requests are "<0-based page>\t<path>".
final class PageRecognizer {
    private var open: (path: String, document: PDFDocument)?

    func answer(_ request: String) -> RecognizedPage {
        let parts = request.split(separator: "\t", maxSplits: 1).map(String.init)
        guard parts.count == 2, let page = Int(parts[0]) else { return .init(error: "bad request") }
        if open?.path != parts[1] {
            open = PDFDocument(url: URL(filePath: parts[1])).map { (parts[1], $0) }
        }
        guard let p = open?.document.page(at: page) else { return .init(error: "cannot open page") }
        guard let image = Self.render(p) else { return .init(error: "cannot render page") }
        do {
            let r = try recognizeInTurn(image)
            return .init(text: SearchText.fixOCR(SearchText.clean(r.0)),
                         alternative: SearchText.fixOCR(SearchText.clean(r.1)))
        }
        catch { return .init(error: "\(error)") }
    }

    /// Vision compiles its model on first use (tens of seconds), and does so again for new kinds of
    /// content. Compilations in several processes at once make each other fail, so the first
    /// recognition in a process and any retry run alone; everything else runs side by side.
    private func recognizeInTurn(_ image: CGImage) throws -> (String, String) {
        if warm {
            enter(LOCK_SH)
            defer { flock(lock, LOCK_UN) }
            if let texts = try? Self.recognizeTwice(image) { return texts }
        }
        enter(LOCK_EX)
        defer { flock(lock, LOCK_UN) }
        let texts = try Self.recognizeTwice(image)
        warm = true
        return texts
    }

    /// Everyone passes the gate one at a time. Without it, a process waiting to run alone would
    /// starve as long as the others keep overlapping.
    private func enter(_ mode: Int32) {
        flock(gate, LOCK_EX)
        flock(lock, mode)
        flock(gate, LOCK_UN)
    }

    private var warm = false
    private let lock = PageRecognizer.lockFile("tsbib-ocr.lock")
    private let gate = PageRecognizer.lockFile("tsbib-ocr-gate.lock")
    private static func lockFile(_ name: String) -> Int32 {
        Darwin.open(FileManager.default.temporaryDirectory.appending(path: name).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    }
    deinit { close(lock); close(gate) }

    private static func render(_ page: PDFPage) -> CGImage? {
        let b = page.bounds(for: .cropBox), sideways = page.rotation % 180 != 0
        let w = sideways ? b.height : b.width, h = sideways ? b.width : b.height
        guard w > 0, h > 0 else { return nil }
        let scale = min(200 / 72, 3000 / max(w, h))
        guard let c = CGContext(data: nil, width: max(1, Int(w * scale)), height: max(1, Int(h * scale)),
                                bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: c.width, height: c.height))
        c.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: c)
        return c.makeImage()
    }

    /// The two recognizers miss different characters: on Japanese pages with known text, indexing both
    /// found 92% of three-character sequences, against 89% and 85% alone.
    private static func recognizeTwice(_ image: CGImage) throws -> (String, String) {
        let main = try recognize(image)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ja-JP", "en-US"]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return (main, lines.joined(separator: "\n"))
    }

    private final class Box: @unchecked Sendable { var result: Result<String, Error>? }

    /// The older VNRecognizeTextRequest cannot read vertical Japanese; this one can.
    private static func recognize(_ image: CGImage) throws -> String {
        guard #available(macOS 26, *) else { throw TSBibError("文字認識には macOS 26 以降が必要です") }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                var request = RecognizeDocumentsRequest()
                request.textRecognitionOptions.recognitionLanguages =
                    [Locale.Language(identifier: "ja-JP"), Locale.Language(identifier: "en-US")]
                let found = try await request.perform(on: image)
                box.result = .success(found.map(\.document.text.transcript).joined(separator: "\n"))
            } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try box.result!.get()
    }
}

extension FullText {
    public struct OCRReport: Sendable {
        public var pages = 0, withText = 0
        /// Documents whose file is absent or online-only.
        public var unavailable: [String] = []
        public var failed: [(path: String, page: Int, reason: String)] = []
    }

    private struct PageJob: Sendable { var id: Int; var path: String }

    /// Recognizes every page that has (almost) no text and has not been recognized yet. Progress is
    /// saved page by page. A failure is never stored as "empty page": such pages are tried again.
    public func recognize(locate: @escaping @Sendable (String) -> URL, executable: URL, jobs: Int, retryDelay: TimeInterval = 5,
                          progress: (Int, Int) -> Void) throws -> OCRReport {
        var report = OCRReport()
        var work: [PageJob] = []
        let docs = try db.query("SELECT id, pages FROM docs WHERE status='ok' AND textPages<pages ORDER BY id") { ($0.int(0)!, $0.int(1)!) }
        for (doc, pages) in docs {
            let lo = doc << Self.pageBits, hi = lo + pages - 1
            let skip = Set(try db.query("""
                SELECT id FROM pageText WHERE id BETWEEN ? AND ? AND length(text)>=\(Self.minimumText)
                UNION SELECT id FROM ocr WHERE id BETWEEN ? AND ?
                """, [.int(lo), .int(hi), .int(lo), .int(hi)]) { $0.int(0)! })
            let todo = (lo...hi).filter { !skip.contains($0) }
            guard !todo.isEmpty else { continue }
            let paths = try db.query("SELECT path FROM files WHERE docID=? ORDER BY path", [.int(doc)]) { $0.text(0)! }.filter { !Documents.handles($0) }
            guard !paths.isEmpty else { continue }
            guard let path = paths.first(where: { p in
                var s = stat()
                return stat(locate(p).path, &s) == 0 && s.st_blocks > 0
            }) else { report.unavailable.append(paths.first ?? "?"); continue }
            work += todo.map { PageJob(id: $0, path: path) }
        }

        var done = 0
        try Self.parallelForEach(work, jobs: jobs, context: { Worker(executable: executable, mode: .ocr) }) { worker, job in
            var last = RecognizedPage()
            for attempt in 0..<3 {
                if attempt > 0 { Thread.sleep(forTimeInterval: retryDelay * Double(attempt)) }
                switch try worker.send("\(job.id & (1 << Self.pageBits - 1))\t\(locate(job.path).path)") {
                case .data(let d): last = try JSONDecoder().decode(RecognizedPage.self, from: d)
                case .crashed: last = .init(error: "crashed")
                case .timedOut: last = .init(error: "timed out")
                }
                if last.text != nil { break }
            }
            return last
        } consume: { job, page in
            if let text = page.text {
                try self.store(recognized: text, alternative: page.alternative ?? "", id: job.id)
                report.pages += 1
                if text.count >= Self.minimumText { report.withText += 1 }
            } else {
                report.failed.append((job.path, job.id & (1 << Self.pageBits - 1) + 1, page.error ?? "?"))
                if report.failed.count >= 50, report.pages == 0 {
                    throw TSBibError("文字認識が続けて失敗したので中止しました: \(page.error ?? "?")")
                }
            }
            done += 1
            progress(done, work.count)
        }
        return report
    }

    private func store(recognized text: String, alternative: String, id: Int) throws {
        try db.transaction {
            let old = try db.query("SELECT text FROM pageText WHERE id=?", [.int(id)]) { $0.text(0)! }.first ?? ""
            let better = text.count > old.count
            try db.prepare("INSERT INTO ocr VALUES (?,?,?)").run(
                .int(id), .int(better ? text.count : 0), .text(better ? alternative : ""))
            guard better else { return }
            try db.prepare("INSERT OR REPLACE INTO pageText VALUES (?,?)").run(.int(id), .text(text))
            try db.prepare("DELETE FROM pages WHERE rowid=?").run(.int(id))
            try db.prepare("INSERT INTO pages(rowid,text) VALUES (?,?)").run(.int(id), .text(SearchText.indexForm(text + "\n" + alternative)))
            try db.prepare("UPDATE docs SET chars=chars+?, textPages=textPages+? WHERE id=?").run(
                .int(text.count - old.count), .int(text.count >= Self.minimumText ? 1 : 0), .int(id >> Self.pageBits))
        }
    }
}
