import Foundation
import TSBibCore

@main
struct TSBib {
    static let usage = """
        使い方: tsbib <コマンド> [--support-dir <フォルダ>]

          import [--allow-mass-removal]  Zotero から取り込み、索引を作り直す（Zotero 側は変更しない）
          import --stop | --resume       以後の取り込みを終了する・再開する
          reindex                        ライブラリのファイルから索引だけを作り直す
          status                         件数を表示する
          fulltext [--jobs <数>]         PDF の本文を全文索引に入れる（新しいもの・変わったものだけ）
          ocr [--jobs <数>]              文字情報の無いページを文字認識して索引に入れる（PDF は変更しない）
          textless                       本文を検索できない PDF（スキャン等）を一覧にする
          search <検索語…> [--limit <数>] 書誌・メモ・PDF 本文を検索する
              例: tsbib search 対称性の破れ / tsbib search '"mass insertion" author:Hall year:1980-1990'
              語を並べると「すべて含む」、"…" は語句、-語 は除外、語* は前方一致
          lookup [--refresh]             DOI・arXiv 番号から INSPIRE の情報を取得する（未取得のものだけ。
                                         --refresh で、出版情報の無い arXiv 論文を問い合わせ直す）
          update <文献の id>             1件の書誌を INSPIRE の最新の内容にする
          update <文献の id> <URL> [--discard-edits] [--force]
                                         書誌を、INSPIRE の URL・番号で指定した論文のもので上書きする。編集した項目は
                                         残す（--discard-edits で上書き）。別の文献として登録済みなら止める（--force で続ける）
          update <文献の id> --release   指定をやめて、DOI・arXiv 番号で決める
          inspire [--undo]               INSPIRE にある文献の書誌を INSPIRE の内容にする（--undo で元の書誌に戻す）
          identical [--undo]             同じ文献の中で完全に同一のファイルを1つだけ表示する（ファイルは消さない）
          errata [--apply | --undo]      正誤表の文献を、元の論文の文献にまとめる（指定なしなら一覧だけ）
          organize [--undo]              ファイルを「出版年/著者-題名」に整理する（Zotero の PDF は写しを作る）
          duplicates [--list]            重複の候補を数える（整理は画面で行う）
          bibtex <検索語…>               検索に一致した文献の BibTeX を出力する
          add <ファイル…> [--force]      ファイルを新しい文献として登録する（ライブラリに複製する）。
                                         全く同じファイルがすでにあれば登録しない（--force で登録する）
          fetch <URL・番号・DOI…> [--no-pdf]
                                         INSPIRE・arXiv・DOI の情報で文献を登録し、取得できれば PDF も付ける
          pdf <文献の id>                登録済みの文献の PDF を arXiv・出版社から取得する
          move-library <フォルダ>        ライブラリを移す（Dropbox で共有するとき。元は予備として残る）
          export-fulltext <ファイル>     全文索引の写しを作る（もう1台の Mac へ渡すため）
          setup <親フォルダ> [--papers <フォルダ>] [--fulltext <ファイル>]
                                         この Mac で、共有のライブラリを使えるようにする。library・papers と、あれば
                                         setup/fulltext.sqlite（全文索引の写し）を親フォルダから使う。--papers は Zotero の PDF
          audit [--list]                 添付の記録と実ファイルを突き合わせる（--list で全件表示）
          purge [<文献の id…> | --all] [--apply]
                                         「削除した文献」を、papers などのファイルごと完全に削除する（指定なしは一覧、
                                         --apply なしは内容の確認だけ）。macOS のゴミ箱へ移し、TSBib からは戻せない
          unlinked [--place zotero|papers|library] [--kind unknown|removed|deleted] [--trash [--download] | --undo]
                                         どの書誌にも紐付かないファイルの一覧（unknown 記録なし、removed 文献から外した、
                                         deleted 削除した文献のもの）。--trash で、一覧のファイルをまとめてゴミ箱へ移す
                                         （オンラインのみのものは残す。--download を付けると、手元に取ってから移す）。
                                         --undo で、最後に移したものを元の場所に戻す
        """

