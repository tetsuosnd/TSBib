import Foundation

/// Slides and word-processor files. Their text comes from the Spotlight importers that macOS
/// itself uses; it has no page numbers.
public enum Documents {
    static let extensions: Set<String> = ["key", "pptx", "ppt", "pages", "docx", "doc"]
    public static func handles(_ path: String) -> Bool { extensions.contains((path as NSString).pathExtension.lowercased()) }

    static func read(_ path: String) -> ExtractedText {
        let p = Process(), out = Pipe()
        p.executableURL = URL(filePath: "/usr/bin/mdimport")
        p.arguments = ["-t", "-d3", path]
        p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil, let data = try? out.fileHandleForReading.readToEnd() else { return .init(status: .unreadable, pages: []) }
        p.waitUntilExit()
        guard let text = textContent(inDump: String(decoding: data, as: UTF8.self)) else { return .init(status: .unreadable, pages: []) }
        return .init(status: .ok, pages: [SearchText.clean(text)])
    }

    /// The value of kMDItemTextContent in mdimport's old-style property list output. A file that was
    /// read but holds no text gives "".
    static func textContent(inDump s: String) -> String? {
        let pattern = try! NSRegularExpression(pattern: #"kMDItemTextContent"?\s*=\s*("(?:[^"\\]++|\\.)*+"|[^;\n]*);"#, options: .dotMatchesLineSeparators)
        guard let m = pattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else {
            return s.contains("kMDItemContentType") ? "" : nil
        }
        return (try? PropertyListSerialization.propertyList(from: Data(s[r].utf8), format: nil)) as? String
    }
}
