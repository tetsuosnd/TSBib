import Foundation

/// Text normalisation shared by indexing and querying.
///
/// FTS5's word tokenizer cannot segment Japanese, and its trigram tokenizer cannot find
/// two-character words such as 対称. So Japanese runs are rewritten as overlapping bigrams
/// (対称性 -> "対称 称性 性"), and a Japanese query becomes a phrase of bigrams.
public enum SearchText {
    static func isCJK(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3005...0x3007, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF,
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: true
        default: false
        }
    }

    /// Readable text: NFKC (ligatures, full-width forms), words hyphenated across lines rejoined,
    /// whitespace collapsed, and spaces between Japanese characters removed.
    public static func clean(_ raw: String) -> String {
        let s = Array(raw.precomposedStringWithCompatibilityMapping.unicodeScalars)
        var out = String.UnicodeScalarView()
        var last: Unicode.Scalar?          // last scalar written
        var beforeLast: Unicode.Scalar?
        func isSpace(_ c: Unicode.Scalar) -> Bool { c.properties.isWhitespace || c.value < 0x20 || c.value == 0x7F }
        var i = 0
        while i < s.count {
            let c = s[i]
            if c.value == 0xAD { i += 1; continue }
            guard isSpace(c) else {
                out.append(c); beforeLast = last; last = c; i += 1
                continue
            }
            var newline = false
            while i < s.count, isSpace(s[i]) { newline = newline || s[i].properties.isPatternWhitespace && s[i] != " " && s[i] != "\t"; i += 1 }
            guard i < s.count else { break }
            guard let l = last else { continue }     // leading space
            let next = s[i]
            if isCJK(l), isCJK(next) { continue }
            if newline, l == "-" || l.value == 0x2010, let b = beforeLast,
               b.properties.isLowercase, next.properties.isLowercase {
                out.removeLast(); last = b; beforeLast = nil
                continue
            }
            out.append(" "); beforeLast = last; last = " "
        }
        return String(out)
    }

    /// Undoes the most damaging OCR confusion in Japanese: a kanji read as the look-alike katakana
    /// (カ学 for 力学). Only a katakana that stands alone next to a kanji is changed.
    static func fixOCR(_ clean: String) -> String {
        let lookAlike: [Unicode.Scalar: Unicode.Scalar] = ["カ": "力", "エ": "工", "ロ": "口", "ニ": "二"]
        func isKatakana(_ c: Unicode.Scalar) -> Bool { (0x30A1...0x30FF).contains(c.value) }
        func isKanji(_ c: Unicode.Scalar) -> Bool { (0x3400...0x4DBF).contains(c.value) || (0x4E00...0x9FFF).contains(c.value) }
        var s = Array(clean.unicodeScalars)
        for i in s.indices {
            guard let kanji = lookAlike[s[i]] else { continue }
            let around = [i > 0 ? s[i - 1] : nil, i + 1 < s.count ? s[i + 1] : nil].compactMap { $0 }
            if !around.contains(where: isKatakana), around.contains(where: isKanji) { s[i] = kanji }
        }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: s)
        return String(out)
    }

    /// Token stream handed to FTS5.
    static func indexForm(_ clean: String) -> String {
        var out = String.UnicodeScalarView()
        var run: [Unicode.Scalar] = []
        func flush() {
            guard !run.isEmpty else { return }
            for i in run.indices {
                out.append(" "); out.append(run[i])
                if i + 1 < run.count { out.append(run[i + 1]) }
            }
            out.append(" ")
            run.removeAll(keepingCapacity: true)
        }
        for c in clean.unicodeScalars {
            if isCJK(c) { run.append(c) } else { flush(); out.append(c) }
        }
        flush()
        return String(out)
    }

    /// FTS5 expression matching `term` as a phrase, or nil if it contains nothing searchable.
    static func matchExpression(_ term: String, prefix: Bool) -> String? {
        var parts: [(text: String, cjk: Bool)] = []
        for c in clean(term).unicodeScalars where c != "\"" {
            if let last = parts.last, last.cjk == isCJK(c) { parts[parts.count - 1].text.unicodeScalars.append(c) }
            else { parts.append((String(c), isCJK(c))) }
        }
        parts.removeAll { !$0.text.unicodeScalars.contains { $0.properties.isAlphabetic || $0.properties.numericType != nil } }
        guard !parts.isEmpty else { return nil }
        var words: [String] = []
        for (n, p) in parts.enumerated() {
            guard p.cjk else { words.append(p.text); continue }
            let chars = Array(p.text)
            // A run inside a phrase is indexed with its final single character; the last run of the
            // query may continue in the text, so that character must not be required there.
            words += chars.indices.dropLast().map { String(chars[$0...($0 + 1)]) }
            if n < parts.count - 1 { words.append(String(chars.last!)) }
            else if chars.count == 1 { words.append(p.text) }
        }
        let openEnded = prefix || (parts.last!.cjk && parts.last!.text.count == 1)
        return "\"" + words.joined(separator: " ") + "\"" + (openEnded ? " *" : "")
    }

    static func plainText(html: String) -> String {
        var s = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (e, c) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: e, with: c)
        }
        return s
    }

    /// Excerpt of `text` around the first occurrence of any of `needles` (plain query words).
    public static func snippet(_ text: String, needles: [String], radius: Int = 60) -> String {
        for needle in needles where !needle.isEmpty {
            // The index stems English words, so fall back to a shorter prefix (anomalies ~ anomaly).
            var n = needle
            while true {
                if let r = text.range(of: n, options: [.caseInsensitive, .diacriticInsensitive]) {
                    let a = text.index(r.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
                    let b = text.index(r.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
                    return (a > text.startIndex ? "…" : "") + text[a..<r.lowerBound] + "【" + text[r] + "】"
                        + text[r.upperBound..<b] + (b < text.endIndex ? "…" : "")
                }
                guard n.count > 4 else { break }
                n.removeLast()
            }
        }
        return String(text.prefix(radius * 2))
    }
}
