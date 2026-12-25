# ライブラリ形式 v1

```
library/
  manifest.json                {"format": "tsbib-library", "version": 1}
  zotero/items/<id>.json       Zotero から取り込んだ文献（取り込みだけが書く）
  zotero/collections/<id>.json
  zotero/removed/              Zotero から消えたレコードの退避先
  local/items/<id>.json        TSBib での編集（ユーザーの判断だけを書く。取り込みは触らない）
  local/new/<UUID>.json        TSBib で登録した文献（`zotero/items` と同じ形）
  local/purged/<id>.json       完全に削除した、Zotero 由来の文献の id。取り込みで戻さないために残す
  local/removed/               削除した、TSBib で登録した文献の退避先
  conflicts/                   2台の変更が衝突したとき、選ばなかった方
  files/<添付の id>/<名前>     TSBib で追加したファイル（複製）
  files-removed/               文献から削除した、TSBib で追加したファイルの退避先
  remote/items/<id>.json       doi.org と INSPIRE から得た情報（消しても `tsbib lookup` で取り直せる）
```

- 文字コードは UTF-8。キーは辞書順、整形あり。同じ内容なら常に同じバイト列になる
- ファイル名は必ず `<id>.json`。中の `id` と合わないファイル（Dropbox の競合コピー等）は読まずに報告する
- 値の無い項目は省略する。日時は Zotero の表記（UTC、`YYYY-MM-DD hh:mm:ss`）
- 項目の一覧は `Sources/TSBibCore/Model.swift` の `Item` / `Collection` が正本

## 層の重ね方

表示する文献 = `zotero/` の記録 ＋ まとめた記録で空欄を補ったもの ＋ `local/` の `fields`・`type`・`creators` で上書きしたもの。ファイルは `zotero/` の添付に `local/` の `files` を加える。

| `local/` の項目 | 意味 |
|---|---|
| `mergedInto` | この記録は、指した id の文献の一部として表示する。指す先が無い・循環しているときは無視し、単独で表示する |
| `distinctFrom` | 重複ではないと判断した相手の id（双方のファイルに書く） |
| `fields` / `type` / `creators` | Zotero の値に代えて使う値。空文字は「値なし」。`fields.arXiv` は TSBib だけの項目で、ほかの欄から読み取る番号より優先する |
| `files` | TSBib で追加した添付。`root` は `organized`（`path` は `papers/` の中の `<出版年>/<名前>`）。古いものは `files`（`path` は `<添付の id>/<名前>`） |
| `labels` | 添付の id → 種類（「雑誌版」「arXiv 版」「補足資料」など、自由な文字列）。その添付を持つ記録の側に書く |
| `removedFiles` | TSBib で削除した、Zotero 由来の添付の id。表示と検索から外すだけで、PDF は残る（「ゴミ箱へ」を選んだときは `papers/` の写しが無くなる） |
| `identicalTo` | 添付の id → 中身が完全に同じ添付の id。両方が同じ文献にある間だけ、前者を表示しない |
| `organized` | Zotero 由来の添付の id → `papers/` に作った写しの場所（`<出版年>/<名前>`）。表示にはこちらを使い、まだ届いていなければ元のファイルを使う |
| `ownData` | true なら、INSPIRE の書誌を使わず元の書誌を表示する |
| `inspire` | ユーザーが指定した INSPIRE の論文の番号。あれば、DOI・arXiv 番号ではなくこれで問い合わせる |
| `describesPaper` | true なら、正誤表の記録に、元の論文の書誌（INSPIRE）を使う |
| `collectionChanges` | コレクションの id → 入れる（true）・外す（false）。元の記録と違うものだけを書く |
| `tagChanges` | タグ → 付ける（true）・外す（false）。同上 |
| `notes` | TSBib で追加したメモと、元と同じ id で置き換えるメモ。そのメモを持つ記録の側に書く |
| `removedNotes` | 削除した、Zotero 由来のメモの id |
| `deleted` | true なら、まとめた記録も含めて表示しない。データは残る。ファイルも、「ファイルごと削除」でなければ残る |
| `mainFile` | 最初に開く添付の id |

`local/collections/<id>.json` は、TSBib で作った・変えたコレクション。Zotero のものと同じ id なら置き換える。`deleted` が true なら、中のコレクションも含めて表示しない。

編集が1つも無くなった記録は、`local/` のファイルごと消す。`remote/` の `record` は、元の書誌の上に重ねて表示する INSPIRE の書誌（`type`・`fields`・`creators`）。`query` は問い合わせに使った番号で、
書誌の番号が変わると問い合わせ直す。INSPIRE に無かった場合も `recid` の無い記録を残す。論文を指定した記録では `query` が `inspire <番号>` になる。`record.whole` が true なら、元の書誌の項目は使わず `record` だけを表示する。

## 補足

| 項目 | 意味 |
|---|---|
| `fields` | Zotero のフィールド名と値。`date` は入力された表記のみ |
| `sortDate` | `YYYY-MM-DD`。不明な月日は `00` |
| `attachments[].root` | 置き場所の名前。`organized` はライブラリの隣の `papers/`、`files` はライブラリの中。ほかは `papers`（Dropbox/zotero）か `zotero-storage`。実際のフォルダは Mac ごとの `config.json` で決める |
| `relations["dc:replaces"]` | Zotero で過去に統合された旧レコードの id |

互換性の無い変更をするときは `LibraryStore.formatVersion` を上げる。
