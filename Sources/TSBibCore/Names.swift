import Foundation

/// How names are written: family name first in Japanese (進藤 哲央), given name first otherwise
/// (Steven Weinberg). The stored values are not changed.
extension Creator {
    private static func has(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
    /// Kanji, hiragana or hangul: names whose family name comes first.
    private static func isEastAsian(_ s: String) -> Bool { has(s, #"[々\u3041-\u309F\u3400-\u9FFF\uF900-\uFAFF\uAC00-\uD7AF]"#) }
    private static func isKatakana(_ s: String) -> Bool { has(s, #"[ァ-ヺー]"#) }

    /// Family and given name; also splits single-field names of the form "Hertz, Heinrich".
    private var parts: (last: String, first: String?) {
        if let first, !first.isEmpty { return (last, first) }
        let p = last.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return p.count == 2 && p.allSatisfy { !$0.isEmpty } ? (p[0], p[1]) : (last, nil)
    }

    /// Full name.
    public var displayName: String {
        let (last, first) = parts
        guard let first else { return last }
        if Self.isEastAsian(last + first) { return last + " " + first }
        if Self.isKatakana(last), Self.isKatakana(first) {
            // Library catalogues deliver these as one name cut in two, in reading order: "ディラッ" + "ク",
            // "クラウス" + "グルーペン".
            return last + (first.count == 1 ? "" : "・") + first
        }
        return first + (Self.isKatakana(last) ? "・" : " ") + last
    }

    /// Family name for lists; the whole name where it cannot be told apart.
    public var shortName: String {
        let (last, first) = parts
        guard let first, Self.isKatakana(last), Self.isKatakana(first), !Self.isEastAsian(last + first) else { return last }
        return displayName
    }

    /// Every way the name may be typed in a search.
    var searchForms: String {
        let stored = [first, last].compactMap { $0 }.joined(separator: " ")
        let shown = displayName
        return Self.isEastAsian(shown) || Self.isKatakana(shown)
            ? [stored, shown, shown.replacingOccurrences(of: " ", with: "")].joined(separator: " / ") : stored
    }
}
