# CSV/TSV のネイティブクエリ

<!-- constrained-by ./text-loading-dataflow.md -->
<!-- derived-from ./csv-performance.md -->

`BefoldKit` にファイル全体の不変スナップショット、見出し判定、列フィルター、
並べ替え、ページ取得を用意する。現在はネイティブ API のみで、ビューアの UI・
JavaScript ブリッジには接続していない。⌘F は描画されたページ内の検索、
列フィルターはファイル全体の照会という境界を保つ。

## 呼び出し

```swift
let document = try await CsvDocument.load(contentsOf: url, delimiter: .comma)
let session = CsvQuerySession(document: document)
let result = try await session.query(CsvQuery(
    headerMode: .firstRow,
    filters: [.number(column: 1, comparison: .greaterThan, value: "0")],
    sort: CsvSort(column: 1, direction: .descending)
))
let page = try await session.page(result, offset: 0, limit: 200)
```

列番号と `sourceRecord` はゼロ始まり。`sourceRecord` は見出しを含む元ファイルの
論理レコード番号であり、結果内の位置ではない。CSV 内の引用符付き改行は一つの
論理レコードに含まれる。見出しは `page.header` と `page.columns` に分離し、
`page.rows` の先頭を見出しとして解釈してはならない。列名の重複を許容し、列の
識別には `CsvColumn.index` を使う。見出しがない/空の列名は一始まりの番号で補う。

`totalDataRows` は見出しを除く全レコード数、`totalMatches` は全件フィルター後の
件数。ソートを完了してからページを切る。`limit` は上限であり、資源制限により
それより短いページになることがある。続きは `nextOffset` を使う。

## 値・型・述語

<!-- derived-from #呼び出し -->

`CsvDocument` は完全な正規化 UTF-8 とレコード先頭オフセットを保持する。
全セルの常駐配列は作らない。引用符の復号と既存 `parseCsv` のバックスラッシュ
展開を一度だけ適用し、桁区切り・負数の装飾などの表示書式は照合へ持ち込まない。
元のスナップショットとファイルは並べ替えても変化しない。

照会する列を一列ずつ全件走査し、その列の全述語で候補レコード番号を絞る。
次の列へ進む前に作業列への参照を解放し、保持キャッシュだけをその独立した予算内で残す。
同じ列の複数述語はまとめて処理し、ソート列は最後に一度だけ準備して絞り込み後に並べる。
全列の値を同時に持つ配列・辞書は作らず、確定済みの列型だけを結果メタデータへ残す。

未照会の型は `unknown`。非空値が一つ以上あり、全非空値が厳密な ASCII 十進数で
先頭ゼロを含まない場合に `decimal`、それ以外は `text` とする。
空列や `1/3`、指数表記、途中に非数値がある列は `text`。
型判定は候補行数やフィルター結果に依存しない。候補がゼロになっても後続列の
型・述語を検証し、不正な数値や非数値列への数値比較を黙認しない。

- `contains` / `equals` / `oneOf` は大文字小文字を区別するリテラル照合。
  検索入力のバックスラッシュや正規表現は展開しない。Swift String の Unicode
  比較を使い、自然順・ロケール照合・日付変換は行わない。
- `oneOf` 内は OR、複数の述語間は AND。空の `oneOf` は一致なし。
- `isEmpty` は欠落セルまたは長さゼロの意味値。空白だけの文字列とは区別する。
- 数値比較は周囲の空白を除いた厳密な十進数を使う。`Double` や固定精度の
  `Decimal` に変換せず、数字列と符号で正確に比較する。境界の包含は比較演算子で
  明示する。無効な数値入力と非数値列への数値比較は別のエラーになる。
- 数値の空白値、文字列の空値は昇順/降順とも最後。同値は常に元レコード順を保つ。
  ソート指定を外すと元順序になる。文字列の `1` と `1.0` は別値だが、数値比較では同値。

## 見出し

<!-- derived-from #値型述語 -->

