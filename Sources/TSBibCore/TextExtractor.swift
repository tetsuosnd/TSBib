import Foundation
import PDFKit

public struct ExtractedText: Codable, Sendable {
    public enum Status: String, Codable, Sendable { case ok, unreadable, locked, crashed, timedOut }
    public var status: Status
    public var pages: [String]

    static func read(_ path: String) -> ExtractedText {
        if Documents.handles(path) { return Documents.read(path) }
        guard let doc = PDFDocument(url: URL(filePath: path)) else { return .init(status: .unreadable, pages: []) }
        guard !doc.isLocked else { return .init(status: .locked, pages: []) }
        let pages = (0..<doc.pageCount).map { i in
            autoreleasepool { SearchText.clean(doc.page(at: i)?.string ?? "") }
        }
        return .init(status: .ok, pages: pages)
    }
}

extension Worker {
    public func extract(_ path: String) throws -> ExtractedText {
        switch try send(path) {
        case .data(let d): try JSONDecoder().decode(ExtractedText.self, from: d)
        case .crashed: .init(status: .crashed, pages: [])
        case .timedOut: .init(status: .timedOut, pages: [])
        }
    }
}
