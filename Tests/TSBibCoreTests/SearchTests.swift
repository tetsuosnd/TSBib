import AppKit
import Foundation
import Testing
@testable import TSBibCore

final class SearchFixture {
    let dir: URL
    let index: Index
    let fullText: FullText
    var papers: URL { dir.appending(path: "papers") }
    var locate: @Sendable (String) -> URL { { [papers] in papers.appending(path: $0) } }
    /// The real `tsbib`, which doubles as the extraction worker.
    static let tool = Bundle(for: SearchFixture.self).bundleURL.deletingLastPathComponent().appending(path: "tsbib")

    init() throws {
        dir = FileManager.default.temporaryDirectory.appending(path: "tsbib-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appending(path: "papers"), withIntermediateDirectories: true)
        index = try Index(path: dir.appending(path: "index.sqlite"))
        fullText = try FullText(path: dir.appending(path: "fulltext.sqlite"))
    }
    deinit { try? FileManager.default.removeItem(at: dir) }

    func pdf(_ name: String, _ pages: [String]) throws {
        var box = CGRect(x: 0, y: 0, width: 600, height: 800)
        let c = try #require(CGContext(papers.appending(path: name) as CFURL, mediaBox: &box, nil))
        for p in pages {
            c.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            (p as NSString).draw(in: box.insetBy(dx: 40, dy: 40), withAttributes: [.font: NSFont(name: "Hiragino Sans", size: 12)!])
            c.endPDFPage()
        }
        c.closePDF()
    }

    @discardableResult
    func update(_ names: Set<String>, tool: URL = SearchFixture.tool) throws -> FullText.Report {
        try fullText.update(paths: names, locate: locate, executable: tool, jobs: 3) { _, _ in }
    }

    static func item(_ id: String, title: String, file: String? = nil, doi: String? = nil, author: String = "Yamada",
                     year: String = "2010", note: String? = nil) -> Item {
        Item(id: id, type: "journalArticle", fields: ["title": title].merging(doi.map { ["DOI": $0] } ?? [:]) { a, _ in a },
             sortDate: year + "-00-00", creators: [Creator(role: "author", first: "A", last: author)], tags: [], collections: [],
             attachments: file.map { [Attachment(id: "F" + id, kind: .file, contentType: "application/pdf", root: "papers",
                                                 path: $0, tags: [], annotations: [], dateAdded: "", dateModified: "")] } ?? [],
             notes: note.map { [Note(id: "N" + id, html: $0, tags: [], dateAdded: "", dateModified: "")] } ?? [],
             relations: [:], dateAdded: "", dateModified: "")
    }

    func search(_ s: String) throws -> [SearchHit] {
        let q = try Query(s), searcher = Searcher(index: index, fullText: fullText)
        return try searcher.search(q).map { try searcher.detail($0, query: q) }
    }
    func ids(_ s: String) throws -> Set<String> { Set(try search(s).map(\.itemID)) }
}

@Test func cleaning() {
    #expect(SearchText.clean("the ﬁrst renormal-\nization  group") == "the first renormalization group")
    #expect(SearchText.clean("対称 性\nの破れ と SU(5)") == "対称性の破れと SU(5)")
    #expect(SearchText.clean("ＳＵ（５） e+ -\nB") == "SU(5) e+ - B")
    #expect(SearchText.clean("Kaluza-\nKlein \n") == "Kaluza- Klein")
    #expect(SearchText.clean(" \n leading") == "leading")
    #expect(SearchText.indexForm("対称性SU").split(separator: " ") == ["対称", "称性", "性", "SU"])
}

@Test func queryParsing() throws {
    let q = try Query("対称性　\"mass insertion\" renorm* -lattice author:\"van Neerven\" title:GUT year:2010-")
    #expect(q.terms.map(\.text) == ["対称性", "mass insertion", "renorm", "lattice", "van Neerven", "GUT"])
    #expect(q.terms.map(\.prefix) == [false, false, true, false, false, false])
    #expect(q.terms.map(\.excluded) == [false, false, false, true, false, false])
    #expect(q.terms.map(\.scope) == [.anywhere, .anywhere, .anywhere, .anywhere, .author, .title])
    #expect(q.years == 2010...9999)
    for bad in ["", "  ", "-lattice", "()", "year:abc", "year:2015-2010", "year:"] {
        #expect(throws: TSBibError.self, "\(bad)") { try Query(bad) }
    }
}

@Test func findsJapaneseAndEnglish() throws {
    let f = try SearchFixture()
    try f.pdf("a.pdf", ["first page about something else entirely", "電弱対称性の自発的破れと重力アノマリーについて"])
    try f.pdf("b.pdf", ["Gauge anomalies cancel in SU(5) grand unification with leptogenesis"])
    try f.index.rebuild(items: [
        SearchFixture.item("A", title: "講義ノート", file: "a.pdf", author: "山田", year: "1999"),
        SearchFixture.item("B", title: "Grand unification", file: "b.pdf", author: "Müller"),
        SearchFixture.item("C", title: "No file", note: "<p>重力波の<b>検出</b>と sphaleron</p>"),
    ], collections: [])
    let r = try f.update(["a.pdf", "b.pdf"])
    #expect(r.extracted == 2 && r.failed.isEmpty)

    for q in ["対称", "対称性", "対称性の自発的破れ", "破れ", "電", "自発的 アノマリー", "山田 重力"] { #expect(try f.ids(q) == ["A"], "\(q)") }
    #expect(try f.ids("重力") == ["A", "C"])
    #expect(try f.ids("重力波の検出") == ["C"])    // markup inside a Japanese run is ignored
    #expect(try f.ids("重力波 検出") == ["C"])
    #expect(try f.ids("対性") == [])               // not contiguous in the text
    for q in ["anomaly", "SU(5)", "\"grand unification\"", "lepto*", "muller", "author:Müller leptogenesis", "title:unification"] {
        #expect(try f.ids(q) == ["B"], "\(q)")
    }
    #expect(try f.ids("\"unification grand\"") == [])
    #expect(try f.ids("title:leptogenesis") == [])
    #expect(try f.ids("重力 -sphaleron") == ["A"])
    #expect(try f.ids("重力 year:2000-") == ["C"])
    #expect(try f.ids("year:1999") == ["A"])

    let hit = try #require(try f.search("自発的").first)
    #expect(hit.page == 2 && hit.path == "a.pdf")
    #expect(hit.snippet?.contains("【自発的】") == true)
    #expect(try f.search("anomaly").first?.snippet?.contains("【anomal") == true)
}

@Test func sharesIdenticalFilesAndFoldsDuplicates() throws {
    let f = try SearchFixture()
    try f.pdf("a.pdf", ["neutrino oscillation"])
    try FileManager.default.copyItem(at: f.papers.appending(path: "a.pdf"), to: f.papers.appending(path: "b.pdf"))
    try f.index.rebuild(items: [
        SearchFixture.item("A", title: "One", file: "a.pdf"), SearchFixture.item("B", title: "Two", file: "b.pdf"),
        SearchFixture.item("C", title: "neutrino X", doi: "10.1/x"), SearchFixture.item("D", title: "neutrino X", doi: "10.1/X"),
    ], collections: [])
    let r = try f.update(["a.pdf", "b.pdf"])
    #expect(r.extracted == 1 && r.sharedContent == 1)
    let hits = try f.search("neutrino")
    #expect(hits.count == 2)
    #expect(hits.allSatisfy { $0.duplicates.count == 1 })
}

@Test func updateIsIncremental() throws {
    let f = try SearchFixture()
    try f.pdf("a.pdf", ["alpha"]); try f.pdf("b.pdf", ["beta"])
    try f.index.rebuild(items: [SearchFixture.item("A", title: "One", file: "a.pdf"),
                                SearchFixture.item("B", title: "Two", file: "b.pdf")], collections: [])
    try f.update(["a.pdf", "b.pdf"])
    #expect(try f.update(["a.pdf", "b.pdf"]).upToDate == 2)
    try f.pdf("a.pdf", ["gamma is now the text of this page"])
    let r = try f.update(["a.pdf"])
    #expect(r.extracted == 1 && r.removedDocuments == 2)
    #expect(try f.ids("alpha") == [] && f.ids("beta") == [] && f.ids("gamma") == ["A"])
    #expect(try f.fullText.db.scalar("SELECT count(*) FROM pageText") == 1)
}

@Test func badFilesAreReportedNotFatal() throws {
    let f = try SearchFixture()
    try Data("not a pdf".utf8).write(to: f.papers.appending(path: "broken.pdf"))
    try f.pdf("scan.pdf", ["", "", ""]); try f.pdf("ok.pdf", ["A page with a reasonable amount of ordinary text on it, fine."])
    let r = try f.update(["broken.pdf", "scan.pdf", "ok.pdf", "gone.pdf"])
    #expect(r.failed.map(\.path) == ["broken.pdf"] && r.failed[0].status == .unreadable)
    #expect(r.missing == ["gone.pdf"])
    #expect(try f.fullText.textless().map(\.path) == ["broken.pdf", "scan.pdf"])
}

@Test func workerSurvivesCrashAndHang() throws {
    let f = try SearchFixture()
    func script(_ body: String) throws -> URL {
        let u = f.dir.appending(path: UUID().uuidString)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: u)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
        return u
    }
    let crash = Worker(executable: try script("read x; kill -SEGV $$"), mode: .extract)
    for _ in 0..<2 { #expect(try crash.extract("x").status == .crashed) }
    let hang = Worker(executable: try script("read x; exec sleep 30"), mode: .extract, timeout: 0.3)
    #expect(try hang.extract("x").status == .timedOut)
}

@Test func ocrFixesLookAlikes() {
    #expect(SearchText.fixOCR("カ学変数とカ、エ学。人ロとニ次形式") == "力学変数とカ、工学。人口と二次形式")
    #expect(SearchText.fixOCR("カラー荷 エネルギー カイラル対称 重力カップリング") == "カラー荷 エネルギー カイラル対称 重力カップリング")
}

extension SearchFixture {
    /// A PDF whose pages are pictures of text, like a scan.
    func scan(_ name: String, _ pages: [(String, vertical: Bool)]) throws {
        let size = CGSize(width: 600, height: 800)
        var box = CGRect(origin: .zero, size: size)
        let pdf = try #require(CGContext(papers.appending(path: name) as CFURL, mediaBox: &box, nil))
        for (text, vertical) in pages {
            let c = try #require(CGContext(data: nil, width: 1800, height: 2400, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            c.setFillColor(gray: 1, alpha: 1)
            c.fill(CGRect(x: 0, y: 0, width: 1800, height: 2400))
            c.scaleBy(x: 3, y: 3)
            c.setFillColor(gray: 0, alpha: 1)
            let s = NSAttributedString(string: text, attributes: [
                .font: NSFont(name: "HiraMinProN-W3", size: 18)!, .verticalGlyphForm: vertical ? 1 : 0])
            let progression: CTFrameProgression = vertical ? .rightToLeft : .topToBottom
            let frame = CTFramesetterCreateFrame(
                CTFramesetterCreateWithAttributedString(s), CFRange(), CGPath(rect: box.insetBy(dx: 60, dy: 60), transform: nil),
                [kCTFrameProgressionAttributeName: progression.rawValue] as CFDictionary)
            CTFrameDraw(frame, c)
            pdf.beginPDFPage(nil)
            pdf.draw(try #require(c.makeImage()), in: box)
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }
}

@Test func ocrMakesScansSearchable() throws {
    let f = try SearchFixture()
    let vertical = "科学者はいつ登場したか。十七世紀に生起した科学革命によって、今日われわれが想像するような科学が直ちに成立したと考えるのは早計である。当時はまだ科学者という職業は存在していなかったのである。"
    try f.scan("s.pdf", [
        ("量子力学における対称性と保存則について述べる。系のハミルトニアンが並進に対して不変であるとき、運動量は保存する。", false),
        (vertical, true), ("", false),
        ("The renormalization group describes how couplings change with the energy scale.", false),
    ])
    try f.index.rebuild(items: [SearchFixture.item("S", title: "Scan", file: "s.pdf")], collections: [])
    try f.update(["s.pdf"])
    #expect(try f.ids("対称性") == [] && f.fullText.textless().count == 1)

    let r = try f.fullText.recognize(locate: f.locate, executable: SearchFixture.tool, jobs: 2) { _, _ in }
    #expect(r.pages == 4 && r.withText == 3 && r.failed.isEmpty, "\(r)")
    let texts = try f.fullText.db.query("SELECT text FROM pageText UNION ALL SELECT alternative FROM ocr") { $0.text(0)! }
    // 対称性 on page 1 is misread by the main recognizer and only found through the second one.
    for (q, page) in [("対称性", 1), ("職業 科学革命", 2), ("renormalization", 4)] {
        let hit = try #require(try f.search(q).first, "\(q): \(texts)")
        #expect(hit.page == page && hit.recognized)
    }
    #expect(try f.fullText.textless().isEmpty)
    #expect(try f.fullText.recognize(locate: f.locate, executable: SearchFixture.tool, jobs: 2) { _, _ in }.pages == 0)
    #expect(try f.update(["s.pdf"]).upToDate == 1)
}

@Test func failedRecognitionIsRetriedLaterNotRecordedAsEmpty() throws {
    let f = try SearchFixture()
    try f.pdf("s.pdf", [""])
    try f.update(["s.pdf"])
    let broken = f.dir.appending(path: "broken")
    try Data("#!/bin/sh\nwhile read x; do echo '{\"error\":\"busy\"}'; done\n".utf8).write(to: broken)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: broken.path)
    let r = try f.fullText.recognize(locate: f.locate, executable: broken, jobs: 1, retryDelay: 0) { _, _ in }
    #expect(r.failed.map(\.reason) == ["busy"] && r.pages == 0)
    #expect(try f.fullText.db.scalar("SELECT count(*) FROM ocr") == 0)
}