`automatic` / `firstRow` / `none` を選べる。自動判定は先頭から最大 200 論理レコードを
使い、実列数が揃い、先頭が空でない重複のない短い文字ラベルで、少なくとも二列に
後続三件以上の同種の値（十進数・真偽値・ISO 日付形）がある場合に見出しとする。
これは保守的なヒューリスティックであり、正解を保証しない。
曖昧な全テキスト・少数レコードは先頭もデータとして残す。
明示指定は空/重複見出しでも優先する。判定理由は `CsvHeaderDecision.reason` に残す。

見出しモードを変えてもレコードを再読込・削除しない。列キャッシュは見出しの有無を
キーに含め、見出しをデータへ戻した時に以前の型判定を使い回さない。

## 寿命・非同期

<!-- derived-from #呼び出し -->

`CsvDocument.load` は既存のエンコーディング判定・100 MiB 入力上限・改行正規化を使う。
ファイル I/O は `withBlockingWork`、復号・正規化・索引構築は専用 actor で実行する。
既存の `StringChunkReader.csvDocument` はその reader の正規化を完了し、COW の
不変バイト列を共有する。表示読み込みの `currentLine` / 再開位置を進めない。
初期の短いプレビューや QuickLook が自動的に全量索引を作ることはない。

セッションはビューア/文書ごとに作る。処理中の要求のリビジョンと、最後に適用した
成功結果の識別子を分ける。新しい `query` は以前の処理中要求だけをキャンセルし、
適用済み結果はページ取得を含めて維持する。最新要求が成功し、完了時のリビジョンが
一致した時だけ結果を置き換える。失敗、呼び出し元のキャンセル、`cancel` では
適用済み結果を消さない。初回要求の失敗には以前の成功結果は存在しない。

`replaceDocument` は以前の仕事・適用済み結果・型キャッシュをすべて破棄する。
同じ `CsvDocument` 値を渡した場合も再設定として無効化する。
別スナップショットは内容が同じでも別の `documentID` を持つ。
終了時はセッションを破棄し、非表示中の処理を止めたい場合は `cancel` を使う。

`session.page` は適用済み結果を actor 上で復号する。置換要求の実行中・失敗後も
同じ結果へページ要求できるが、新結果の適用成功後や文書の再設定後は `staleResult` にする。
`result.page` は履歴スナップショットの同期 API なので、大きいページを MainActor 上で
呼ばない。UI は未適用の編集値と表示中の適用済み条件を区別し、応答を描画するときも
表示中の documentID/queryID/offset を照合する必要がある。

走査・キー構築・ソートなどの長い反復はキャンセルを確認する。ただし既存のファイル
読み込み、ハッシュ、エンコーディング判定や一つの文字列比較は不可分であり、
キャンセル完了の厳密な時間上限を保証する API ではない。

## 資源上限

<!-- derived-from #寿命非同期 -->

`CsvQueryLimits` は行/列爆発や巨大セルによる展開量を制限する。

| 対象 | 上限 |
| --- | ---: |
| 元データ | 既存の 100 MiB |
| 論理レコード（見出し込み） | 5,000,000 |
| 列 | 16,384 |
| 復号する生フィールド/個々の検索入力 | 1 MiB |
| ページ要求行数 | 1〜1,000 |
| ページのセル数 | 100,000 |
| ページの列名とセル値 UTF-8 バイト合計 | 4 MiB |
| `oneOf` 入力の UTF-8 合計 | 4 MiB |
| 列キャッシュの保持量概算 | 既定 64 MiB、変更可 |
| 一列を準備する作業量概算 | 256 MiB、固定 |

保持キャッシュとは別に、現在処理する一列を 256 MiB の作業予算へ数える。
複数のフィルター列の推定量を合算して要求を拒否することはない。
一列ごとに、配列を予約する前、値を復号する前、数値キーを作る前に予算を確認する。
キャッシュから再利用した列にも同じ一列の上限を適用する。
一列だけで上限を超える場合は `resourceLimit(.workingMemory)` を返し、
途中までの結果を成功として返さない。行数の多い疎な CSV でも、フィルター列数に
比例して作業用の空セル配列を同時保持しない。

