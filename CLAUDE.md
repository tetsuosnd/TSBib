# TSBib

手持ちの論文 PDF・スライドを管理する Mac アプリ。2台の Mac で使う（`docs/SECOND-MAC.md`）。Zotero を段階的に置き換える。個人用。リポは公開を前提にする。

## 構造

| 場所 | 内容 |
|---|---|
| `Sources/TSBibCore/` | コマンドと画面の共通部分。入口は `Library`。`Model`（レコード）、`LibraryStore`（JSON ファイル＝正本）、`ZoteroImporter`、`Index`（SQLite 索引）、`Audit`（実ファイルとの突き合わせ）、`Config`（Mac ごとの設定）、`Folders`（置き場所の移動と切り替え）、`SearchText`（日英の正規化）、`TextExtractor`・`FullText`（PDF 本文の抽出と索引）、`OCR`（スキャンの文字認識）、`Worker`（抽出・認識の子プロセス）、`Search`（検索式と検索）、`Browse`（一覧と強調）、`Layers`（編集・取得情報の層と重ね合わせ）、`Duplicates`（重複の検出）、`Editing`（書誌の編集）、`Files`（ファイルの追加と種類）、`Identical`（取り込むファイルがすでにあるか）、`Trash`（実体のファイルごとの削除）、`Purge`（削除した文献の完全な削除）、`Unlinked`（書誌に紐付かないファイル）、`Curation`（コレクション・タグ・メモ・文献の削除）、`Organize`（出版年/著者-題名への整理）、`Registration`（新規登録）、`Documents`（スライド等の文字）、`Sharing`（2台での共有）、`Names`（著者名の表記）、`Lookup`（doi.org・INSPIRE）、`Inspire`（INSPIRE の書誌の重ね合わせ）、`InspireChoice`（INSPIRE の論文を指定して書誌を上書き）、`Errata`（正誤表を元の論文にまとめる）、`References`（URL・DOI からの登録と PDF の取得）、`BibTeX`、`BrowserButton`（ブラウザのブックマークからの登録） |
| `Sources/TSBibApp/` | 画面（SwiftUI）。`AppModel` が状態、`Service` が DB の読み出し、`Snapshot` が確認用の画像書き出し |
| `Sources/tsbib/` | コマンド `tsbib` |
| `App/`・`Makefile` | アプリの組み立て（Xcode が必要）。アイコンは `App/icon.swift` で描き、`AppIcon.icns` を置く |
| `Tests/TSBibCoreTests/` | 合成した Zotero DB を使うテスト |
| `docs/FORMAT.md` | ライブラリのファイル形式（正本） |
| `DESIGN.md` | 設計判断 |
| `SESSION.md`・`handovers/` | 現在の状態と次の作業、引き継ぎ。**非公開のリポ（`../TSBib-private`）へのリンクで、ここでは git の対象外。** 更新したら、そちらで commit・push する |

実データはリポの外：`~/Library/Application Support/TSBib/`（`config.json`・`index.sqlite`・`fulltext.sqlite`）と `~/Library/CloudStorage/Dropbox/TSBib/library`（正本）。整理した PDF は `~/Library/CloudStorage/Dropbox/TSBib/papers`（場所は設定画面で変えられる。以下は既定）、Zotero の PDF は `~/Library/CloudStorage/Dropbox/zotero`。

## ビルドと実行

```bash
make test      # 全テスト（初回は OCR のモデル準備で数十秒かかる）
make app       # .build/TSBib.app を作る
make share     # 2台目の Mac に渡す一式を Dropbox に置く
make install   # ~/Applications へ入れる
.build/TSBib.app/Contents/MacOS/TSBib --snapshot out.png --search 対称性 --select 0   # 画面を出さずに画像で確認
swift run -c release tsbib import --resume   # Zotero からの取り込みは終了済み。再開するときだけ使う
swift run -c release tsbib fulltext # 取り込みの後、増えた PDF を索引に入れる
swift run -c release tsbib ocr      # 文字情報の無いページを文字認識する
swift run -c release tsbib search 対称性の破れ
swift run -c release tsbib fetch https://arxiv.org/abs/1207.7214   # 書誌と PDF を取って登録する（--no-pdf で書誌だけ）
swift run -c release tsbib lookup   # DOI・arXiv 番号から INSPIRE の情報を取る（未取得分だけ）
swift run -c release tsbib update <id>   # 1件の書誌と BibTeX を INSPIRE の最新の内容にする
swift run -c release tsbib update <id> <INSPIRE の URL>   # 指定した論文の書誌で上書きする（--discard-edits で編集した項目も。--release で指定をやめる）
swift run -c release tsbib inspire  # INSPIRE にある全文献の書誌を取り直す（--undo で元の書誌へ）
swift run -c release tsbib identical # 同一ファイルを1つだけ表示する（--undo で戻す）
swift run -c release tsbib errata    # 正誤表の文献を元の論文にまとめる（指定なしは一覧だけ。--apply で実行、--undo で戻す）
swift run -c release tsbib organize  # ファイルを papers/<出版年>/<著者>-<題名> に整理する（--undo で Zotero のファイルに戻す）
swift run -c release tsbib duplicates --list
swift run -c release tsbib purge     # 削除した文献の一覧（id か --all で内容の確認、--apply で完全に削除）
swift run -c release tsbib unlinked  # どの書誌にも紐付かないファイルの一覧（--place・--kind で絞る。--trash でまとめてゴミ箱へ、--undo で戻す）
swift run -c release tsbib bibtex author:weinberg year:1987
```

## 守ること

- 試すときは実データの複製を作り、環境変数 `TSBIB_SUPPORT` でその設定フォルダを指す
- 更新処理（取り込み・全文索引・OCR）は `update.lock` で同時に1つだけ。書き込みは必ず `Library` を通す
- Zotero の片付けが済むまで、Zotero のデータと Dropbox の PDF には**書き込まない**。PDF の移動・改名は ZotMoov に任せる
- `zotero/` 層を書くのは取り込みだけ（2026-12-23 に終了し、以後は変わらない）。例外は「削除した文献」の完全な削除（`Purge`）で、その記録だけをゴミ箱へ移す。TSBib での編集は `local/` 層へ
- 実データの題名・メモ・文献の id や、Mac の名前をテストやリポ、commit の説明文に入れない
