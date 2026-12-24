import Foundation

/// Per-Mac settings (never shared): where the library and the attachment folders are.
public struct Config: Codable, Equatable, Sendable {
    public var library: String
    public var zoteroData: String
    public var roots: [String: String]
    /// Folder of the organized files; absent means `papers` next to the library.
    public var papers: String?
    /// Only one of the Macs sharing a library imports; absent means yes.
    public var importsFromZotero: Bool?
    public var canImport: Bool { importsFromZotero ?? true }
    /// The Mac that imports, or did until Zotero was given up. It also does the tidying only one may do.
    var isMain: Bool { canImport || !zoteroData.isEmpty }

    public init(library: String, zoteroData: String, roots: [String: String], papers: String? = nil, importsFromZotero: Bool? = nil) {
        self.library = library
        self.zoteroData = zoteroData
        self.roots = roots
        self.papers = papers
        self.importsFromZotero = importsFromZotero
    }

    var store: LibraryStore { LibraryStore(url: URL(filePath: library), papers: papers.map { URL(filePath: $0) }) }

    public static var supportDirectory: URL {
        // For trying things out on a copy of the data.
        if let other = ProcessInfo.processInfo.environment["TSBIB_SUPPORT"] { return URL(filePath: other) }
        return URL.applicationSupportDirectory.appending(path: "TSBib")
    }

    public static func load(from dir: URL) throws -> Config? {
        let file = dir.appending(path: "config.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(Config.self, from: Data(contentsOf: file))
    }

    public func save(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try LibraryStore.encode(self).write(to: dir.appending(path: "config.json"), options: .atomic)
    }

    /// Initial settings taken from the preferences of the Zotero installed on this Mac.
    public static func detect(supportDirectory: URL) throws -> Config {
        let home = URL.homeDirectory
        let profiles = home.appending(path: "Library/Application Support/Zotero/Profiles")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: profiles.path)) ?? []).sorted()
        let prefs = names.compactMap { try? String(contentsOf: profiles.appending(path: $0 + "/prefs.js"), encoding: .utf8) }
        guard prefs.count == 1 else {
            throw TSBibError("Zotero のプロファイルを1つに特定できません（\(prefs.count) 個）。config.json を手で作ってください。")
        }
        let data = pref("extensions.zotero.dataDir", in: prefs[0]) ?? home.appending(path: "Zotero").path
        var roots = [FileRoot.zoteroStorage: data + "/storage"]
        roots[FileRoot.papers] = pref("extensions.zotero.baseAttachmentPath", in: prefs[0])
        return Config(library: supportDirectory.appending(path: "library").path, zoteroData: data, roots: roots)
    }

    /// Prefs values are JavaScript string literals; for paths JSON decoding is equivalent.
    static func pref(_ name: String, in js: String) -> String? {
        for line in js.split(separator: "\n") {
            let head = "user_pref(\"\(name)\", "
            guard line.hasPrefix(head), line.hasSuffix(");") else { continue }
            let literal = line.dropFirst(head.count).dropLast(2)
            return try? JSONDecoder().decode(String.self, from: Data(literal.utf8))
        }
        return nil
    }
}