両予算は配列の capacity と文字列・数値キーの格納量に対する保守的な概算であり、
プロセス RSS の上限ではない。元のスナップショット、結果のレコード番号、
一フィールドの復号中に使う一時領域などは別に存在する。保持予算を超える列も、
作業予算に収まる限りキャッシュせずそのクエリ内だけで使う。ページのバイト上限も意味値の
合計であり、JSON エスケープやメタデータのシリアライズ後サイズではない。
ページはレコード境界で短くし、一行さえ入らない場合は `resourceLimit(.pageRowBytes)` にする。
フィールド・レコード・列の上限超過でも明示的に失敗し、ファイルの先頭だけに
範囲を狭めた「全件結果」を返してはならない。

### エラーの分類

<!-- derived-from #資源上限 -->

`CsvQueryError.resourceLimit` は `CsvResourceLimitReason` を持つ。UI はエラー文字列を
解析せず、原因に応じて説明と復帰操作を選べる。失敗時の既存結果の扱いは
[寿命・非同期](#寿命非同期)に従い、空結果や「一致ゼロ」へ置き換えない。

| 原因 | 意味 |
| --- | --- |
| `workingMemory` | 一列の値・数値キーを準備する作業量が上限を超える |
| `fieldBytes` | 元データの一つの生フィールドが復号上限を超える |
| `recordCount` / `columnCount` | 文書の論理レコード数または列数が上限を超える |
| `queryLiteralBytes` | 一つの検索入力が上限を超える |
| `queryValuesBytes` | 一つの `oneOf` の検索入力合計が上限を超える |
| `pageMetadataBytes` | 列名だけでページのバイト上限を超える |
| `pageRowBytes` | 列名と一行のセル値がページへ収まらない |

元ファイルの 100 MiB 上限は既存の `NormalizedTextCacheError.fileTooLarge`、
文字コードの問題は既存の読み込みエラーが表す。これらをクエリの作業メモリ不足と混同しない。
上限値・キャッシュ設定はバックエンドの契約であり、ユーザー向けの警告文はここで固定しない。

## 検証

<!-- constrained-by ./rules/testing.md -->

`CsvDocumentTests` / `CsvHeaderTests` / `CsvDecimalKeyTests` /
`CsvQueryEngineTests` / `CsvQueryPageTests` / `CsvQueryLimitTests` /
`CsvQueryWorkingBudgetTests` / `CsvSnapshotLoaderTests` / `CsvSnapshotLoaderIntegrationTests` /
`CsvQuerySessionTests` / `CsvQuerySupersessionTests` / `CsvQueryRetentionTests` が構文・値・全件照会・
ページ境界・キャンセル・ファイル置換を守る。性能は最適化ビルドで別に測り、
環境依存の時間・メモリ数値を単体テストの合否に使わない。

## 本番 API の性能計測（2026-10-31）

<!-- constrained-by ./csv-performance.md#前後比較 -->
<!-- derived-from #資源上限 -->

Apple M4 Pro / 48 GiB、macOS 27.0.1（26A434）、Apple Swift 6.4 の `swiftc -O` で、
列を一つずつ処理する本番実装の `CsvDocument.load(contentsOf:)` と
`CsvQuerySession.query` を計測した。以下の表は逐次実装の結果である。
各条件を別プロセスで 3 回、競合するビルドを止めて順番を交互に実行し、各プロセスで
同じクエリを 3 回繰り返した。以下は中央値（最大値）。読込/初回は各 3 標本、反復は各 9 標本。
OS のファイルキャッシュを消去した測定ではない。

読込は I/O・復号・ハッシュ・正規化・全文索引を含む。初回ソートは必要な列の復号と
型/正確な十進数キーの作成を含む。反復も全件を照会し、描画済み範囲には依存しない。
合成入力の複合条件は `category/platform == "service"` と数値しきい値の AND。
18,221 行は見出しを明示、100 万行と利用者提供入力は自動判定を使用した。

| 入力 | キャッシュ MiB | 読込 ms | 初回ソート ms | 反復ソート ms | 反復複合フィルター ms | プロセス最大 RSS MiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| jobs.csv（利用者提供、8,275 行） | 64 | 13.93 (16.16) | 7.45 (7.77) | 0.74 (0.77) | 0.14 (0.14) | 26.67 (26.69) |
| 13 列合成（18,221 行） | 64 | 26.01 (26.10) | 10.52 (11.07) | 4.18 (4.43) | 0.26 (0.29) | 46.14 (46.16) |
| 6 列合成（1,000,000 行） | 64 | 271.48 (287.27) | 574.90 (615.48) | 572.91 (633.63) | 199.89 (202.30) | 1081.59 (1081.61) |
| 同上 | 256 | 280.81 (284.84) | 606.90 (609.20) | 418.22 (430.54) | 12.26 (12.70) | 1072.62 (1072.64) |

既定 64 MiB では 100 万行の数値列が保持予算を超えるため、反復時もその列を準備する。
256 MiB は同じ列を保持できる場合の比較用設定であり、既定値は変更していない。
この違いがあるため、反復結果を一律に「キャッシュ済み」とは呼ばない。

100 行のページ復号 / JSON 化の中央値は、利用者提供入力が 0.29 / 0.38 ms、
18,221 行が 0.19 / 0.31 ms、100 万行が約 0.10〜0.11 / 0.24〜0.25 ms だった。
これらはクエリ本体と別に測ったネイティブ処理であり、WebKit・ブリッジ転送・画面提示の
時間ではない。セッションのページ有効性確認も含む UI 全体の応答時間は未計測。

100 万行ではクエリ前の読込時点で約 1,044〜1,046 MiB RSS に達した。既存の正規化配列の
割り当ては別の [PR #749](https://github.com/YTommy109/befold/pull/749) が扱う範囲で、
この計測にその変更は含めていない。本変更が正規化のメモリ増幅を解消したとは扱わず、
大きなファイルを UI へ接続する際に別途確認する。保持予算とプロセス RSS は異なり、
RSS には一時領域も含まれる。

入力の同一性は SHA-256 で確認する。合成ファイルは以下の生成器だけで再現できる。
利用者提供入力はリポジトリへ含めていない。

| 入力 | 元バイト数 | SHA-256 |
| --- | ---: | --- |
| 13 列合成 | 6,982,545 | `6eaa4fc04d961da1dc6dfeefebdf40092a3b846819a6d21ad621ac623797c77b` |
| 6 列合成 | 61,519,004 | `8ce6b0c638f7327b431ade6035c5b03d3de4a26c2d0d088015916befc5f4d941` |
| 疎な 64 列合成 | 689,452 | `3e89e25db79fac6f4a6cae1af7820d12cb9e00ae41446a1281bbde08b2262609` |
| 利用者提供入力 | 3,666,505 | `bdc618b6e7c69fc2fbefce48cca343945eebfe91a549fc68d1cca4df333a17d8` |

### 再現手順

<!-- derived-from #本番-api-の性能計測2026-10-31 -->

リポジトリのルートから実行する。`make-csv-query-fixture.py` は既定で 100 万行を作り、
`--rows` で変更できる。数値の順序を決定的に並べ替え、引用符付き改行・二重引用符を含める。
外部データを読み込まない。生成物と計測結果は既存の無視対象へ置く。

```sh
python3 scripts/make-large-csv.py
python3 scripts/make-csv-query-fixture.py
mkdir -p .tmp/csv-query
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -O \
  scripts/benchmark-csv-query.swift \
  BefoldApp/BefoldKit/Csv*.swift BefoldApp/BefoldKit/NormalizedTextCache.swift \
  BefoldApp/BefoldKit/TextEncoding.swift BefoldApp/BefoldKit/BlockingWork.swift \
  -o .tmp/csv-query/benchmark
.tmp/csv-query/benchmark sample/large/manifest-synthetic.csv \
  7 0 service 5000 firstRow > .tmp/csv-query/manifest.json
.tmp/csv-query/benchmark sample/large/query-synthetic.csv \
  1 2 service 50000 automatic > .tmp/csv-query/million-64.json
.tmp/csv-query/benchmark sample/large/query-synthetic.csv \
  1 2 service 50000 automatic --cache-mib=256 > .tmp/csv-query/million-256.json
```

引数は「ファイル、数値列、文字列列、等価照合する文字列、数値しきい値、見出しモード」。
列はゼロ始まりで、数値比較は既定 `>=`、`--strict` 付きは `>`。
JSON には完全な件数、先頭のソート済み元レコード番号、入力ハッシュ、各段階の時間を残す。
比較時は出力先を変えて各条件を 3 回以上、1 プロセスずつ実行する。

現行 TypeScript `parseCsv` との照合は次で行う。任意の手元の UTF-8 CSV/TSV を末尾へ追加できる。

```sh
npm --prefix BefoldApp ci
node scripts/check-csv-query-parity.mjs .tmp/csv-query/benchmark \
  sample/large/manifest-synthetic.csv
```

引用・空行・末尾区切り・不揃い列・エスケープ・セル内 BOM など 22 ケースと UTF-16 の
正規化、完全な合成/利用者提供入力で、49 回・974,487 セルの意味値が一致した。
利用者提供入力では自動見出し判定、全件の 357 件一致、複合 146 件、数値 2,177 件と、
先頭プレビューより後にある並べ替え上位レコードも別に照合した。

### 疎な多列入力の前後比較

<!-- derived-from #資源上限 -->
<!-- constrained-by ./csv-performance.md#前後比較 -->

64 列の見出しと 100,000 行のデータを持ち、各データ行には先頭の ID だけを書く。
元ファイルは 689,452 バイトだが、残る 63 列を同時に復号すると合計概算が
256 MiB を超える。見出しを明示し、列 1〜63 の `isEmpty` を AND で適用する。
Python の CSV reader で全データ行が ID 一つだけであることを独立に確認したため、
期待値は 100,000 件、元レコード番号は先頭 1・末尾 100,000 になる。

変更前の `8e2e8ed0` のソースと逐次実装を同じ計測スクリプトで最適化コンパイルし、
同じ入力・既定 64 MiB 保持キャッシュで交互に 3 回ずつ、毎回別プロセスで実行した。
各プロセスのクエリは一回。以下は中央値（最大値）であり、所要時間の終点は
変更前がエラー、変更後が完全な結果で異なる。

| 実装 | 全 3 回の結果 | クエリ ms | プロセス最大 RSS MiB |
| --- | --- | ---: | ---: |
| 全列を同時保持（`8e2e8ed0`） | `resourceLimit`、結果なし | 295.63 (296.02) | 124.55 (126.09) |
| 列ごとに逐次処理 | 100,000 件、先頭/末尾の元レコード番号も一致 | 363.89 (370.54) | 57.09 (58.16) |

逐次処理では多数の小さい列の合計を作業予算へ加算せず、全件結果まで完了した。
これはこの疎な入力での比較であり、一般的な速度改善率やプロセス RSS の上限を表さない。
単一の巨大列に対する作業予算は維持する。上の通常入力の表と同様、UI の描画時間は含まない。

現在の実装だけを再現するには、前節で作った実行ファイルへ `--sparse` を渡す。
このモードは列 0 を除く全列に `isEmpty` を適用し、成功時の完全な件数と元レコード番号、
失敗時のエラー、両方の時間と RSS を JSON に残す。エラー時の終了コードは 1。

```sh
python3 scripts/make-csv-query-fixture.py sample/large/query-sparse.csv \
  --shape sparse --rows 100000 --columns 64
.tmp/csv-query/benchmark --sparse sample/large/query-sparse.csv \
  > .tmp/csv-query/sparse-after.json
```

変更前の比較対象は同じワークツリー内の無視対象へ取り出す。計測スクリプトは現在版を
共通に使い、入力も再生成せず同じファイルを渡す。

```sh
mkdir -p .tmp/csv-query/before
git archive 8e2e8ed0 BefoldApp/BefoldKit | tar -x -C .tmp/csv-query/before
swiftc -parse-as-library -swift-version 6 -strict-concurrency=complete -O \
  scripts/benchmark-csv-query.swift \
  .tmp/csv-query/before/BefoldApp/BefoldKit/Csv*.swift \
  .tmp/csv-query/before/BefoldApp/BefoldKit/NormalizedTextCache.swift \
  .tmp/csv-query/before/BefoldApp/BefoldKit/TextEncoding.swift \
  .tmp/csv-query/before/BefoldApp/BefoldKit/BlockingWork.swift \
  -o .tmp/csv-query/benchmark-before
.tmp/csv-query/benchmark-before --sparse sample/large/query-sparse.csv \
  > .tmp/csv-query/sparse-before.json
```
