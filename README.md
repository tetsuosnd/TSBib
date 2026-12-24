# TSBib

<img src="docs/icon.png" width="96" alt="TSBib のアイコン">

手持ちの論文 PDF・スライドを管理する macOS アプリ。書誌の整理、PDF の本文まで含めた検索、INSPIRE・arXiv からの登録、BibTeX の出力を1つで行う。Zotero から移るために、個人用に作った。画面と文書は日本語。

## できること

- **検索**：書誌・メモ・PDF とスライドの本文をまとめて検索する。日本語にも対応し、PDF は一致したページを開く
- **文字認識**：スキャンした PDF の文字を読み取って検索できるようにする（PDF は変更しない）
- **登録**：INSPIRE・arXiv の URL、DOI、手元のファイルから登録する。公開されている PDF は自動で取得する。ブラウザのブックマークからも登録できる
- **書誌**：INSPIRE の内容に合わせて更新し、画面で編集する。論文が違っていれば、INSPIRE の URL を指定して上書きできる。1つの文献に複数のファイル、タグ、コレクション、メモを付けられる
- **BibTeX**：INSPIRE のものをそのまま使うので、引用キーも INSPIRE と同じになる
- **整理**：ファイルを `<出版年>/<著者>-<題名>` に整理する。重複した文献や正誤表を1つにまとめる
- **共有**：Dropbox を通して、複数の Mac で同じライブラリを使う

## 必要なもの

- macOS 15 以降、Apple シリコンの Mac（縦書きの文字認識は macOS 26 以降）
- ビルドには Xcode。外部のライブラリは使っていない

## インストール

```bash
make install   # ビルドして ~/Applications/TSBib.app に入れる
```

ビルド済みのアプリをもう1台の Mac に渡すときは `make share` を使う。

最初に開いたとき、`library` と `papers` の入った親フォルダを選ぶ。新しい Mac への移行も、そのフォルダを同期してこれを行うだけで済む。手順は [docs/SECOND-MAC.md](docs/SECOND-MAC.md)。

ライブラリがまだ無いときは、Zotero を使っている Mac で次を実行して作る。Zotero のデータは変更しない。

```bash
~/Applications/TSBib.app/Contents/MacOS/tsbib-cli import
```

## 検索式

| 書き方 | 意味 |
|---|---|
| `mass insertion` | すべての語を含む |
| `"mass insertion"` | 語句 |
| `supersym*` | 前方一致 |
| `-lattice` | 除外 |
| `author:weinberg`、`title:symmetry` | 著者名、題名 |
| `year:1987`、`year:2010-2015`、`year:2020-` | 出版年 |

## 主なショートカット

| キー | 操作 |
|---|---|
| ⇧⌘N / ⌘N | URL・DOI から登録 / ファイルから登録 |
| ⌘E | 書誌を編集 |
| ⇧⌘C | BibTeX をコピー |
| ⌘1 / ⌘2 | 書誌 / ファイルを表示 |
| ⌘G / ⇧⌘G | 次 / 前の一致ページ |
| ⌥⌘Z | TSBib での変更を元に戻す |
| ⌘, | 設定（フォルダの場所） |

## コマンド

アプリには、同じライブラリを扱うコマンド `tsbib-cli` が入っている。リポからは `swift run -c release tsbib` でも使える。

```bash
alias tsbib=~/Applications/TSBib.app/Contents/MacOS/tsbib-cli

tsbib search '"mass insertion" year:1980-1990'
tsbib fetch https://arxiv.org/abs/1207.7214   # 書誌と PDF を取って登録する
tsbib bibtex author:weinberg year:1987        # 一致した文献の BibTeX を出す
tsbib fulltext                                # 増えた PDF を全文索引に入れる
tsbib help                                    # すべてのコマンド
```

## データの置き場所

| 場所 | 内容 |
|---|---|
| `<親フォルダ>/library` | 書誌・メモなどの正本。文献1件につき小さな JSON ファイル |
| `<親フォルダ>/papers` | 整理した PDF・スライド |
| `<親フォルダ>/setup` | 新しい Mac に渡すアプリと全文索引の写し |
| `~/Library/Application Support/TSBib` | その Mac だけの設定と索引（SQLite）。索引は作り直せる |

フォルダの場所は設定（⌘,）で変えられる。

外部に送るのは、DOI・arXiv 番号・INSPIRE の番号だけ。問い合わせ先は INSPIRE、arXiv、doi.org、Crossref と、PDF を取得する出版社のサイト。題名や著者名は送らない。

## 開発

```bash
make test   # 全テスト。実データは使わない
make app    # .build/TSBib.app を作る
```

実データに触れずに試すときは、環境変数 `TSBIB_SUPPORT` で、複製したデータの設定フォルダを指す。

| 場所 | 内容 |
|---|---|
| `Sources/TSBibCore` | アプリとコマンドの共通部分 |
| `Sources/TSBibApp` | 画面（SwiftUI） |
| `Sources/tsbib` | コマンド |
| [docs/FORMAT.md](docs/FORMAT.md) | ライブラリのファイル形式 |
| [DESIGN.md](DESIGN.md) | 設計判断とその理由 |

## 作者

Tetsuo Shindou と Claude Code（Anthropic）。Claude Code の関わりは、commit の `Co-Authored-By` 行に記録している。公開前の開発の履歴は、このリポには含めていない。

## ライセンス

[BSD 3-Clause](LICENSE)