    static func main() async {
        if Worker.serveIfRequested(Array(CommandLine.arguments.dropFirst())) { return }
        signal(SIGPIPE, SIG_IGN)
        do { try await run(Array(CommandLine.arguments.dropFirst())) }
        catch {
            FileHandle.standardError.write(Data("エラー: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run(_ arguments: [String]) async throws {
        var args = arguments
        var support = Config.supportDirectory
        if let i = args.firstIndex(of: "--support-dir") {
            guard i + 1 < args.count else { throw TSBibError("--support-dir にフォルダを指定してください") }
            support = URL(filePath: args[i + 1])
            args.removeSubrange(i...(i + 1))
        }
        guard let command = args.first, !["help", "-h", "--help"].contains(command) else { print(usage); return }
        func number(_ name: String, default value: Int) throws -> Int {
            guard let i = args.firstIndex(of: name) else { return value }
            guard i + 1 < args.count, let n = Int(args[i + 1]), n > 0 else { throw TSBibError("\(name) に正の整数を指定してください") }
            args.removeSubrange(i...(i + 1))
            return n
        }
        func path(_ name: String) throws -> URL? {
            guard let i = args.firstIndex(of: name) else { return nil }
            guard i + 1 < args.count else { throw TSBibError("\(name) に場所を指定してください") }
            defer { args.removeSubrange(i...(i + 1)) }
            return URL(filePath: args[i + 1])
        }
        if command == "setup" {
            let fullText = try path("--fulltext"), papers = try path("--papers")
            guard args.count == 2 else { throw TSBibError("ライブラリの場所を1つ指定してください\n\(usage)") }
            let l = try Library.setUp(support: support, library: URL(filePath: args[1]), papers: papers, fullText: fullText)
            print("設定しました。文献 \(try l.reindex().count) 件")
            return
        }
        let limit = command == "search" ? try number("--limit", default: 20) : 0
        let jobs = ["fulltext", "ocr", "add", "fetch", "pdf"].contains(command)
            ? try number("--jobs", default: command == "ocr" ? Library.defaultOCRJobs : Library.defaultJobs) : 0
        func choice<T: RawRepresentable & CaseIterable>(_ name: String, _: T.Type) throws -> T? where T.RawValue == String {
            guard command == "unlinked", let i = args.firstIndex(of: name) else { return nil }
            guard i + 1 < args.count, let v = T(rawValue: args[i + 1]) else { throw TSBibError("\(name) には \(T.allCases.map(\.rawValue).joined(separator: "・")) のどれかを指定してください") }
            args.removeSubrange(i...(i + 1))
            return v
        }
        let place = try choice("--place", UnlinkedFile.Place.self), kind = try choice("--kind", UnlinkedFile.Kind.self)
        var wantsPDF = true
        if command == "fetch", let i = args.firstIndex(of: "--no-pdf") { wantsPDF = false; args.remove(at: i) }
        var force = false
        if command == "add", let i = args.firstIndex(of: "--force") { force = true; args.remove(at: i) }
        let takesWords = ["search", "bibtex", "fetch", "pdf", "update", "purge"].contains(command)
        let takesPaths = ["add", "move-library", "export-fulltext"].contains(command)
        let rest = args.dropFirst(), isOption = { (s: String) in ["update", "purge"].contains(command) && s.hasPrefix("--") }
        let words = takesWords ? rest.filter { !isOption($0) }.joined(separator: " ") : ""
        let options = takesPaths ? [] : Set(takesWords ? rest.filter(isOption) : Array(rest))
        let allowed: [String: Set<String>] = [
            "import": ["--allow-mass-removal", "--stop", "--resume"], "reindex": [], "status": [], "audit": ["--list"], "unlinked": ["--trash", "--download", "--undo"],
            "fulltext": [], "textless": [], "ocr": [], "search": [],
            "lookup": ["--refresh"], "inspire": ["--undo"], "identical": ["--undo"], "organize": ["--undo"], "errata": ["--apply", "--undo"], "duplicates": ["--list"], "bibtex": [],
            "purge": ["--all", "--apply"], "add": [], "fetch": [], "pdf": [], "update": ["--discard-edits", "--force", "--release"], "move-library": [], "export-fulltext": [],
        ]
        guard let known = allowed[command] else { throw TSBibError("不明なコマンド: \(command)\n\(usage)") }
        if let bad = options.subtracting(known).first { throw TSBibError("不明な指定: \(bad)\n\(usage)") }

        let isNew = try Config.load(from: support) == nil
        let library = try Library(support: support, create: command == "import" && options.isDisjoint(with: ["--stop", "--resume"]))
        if isNew { print("設定を作成: \(support.appending(path: "config.json").path)") }
        let executable = Bundle.main.executableURL!

        if !["import", "reindex"].contains(command) { try library.refreshIndexIfNeeded() }

        let targets = takesPaths ? args.dropFirst().map { URL(filePath: $0) } : []
        if takesPaths, targets.isEmpty || (command != "add" && targets.count > 1) { throw TSBibError("場所の指定が正しくありません\n\(usage)") }

        switch command {
        case "add":
            let existing = force ? [:] : try library.existingFiles(like: targets)
            for t in targets {
                if let same = existing[t] {
                    print("同じファイルがあるため登録しません: \(t.lastPathComponent)" + same.map { "\n  \($0.description) [\($0.recordID)]" }.joined())
                } else { print("登録: \(t.lastPathComponent) [\(try library.register(t))]") }
            }
            guard existing.count < Set(targets).count else { return }
            _ = try library.reindex()
            try showFullText(library.updateFullText(executable: executable, jobs: jobs) { _, _ in }, library.fullText())
        case "fetch":
            let (refs, unknown) = Reference.parse(words)
            for u in unknown { print("読み取れません: \(u)") }
            let r = try await library.add(refs, pdf: wantsPDF)
            for (label, ids) in [("登録", r.added), ("登録済み", r.existing)] {
                for id in ids {
                    let e = try library.entry(id)
                    print("\(label): \(e.item.title ?? "-") [\(id)]" + e.item.attachments.filter { $0.label != nil }.map { "\n  \($0.label!): \($0.fileName)" }.joined())
                }
            }
            for p in r.problems { print("登録できません: \(p)") }
            for f in r.identical { print("同じ PDF が別の文献にもあります: \(f.description) [\(f.recordID)]") }
            if wantsPDF, !r.added.isEmpty { try showFullText(library.updateFullText(executable: executable, jobs: jobs) { _, _ in }, library.fullText()) }
        case "pdf":
            let r = try await library.fetchPDFs(for: words)
            for a in r.added { print("取得: \(a.label ?? "") \(a.fileName)") }
            for f in r.identical { print("同じ PDF が別の文献にもあります: \(f.description) [\(f.recordID)]") }
            if !r.present.isEmpty { print("既にあります: \(r.present.joined(separator: "・"))") }
            if !r.refused.isEmpty { print("取得できません: \(r.refused.joined(separator: "・"))\(r.page.map { "（\($0)）" } ?? "")") }
            _ = try library.reindex()
            if !r.added.isEmpty { try showFullText(library.updateFullText(executable: executable, jobs: jobs) { _, _ in }, library.fullText()) }
        case "move-library":
            let r = try library.move(to: targets[0])
            print("移しました: \(r.library.store.url.path)（\(r.files) ファイル、すべて照合済み）\n予備: \(r.backup.path)")
            print("索引: \(try r.library.reindex().count) 件")
        case "export-fulltext":
            try library.exportFullText(to: targets[0])
            print("写しを作りました: \(targets[0].path)")
        case "lookup":
            let r = try await library.lookUp(refresh: options.contains("--refresh")) { done, total in
                if done % 400 == 0 || done == total { print("  \(done)/\(total)"); fflush(stdout) }
            }
            print("問い合わせ: \(r.asked) 件（INSPIRE にあり \(r.found)、短縮 DOI の解決 \(r.resolved)、新しく出版情報が付いた \(r.published)）")
            if !r.unresolved.isEmpty { print("解決できない短縮 DOI: \(Set(r.unresolved).sorted().joined(separator: " "))") }
        case "update" where options.contains("--release"):
            guard try library.entry(words).chosen != nil else { throw TSBibError("INSPIRE の論文は指定されていません") }
            try library.releaseInspire(words)
            _ = try library.reindex()
            print("指定をやめました。tsbib update \(words) で、DOI・arXiv 番号から取り直せます")
        case "update" where words.contains(" "):
            let parts = words.split(separator: " ", maxSplits: 1).map(String.init)
            guard let r = Library.inspireReference(parts[1]) else { throw TSBibError("INSPIRE の URL か番号を1つ指定してください: \(parts[1])") }
            let choice = try await library.inspireChoice(r, for: parts[0]), keep = !options.contains("--discard-edits")
            print("INSPIRE \(choice.recid)  \(choice.title)")
            if let o = choice.other {
                print("別の文献として登録済みです: \(o.id)  \(o.title)")
                if !options.contains("--force") { throw TSBibError("書誌は変えていません（--force で続けます）") }
            }
            for c in choice.changes(keepingEdits: keep) { print("  \(c.label): \(c.old.prefix(100)) → \(c.new.prefix(100))") }
            if keep, !choice.edits.isEmpty { print("  編集したまま残す項目: \(choice.edits.joined(separator: "・"))") }
            try library.apply(choice, keepingEdits: keep)
            _ = try library.reindex()
            print("上書きしました")
        case "update":
            switch try await library.updateFromInspire(words) {
            case .noIdentifier: print("DOI も arXiv 番号もありません")
            case .notFound: print("INSPIRE に見つかりません")
            case .updated(let c): print(c.isEmpty ? "最新の内容です" : "更新しました: \(c.joined(separator: "・"))")
            }
        case "inspire" where options.contains("--undo"):
            print("元の書誌に戻しました: \(try library.dropInspire()) 件")
        case "inspire":
            let r = try await library.adoptInspire { done, total in
                if done % 1000 == 0 || done == total { print("  \(done)/\(total)"); fflush(stdout) }
            }
            print("INSPIRE の書誌にしました: \(r.applied) 件（正誤表などでそのまま \(r.errata.count)・応答に無い \(r.missing.count)）")
        case "identical" where options.contains("--undo"):
            print("表示に戻しました: \(try library.showIdenticalFiles()) ファイル")
        case "identical":
            let r = try library.hideIdenticalFiles()
            print("隠しました: \(r.hidden) ファイル（文献 \(r.records) 件）" + (r.skipped > 0 ? "\n手元に無く調べていない: \(r.skipped)" : ""))
        case "errata":
            guard options.count < 2 else { throw TSBibError("--apply と --undo は同時に使えません") }
            if options.contains("--undo") {
                print("元に戻しました: \(try library.separateErrata()) 件の記録")
            } else {
                let apply = options.contains("--apply")
                let groups = apply ? try await library.joinErrata() : try library.errata()
                for g in groups {
                    print("\(g.title) [\(g.primary)]")
                    if g.describesPaper { print("  書誌を元の論文のものにする" + (g.hasPaperFile ? "" : "（論文の PDF は無い）")) }
                    if g.primaryChanged { print("  代表を正誤表から元の論文に替える") }
                    for j in g.joined { print("  まとめる: \(j.title) [\(j.id)]") }
                    for f in g.files { print("  正誤表: \(f)") }
                }
                print("\(apply ? "まとめました" : "まとめられるもの"): \(groups.count) 組")
                guard apply, !groups.isEmpty else { return }
            }
            _ = try library.hideIdenticalFiles()
            let r = try library.organizeFiles()
            print("ファイルの整理: 写した \(r.copied)・名前を変えた \(r.renamed)")
            _ = try library.updateFullText(executable: executable) { _, _ in }
        case "organize" where options.contains("--undo"):
            print("Zotero のファイルに戻しました: \(try library.forgetOrganizedCopies()) ファイル（写しは残っています）")
        case "organize":
            let r = try library.organizeFiles()
            print("写した: \(r.copied)・名前を変えた: \(r.renamed)・そのまま: \(r.unchanged)・手元に無い: \(r.missing)・題名なし: \(r.unnamed)")
        case "duplicates":
            let groups = try Searcher(index: library.index(), fullText: library.fullText()).duplicates(distinct: library.distinctPairs())
            for (label, some) in [("確実", groups.filter(\.certain)), ("要確認", groups.filter { !$0.certain })] {
                print("\(label): \(some.count) 組（余分な記録 \(some.reduce(0) { $0 + $1.ids.count - 1 }) 件）")
                if options.contains("--list") {
                    for g in some { print("  \(g.title) \(g.ids) \(g.evidence.map(\.label).joined(separator: "・"))") }
                }
            }
        case "bibtex":
            let hits = try Searcher(index: library.index(), fullText: library.fullText()).search(Query(words))
            print(BibTeX.file(try hits.map { try library.entry($0.itemID) }), terminator: "")
        case "import" where !options.isDisjoint(with: ["--stop", "--resume"]):
            guard options.count == 1 else { throw TSBibError("--stop と --resume は単独で指定してください") }
            try library.setImporting(options.contains("--resume"))
            print(options.contains("--resume") ? "取り込みを再開できるようにしました" : "Zotero からの取り込みを終了しました")
        case "import":
            let r = try library.importFromZotero(allowMassRemoval: options.contains("--allow-mass-removal"))
            show("文献", r.items)
            show("コレクション", r.collections)
            for (k, n) in r.skipped.sorted(by: { $0.key < $1.key }) { print("対象外（\(k)）: \(n)") }
            for w in r.warnings { print("注意: \(w)") }
            showStray(r.strayFiles)
        case "reindex":
            let r = try library.reindex()
            showStray(r.strayFiles)
            print("索引: \(r.count) 件")
        case "status":
            try status(library.index().db)
        case "fulltext":
            let r = try library.updateFullText(executable: executable, jobs: jobs) { done, total in
                if done % 200 == 0 || done == total { print("  \(done)/\(total)"); fflush(stdout) }
            }
            try showFullText(r, library.fullText())
        case "ocr":
            let r = try library.recognize(executable: executable, jobs: jobs) {
                if $0 % 500 == 0 || $0 == $1 { print("  \($0)/\($1) ページ"); fflush(stdout) }
            }
            print("文字認識: \(r.pages) ページ（文字あり \(r.withText)）")
            for p in r.unavailable { print("読めないため見送り: \(p)") }
            if !r.failed.isEmpty { print("失敗: \(r.failed.count) ページ（次回の ocr で再試行）") }
            for f in r.failed.prefix(10) { print("  \(f.path) p.\(f.page): \(f.reason)") }
        case "textless":
            let list = try library.fullText().textless()
            for t in list { print("\(t.textPages)/\(t.pages) ページ\(t.status == "ok" ? "" : "（\(t.status)）")  \(t.path)") }
            print("計 \(list.count) 件")
        case "search":
            try search(words, Searcher(index: library.index(), fullText: library.fullText()), limit: limit)
        case "purge":
            let ids = words.split(separator: " ").map(String.init), all = options.contains("--all")
            guard !(all && !ids.isEmpty) else { throw TSBibError("id と --all は同時に指定できません") }
            guard all || !ids.isEmpty else {
                guard options.isEmpty else { throw TSBibError("削除する文献の id か --all を指定してください") }
                let some = try library.store.deletedRecords()
                for r in some { print("\(r.id)  \(r.title)") }
                print("削除した文献: \(some.count) 件")
                return
            }
            let plan = try library.purgePlan(all ? nil : ids)
            for r in plan.records { print("文献: \(r.id)  \(r.title)" + (r.merged.isEmpty ? "" : "（まとめた記録 \(r.merged.count) 件を含む）")) }
            for f in plan.files { print("ファイル: \(f.url.path)") }
            for k in plan.kept { print("残すファイル（\(k.reason)）: \(k.name)") }
            for s in plan.skipped { print("飛ばす文献（\(s.reason)）: \(s.id)  \(s.title)") }
            print("文献 \(plan.records.count) 件、ファイル \(plan.files.count) 個（\(plan.size.formatted(.byteCount(style: .file)))）")
            guard !plan.records.isEmpty else { return }
            guard options.contains("--apply") else { print("まだ何も変えていません。--apply を付けると完全に削除します"); return }
            _ = try library.purge(plan)
            _ = try library.reindex()
            print("完全に削除しました。ゴミ箱を空にするまでは、Finder のゴミ箱に残っています")
        case "unlinked":
            if options.contains("--undo") {
                guard options.count == 1, place == nil, kind == nil else { throw TSBibError("--undo は単独で指定してください") }
                let r = try library.putBackUnlinked()
                print("元の場所に戻しました: \(r.back) 個")
                if !r.lost.isEmpty { throw Library.notPutBack(r.lost) }
                return
            }
            func wanted(_ f: UnlinkedFile) -> Bool { (place == nil || f.place == place) && (kind == nil || f.kind == kind) }
            if options.contains("--trash") {
                let r = try library.trashUnlinked(downloading: options.contains("--download"), wanted)
                for f in r.moved { print("ゴミ箱へ: \(f.from)") }
                for (f, why) in r.kept { print("残しました（\(why)）: \(f.url.path)") }
                print("ゴミ箱へ移しました: \(r.moved.count) 個、残しました: \(r.kept.count) 個")
                if !r.moved.isEmpty { print("戻すには: tsbib unlinked --undo") }
                return
            }
            guard options.isEmpty else { throw TSBibError("--download は --trash と一緒に指定してください") }
            let files = try library.unlinkedFiles().filter(wanted)
            for f in files { print("[\(f.place.rawValue)/\(f.kind.rawValue)] \(f.path)" + (f.onlineOnly ? "（オンラインのみ）" : "") + (f.record.map { "  ← \($0)" } ?? "")) }
            func size(_ some: [UnlinkedFile]) -> String { "\(some.count) 個、\(some.reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file)))" }
            for p in UnlinkedFile.Place.allCases {
                for k in UnlinkedFile.Kind.allCases {
                    let some = files.filter { $0.place == p && $0.kind == k }
                    if !some.isEmpty { print("\(p.label)・\(k.label): \(size(some))") }
                }
            }
            print("合計: \(size(files))")
        default:
            try audit(library.store, library.config, list: options.contains("--list"))
        }
    }

    static func showStray(_ files: [String]) {
        for f in files { print("注意: 名前と中身が合わないファイルを無視: \(f)") }
    }

    static func show(_ label: String, _ c: LibraryStore.Changes) {
        print("\(label): \(c.total) 件（追加 \(c.added)・更新 \(c.updated)・変更なし \(c.unchanged)・除去 \(c.removed)）")
    }

    static func showFullText(_ r: FullText.Report, _ fullText: FullText) throws {
        print("PDF: \(r.total) 件（新たに抽出 \(r.extracted)・同一内容で共用 \(r.sharedContent)・変更なし \(r.upToDate)）")
        if r.removedDocuments > 0 { print("索引から除去: \(r.removedDocuments)") }
        for (label, list) in [("ファイルが無い", r.missing), ("Dropbox のオンラインのみ（未索引）", r.onlineOnly)] where !list.isEmpty {
            print("\(label): \(list.count)")
        }
        for f in r.failed { print("読めない（\(f.status.rawValue)）: \(f.path)") }
        print("本文を検索できない PDF: \(try fullText.textless().count)（tsbib textless で一覧）")
    }

    static func search(_ words: String, _ searcher: Searcher, limit: Int) throws {
        let query = try Query(words)
        let hits = try searcher.search(query)
        print("\(hits.count) 件" + (hits.count > limit ? "（上位 \(limit) 件を表示）" : ""))
        for h in try hits.prefix(limit).map({ try searcher.detail($0, query: query) }) {
            let authors = h.authors.count > 3 ? h.authors[0] + " ほか" : h.authors.joined(separator: ", ")
            print("\n\(h.title)\n  \(authors) (\(h.year.map(String.init) ?? "年不明")) [\(h.itemID)]"
                + (h.duplicates.isEmpty ? "" : " 重複 \(h.duplicates.count) 件"))
            if let page = h.page { print("  p.\(page)\(h.recognized ? "（OCR）" : ""): \(h.snippet ?? "")") }
            if let path = h.path { print("  \(path)") }
        }
    }

    static func status(_ db: SQLiteDB) throws {
        for (label, sql) in [
            ("文献", "SELECT count(*) FROM items"),
            ("添付", "SELECT count(*) FROM attachments"),
            ("メモ", "SELECT count(*) FROM notes"),
            ("コレクション", "SELECT count(*) FROM collections"),
            ("DOI あり", "SELECT count(*) FROM items WHERE doi IS NOT NULL"),
            ("arXiv 番号あり", "SELECT count(*) FROM items WHERE arxiv IS NOT NULL"),
            ("同じ DOI の組", "SELECT count(*) FROM (SELECT 1 FROM items WHERE doi IS NOT NULL GROUP BY doi HAVING count(*)>1)"),
            ("同じ arXiv 番号の組", "SELECT count(*) FROM (SELECT 1 FROM items WHERE arxiv IS NOT NULL GROUP BY arxiv HAVING count(*)>1)"),
        ] { print("\(label): \(try db.scalar(sql))") }
    }

    static func audit(_ store: LibraryStore, _ config: Config, list: Bool) throws {
        let a = try Audit(items: store.loadEntries().entries.map { e in
            var i = e.item
            i.attachments += e.removedFiles
            return i
        },
                          roots: config.roots.mapValues { URL(filePath: $0) }.merging([FileRoot.added: store.filesURL, FileRoot.organized: store.organizedURL]) { $1 })
        func section(_ label: String, _ lines: [String]) {
            print("\(label): \(lines.count)")
            if list { for l in lines { print("  \(l)") } }
        }
        func text(_ r: Audit.Reference) -> String { "[\(r.itemID)] \(r.path)" }
        print("調べた添付ファイル: \(a.checked)")
        section("ファイルが無い", a.missing.map(text))
        section("大文字・小文字だけ違う", a.caseMismatch.map(text))
        section("置き場所が未設定", a.unresolvable.map(text))
        section("どの文献にも紐付かないファイル", a.orphans)
        section("複数の文献で共用", a.shared.keys.sorted())
        section("Dropbox のオンラインのみ", a.onlineOnly)
    }
}
