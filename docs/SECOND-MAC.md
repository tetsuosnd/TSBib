# 2台目の Mac で使う

ライブラリは Dropbox の `TSBib/library` にあり、2台で同じものを使う。索引は Mac ごとに持つ。
2台目に Xcode やこのリポは要らない（Apple シリコン、macOS 15 以降）。

## 1. 1台目で：渡すものを Dropbox に置く

```bash
cd ~/Claude/TSBib && make share
```

`Dropbox/TSBib/setup/` に、アプリ（`TSBib.zip`）と全文索引の写し（`fulltext.sqlite`、約 840MB）ができる。
Dropbox の同期が終わるまで待つ。

アプリの入れ替えが要らず、全文索引の写しだけを新しくするときは、TSBib の設定（⌘,）の「全文索引の写しを置く」でもよい。

## 2. 新しい Mac で：フォルダを手元に置く

Finder の Dropbox で `TSBib` フォルダを右クリックし、「オフラインアクセスを許可」（表記は版により違う）にして、
同期が終わるまで待つ。`zotero` フォルダは無くてもよい。

## 3. 新しい Mac で：アプリを入れて、親フォルダを選ぶ

```bash
mkdir -p ~/Applications && ditto -x -k ~/Library/CloudStorage/Dropbox/TSBib/setup/TSBib.zip ~/Applications
```

```bash
open ~/Applications/TSBib.app
```

最初の画面の「親フォルダを選ぶ…」で `Dropbox/TSBib` を選ぶ。これで終わり。書誌データ（`library`）、
ファイル（`papers`）、全文索引の写し（`setup/fulltext.sqlite`）をそこから使う。
Dropbox へのアクセス許可を求められたら許可する。

- 写しが無くても使えるが、その Mac で本文を読み取り直す。スキャンは「更新」の「スキャンを文字認識」もやり直しになる
- `Dropbox/zotero` があれば自動で使う。後から設定画面で選んでもよい
- 画面を使わないときは `~/Applications/TSBib.app/Contents/MacOS/tsbib-cli setup ~/Library/CloudStorage/Dropbox/TSBib` の後に `tsbib-cli fulltext`

## フォルダの場所を変えるとき

設定（⌘,）で行う。場所の設定は Mac ごと。

1. もう1台の TSBib を閉じる
2. 「移す…」を選ぶ。写して中身を比べ、同じだったときだけ切り替わる。元の `papers` は残り、元の `library` はその Mac の設定フォルダへ控えとして移る
3. 同期が終わったら、もう1台の設定で新しい場所を選ぶ

## 使うときの注意

- もう1台へ移る前に、Dropbox の同期が終わったことを確かめる。変更はアプリを前面に出したときに読み込まれる
- 同期の前に同じ文献を両方で変えると、左の欄に「編集の衝突」が出る。そこで選ぶ。選ばなかった方も `library/conflicts/` に残る
- PDF を増やしたら、それぞれの Mac で「更新」を押す（索引は Mac ごとのため）
- Zotero の `storage` フォルダを指す添付は、そのフォルダの無い Mac では開けない
- アプリを新しくするときは、1台目で `make share`、もう1台で TSBib を閉じて、手順 3 の最初のコマンドだけをやり直す

## 元に戻す

移す前のライブラリは、移した Mac の `~/Library/Application Support/TSBib/library-backup-<日時>` にある。
しばらく使って問題が無ければ消してよい。
