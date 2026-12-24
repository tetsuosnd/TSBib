import Foundation

public enum BibTeX {
    /// Entries of a .bib text by citation key.
    static func split(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for part in ("\n" + text).components(separatedBy: "\n@").dropFirst() {
            guard let open = part.firstIndex(of: "{"), let comma = part.firstIndex(of: ","), open < comma else { continue }
            out[part[part.index(after: open)..<comma].trimmingCharacters(in: .whitespaces)] =
                "@" + part.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    /// INSPIRE's entry if there is one, otherwise one made from the record.
    public static func entry(_ e: Entry) -> String { e.remote?.bibtex ?? make(e) }

    public static func key(_ e: Entry) -> String { e.remote?.bibtex != nil ? e.remote!.texkey! : madeKey(e.item) }

    /// One entry per citation key, sorted by key.
    public static func file(_ entries: [Entry]) -> String {
        var byKey: [String: String] = [:]
        for e in entries { byKey[key(e)] = byKey[key(e)] ?? entry(e) }
        return byKey.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n\n") + "\n"
    }

    /// In INSPIRE's style; the record id keeps it unique and stable.
    private static func madeKey(_ i: Item) -> String {
        let name = (i.creators.first?.last ?? "").folding(options: .diacriticInsensitive, locale: nil)
            .applyingTransform(.toLatin, reverse: false)?.folding(options: .diacriticInsensitive, locale: nil) ?? ""
        let ascii = name.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
        return "\(ascii.isEmpty ? "Anon" : String(String.UnicodeScalarView(ascii))):\(i.year.map(String.init) ?? "")\(i.id.lowercased().prefix(4))"
    }

    private static func make(_ e: Entry) -> String {
        let i = e.item, f = i.fields
        let type = ["journalArticle": "article", "preprint": "article", "book": "book", "bookSection": "incollection",
                    "conferencePaper": "inproceedings", "thesis": "phdthesis", "report": "techreport"][i.type] ?? "misc"
        func people(_ roles: [String]) -> String? {
            let p = i.creators.filter { roles.contains($0.role) }.map { c in
                c.first.map { "\(latex(c.last)), \(latex($0))" } ?? "{\(latex(c.last))}"
            }
            return p.isEmpty ? nil : p.joined(separator: " and ")
        }
        let venue = f["publicationTitle"] ?? f["proceedingsTitle"] ?? f["bookTitle"]
        let isArxivOnly = (venue ?? "").lowercased().contains("arxiv")
        var fields: [(String, String?)] = [
            ("author", people(["author", "presenter"])), ("editor", people(["editor"])),
            ("title", f["title"].map { "{" + latex(SearchText.plainTitle($0)) + "}" }),
            (type == "article" ? "journal" : "booktitle", ["book", "phdthesis", "techreport"].contains(type) || isArxivOnly ? nil : venue.map(latex)),
            ("series", f["series"].map(latex)), ("volume", f["volume"].map(latex)), ("number", f["issue"].map(latex)),
            ("pages", f["pages"].map { latex($0.replacingOccurrences(of: "–", with: "-")).replacingOccurrences(of: #"(?<=\w)-(?=\w)"#, with: "--", options: .regularExpression) }),
            (type == "phdthesis" ? "school" : type == "techreport" ? "institution" : "publisher",
             (f["publisher"] ?? f["university"] ?? f["institution"]).map(latex)),
            ("address", f["place"].map(latex)), ("isbn", f["ISBN"]), ("year", i.year.map(String.init)),
            ("doi", e.doi), ("eprint", e.arxivID), ("archivePrefix", e.arxivID == nil ? nil : "arXiv"),
        ]
        if e.doi == nil, e.arxivID == nil { fields.append(("url", f["url"])) }
        let body = fields.compactMap { k, v in v.flatMap { $0.isEmpty ? nil : "    \(k) = \"\($0)\"" } }.joined(separator: ",\n")
        return "@\(type){\(madeKey(i)),\n\(body)\n}"
    }

    /// Escapes for LaTeX. Text between dollar signs is taken to be LaTeX already.
    static func latex(_ s: String) -> String {
        let accents: [Unicode.Scalar: String] = [
            "\u{300}": "`", "\u{301}": "'", "\u{302}": "^", "\u{303}": "~", "\u{308}": "\"", "\u{304}": "=", "\u{307}": ".",
            "\u{306}": "u", "\u{30C}": "v", "\u{30B}": "H", "\u{327}": "c", "\u{328}": "k", "\u{30A}": "r", "\u{323}": "d"]
        let letters: [Character: String] = [
            "ß": "{\\ss}", "ø": "{\\o}", "Ø": "{\\O}", "æ": "{\\ae}", "Æ": "{\\AE}", "œ": "{\\oe}", "ł": "{\\l}", "Ł": "{\\L}",
            "ı": "{\\i}", "đ": "{\\dj}", "–": "--", "—": "---", "‘": "`", "’": "'", "“": "``", "”": "''", "…": "\\ldots{}",
            "&": "\\&", "%": "\\%", "#": "\\#", "_": "\\_", "\"": "''"]
        var out = "", math = false
        let balanced = s.count { $0 == "$" } % 2 == 0
        for c in s {
            if c == "$" { if balanced { math.toggle(); out += "$" } else { out += "\\$" }; continue }
            if math { out.append(c); continue }
            if let l = letters[c] { out += l; continue }
            let parts = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
            if parts.count == 2, parts[0].isASCII, let a = accents[parts[1]] {
                let base = parts[0] == "i" ? "\\i" : String(parts[0])
                out += a.first!.isLetter ? "{\\\(a){\(base)}}" : "{\\\(a)\(base)}"
            } else { out.append(c) }
        }
        return out
    }
}
