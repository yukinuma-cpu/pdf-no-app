# P08 追加 OCR モデル検証 — PaddleOCR PP-OCRv5

## 候補モデル

PaddleOCR の公式評価では、mobile/server の両方に日本語の検出・認識と縦書き認識の評価項目がある。縦書き欄のスコアは日本語の縦書きに限定された値ではないため、本検証では現代と歴史資料の縦書きをそれぞれ測る。[PP-OCRv5 公式評価](https://www.paddleocr.ai/v3.3.0/en/version3.x/algorithm/PP-OCRv5/PP-OCRv5.html)

| 構成 | モデル | 公式 ONNX ファイル（bytes） |
| --- | --- | ---: |
| mobile | [PP-OCRv5_mobile_det](https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det_onnx/blob/main/inference.onnx) | 4,826,518 |
| mobile | [PP-OCRv5_mobile_rec](https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/blob/main/inference.onnx) | 16,534,782 |
| server | [PP-OCRv5_server_det](https://huggingface.co/PaddlePaddle/PP-OCRv5_server_det_onnx/blob/main/inference.onnx) | 88,116,791 |
| server | [PP-OCRv5_server_rec](https://huggingface.co/PaddlePaddle/PP-OCRv5_server_rec_onnx/blob/main/inference.onnx) | 84,503,027 |
| 共通 | [PP-LCNet_x1_0_textline_ori](https://huggingface.co/PaddlePaddle/PP-LCNet_x1_0_textline_ori_onnx/blob/main/inference.onnx) | 6,777,816 |

重みは PaddlePaddle 公式配布の ONNX 版で、各モデルカードのライセンスは Apache-2.0。認識辞書は対応する配布の YAML に含まれる。重みだけの合計は向き分類ありで mobile 28,139,116 bytes、server 179,397,634 bytes。向き分類を省く場合は 21,361,300 / 172,619,818 bytes。より小さい PP-LCNet_x0_25_textline_ori は公式の Paddle 形式で 0.96 MB と案内されている。行向き分類はいずれも 0° / 180° の二値。縦組みの判定には行画像の形状を使う。[向き分類の公式資料](https://www.paddleocr.ai/v3.1.0/en/version3.x/module_usage/textline_orientation_classification.html)

## 推論ランタイムと容量

| 候補 | ライセンスと配布 | Android / iOS の追加容量 |
| --- | --- | --- |
| RTen 0.28 | 純 Rust、MIT OR Apache-2.0。公式 ONNX を直接ロードできる。変換が必要な構成では rten-convert で .rten 化できる。[RTen](https://github.com/robertknight/rten) | Android の対象 ABI ごとのネイティブライブラリ増分、iOS arm64 のリンク後増分を測定し、上記モデルと辞書の容量を加算する。Linux CLI バイナリは参考値。 |
| ort + ONNX Runtime | Rust バインディングは MIT OR Apache-2.0、Microsoft のネイティブランタイムは MIT。Android は AAR の該当 ABI、iOS は対象アーキテクチャのライブラリを使用する。必要演算子に絞ったビルドも可能。[ort](https://github.com/pykeio/ort) / [ONNX Runtime LICENSE](https://github.com/microsoft/onnxruntime/blob/main/LICENSE) / [公式モバイル配布手順](https://onnxruntime.ai/docs/tutorials/mobile/) | 対象 ABI の ORT ライブラリと Rust ラッパーの増分に、同じモデルと辞書の容量を加算する。標準バイナリと必要演算子限定ビルドでは増分が異なる。 |

Android/iOS のアプリ増分は未計測。採用前に同じリリース設定でランタイムあり・なしをビルドし、Android は配布 APK（arm64-v8a）、iOS は arm64 のアプリ本体で差分を測る。配布時の圧縮後サイズと端末上の展開後サイズを記録し、追加モデルのダウンロード量・保存量も表示する。RTen で公式グラフの読み込みや実行に失敗した場合は、まず未対応演算子を記録し、同じ ONNX で ort を比較する。

Android の参考値として、公式 ONNX Runtime 1.23.2 AAR の arm64-v8a 用 `libonnxruntime.so` は 19,347,616 bytes（AAR 内では 6,974,611 bytes）。向き分類を含む重みとの合計は展開後で mobile 約 47.5 MB / server 約 198.7 MB。辞書と OCR アダプターの容量は別途加算する。[公式 AAR の配布ディレクトリ](https://repo.maven.apache.org/maven2/com/microsoft/onnxruntime/onnxruntime-android/1.23.2/)

iOS の参考値として、Microsoft の ONNX Runtime 1.23.2 NuGet に含まれる XCFramework の実機 arm64 バイナリは 38,589,256 bytes（アーカイブ内では 9,254,002 bytes）。向き分類を含む重みとの単純合計は mobile 約 66.7 MB / server 約 218.0 MB。リリースアプリへのリンク後容量は別に計測する。[Microsoft.ML.OnnxRuntime 1.23.2](https://www.nuget.org/packages/Microsoft.ML.OnnxRuntime/1.23.2)

## 方法

- [既存セット](../../lab/p08-ocr/dataset/README.md)の固定 seed 合成画像と、台帳・正解がそろった歴史資料を取得・生成する。標準 OCR と比較する際は同じ manifest、画像、正解、除外行、採点スクリプトを使用し、エンジンごとに ID の一致と欠損を確認する。既存の標準 OCR ワークフローのログには別のサンプルもある。共通セット全件の標準 OCR 出力は別途取得する。歴史資料の draft-ai 正解は人手確認まで暫定。
- 検出前に縮小画像のインクの水平投影を ±12° の範囲で比較する。行方向の集中度が 18% 以上上がるときに限り、ページを逆回転してから検出・切り出しする。検出は長辺 960・32 の倍数に丸め、DB 出力を閾値 0.3 で連結成分にする。成分平均 0.6、短辺 3 px を下限とし、矩形を面積・周長に応じて拡張する。切り出しは補正後の画像に対する軸平行矩形。
- 縦長の切り出しは高さ / 幅が 1.5 以上で反時計回りに 90° 回す。続いて共通モデルの 0° / 180° 分類を適用し、高さ 48 の行入力を公式辞書の CTC で復号する。縦書きページは右列から左列へ、列内は上から下へ並べる。横書きは上の行から下の行へ、行内は左から右へ並べる。[公式切り出し実装](https://github.com/PaddlePaddle/PaddleOCR/blob/bde8cad/tools/infer/utility.py#L608-L640) / [公式認識設定](https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/blob/main/inference.yml)
- auto は検出矩形の縦横比の多数決で書字方向を推定する。バッチの hinted は manifest の書字方向とカテゴリを使う参考値で、横書き段組みは明瞭な段間がある場合に左段から右段へ並べる。どちらも横書きの同一行内の検出断片はタブで結合し、共有採点器に断片境界を渡す。罫線や欠落セルの復元は対象外。
- 画像ごとの ms はデコードからテキスト整列までで、モデルの初回ロードを含まない。CI では CPU 2 スレッド、画像を順番に処理し、モデルロードを含むプロセス全体のピーク RSS を GNU time の Maximum resident set size で記録する。Linux の時間・メモリは実機測定と分けて扱う。
- CI は公式配布のリビジョンと SHA-256 を固定し、重みと認識設定を照合する。取得後はループバックも停止した別ネットワーク名前空間で全件を処理する。合成・公開ドメインの評価データについて、artifact に認識全文の `recognized.json`、画像別の `timings.csv`、集計、容量、GNU time、オフライン実行記録を保存する。

CI でビルドした CLI は、同じ取得手順で準備したモデルディレクトリを指定して使う。

```bash
p08-paddle MODEL_DIR --manifest lab/p08-ocr/dataset/out/manifest.json results.json
p08-paddle MODEL_DIR --image sample.png results.json
```

`--no-orientation` を末尾に付けると 0° / 180° 分類を省略できる。

## CI run 48790858268 と採点修正

| 構成 | GNU time の経過時間（モデルロード込み） | 結果 |
| --- | ---: | --- |
| mobile auto | 2:41.59 | 完走 |
| mobile hinted | 2:11.17 | 完走 |
| server auto | 11:19.85 | 完走 |
| server hinted | 45 分のジョブ上限 | キャンセル |

公開リポジトリの標準 Ubuntu ランナーを継続し、45 分上限を維持する。server は比較に使う auto のみに絞る。完走した構成の時間は推論プロセスの経過時間で、ビルド・取得・採点の時間は含まない。

旧採点器は TSV の同じ行・列を比較した。Paddle auto は同じ行内の断片をスペースで連結していたため、現代表は正規化 CER 0.0%・bag_f1 100% でセル 0/68、申込書は正規化 CER 3.5% で 0/48。タブで出力した mobile hinted は表 68/68、申込書 36/48。標準 OCR はセルごとに改行することがあり、申込書には列順の出力やセルが複数断片に分かれる出力もあった。新しいセル採点ではタブ・改行を断片境界として、正規化済みの非空セルを出現回数付きで照合する。読み順の差は CER 等に反映される。Paddle は auto でも同一行内の検出断片をタブで区切る。

旧金額採点は ASCII 数字と `¥` を直接つなげた文字列を抽出し、カンマも含めて照合した。新しい採点は [共通規則](../../lab/p08-ocr/dataset/README.md) で円金額の表記を正規化する。mobile の正規化 CER 3.4% と金額 0/16 は、少数の記号・桁・桁区切りの誤りでも両立する。旧 run に認識全文がないため、どの文字が 0/16 を招いたかは確認できない。

保存済み標準 OCR 出力での再採点（各 70 件、欠損 0）。

| 指標 | ML Kit（旧 → 新） | Vision（旧 → 新） |
| --- | ---: | ---: |
| modern 表 | 17/118 → 67/68 | 17/119 → 68/68 |
| modern 申込書 | 24/72 → 47/48 | 24/76 → 40/52 |
| modern レシート金額 | 15/16 → 15/16 | 16/16 → 16/16 |
| historical 表 | 0/3736 → 117/3246 | 1/3936 → 317/3246 |

mobile auto の skew は平均正規化 CER 54.7%、中央値 87.8%。±2° の 2 枚は 0.0% で、±5° と 10° の 3 枚は bag_recall が 11.8%、13.0%、2.4% に低下した。hinted でも同値で文字の再現率が低いため、検出・切り出し段階での文字欠落を主因と見ている。旧処理の軸平行クロップでは傾いた行が斜めのまま認識器に入り、縦横比による 90° 回転や二値の 0° / 180° 分類で小角度を補正できない。ページ補正をモデル推論前に適用し、次回 CI で skew の画像別 CER・bag_recall と、他カテゴリへの影響を確認する。

## 評価項目と記入欄

| 評価 | ML Kit 日本語 | Apple Vision | Paddle mobile | Paddle server |
| --- | --- | --- | --- | --- |
| modern / historical 別の CER と era × category 別の CER（横書き・縦書きを含む） | 未記入 | 未記入 | 未実行 | 未実行 |
| 読み順の正規化編集距離・行単位 LCS（era 別、該当カテゴリ別） | 未記入 | 未記入 | 未実行 | 未実行 |
| 表・申込書セル、領収書金額の完全一致率（era 別） | 未記入 | 未記入 | 未実行 | 未実行 |
| 画像処理時間（ms）・ピーク RSS・測定環境 | 未記入 | 未記入 | 未実行 | 未実行 |
| アプリ本体の容量差・追加モデルのダウンロード量と保存量 | 未記入 | 未記入 | 実機未計測 | 実機未計測 |
| オフライン動作と通信観測 | 未記入 | 未記入 | 未実行 | 未実行 |

CI 実行リンク、対象コミット、対象 ID 数・欠損、認識辞書を含む容量、比較時の制約、ライセンス表示確認、採用判断の記入欄は初回実行後に更新する。指標は era をまたいで合算しない。

## 任意ダウンロードの構成案

Android ML Kit 日本語と iOS Vision を既定とする。利用者が追加 OCR を選んだときに、配布元・モデル名と版・ダウンロード容量・保存容量・ライセンスを表示する。明示的に取得を選んだ場合だけ、アプリが許可した HTTPS 配布元からアプリ専用領域の一時ファイルに取得する。アプリが信頼する版と SHA-256 を照合してから確定し、中断・失敗時は再試行と削除を選べるようにする。

追加 OCR の処理は端末内で完結させ、取得リクエストに PDF・ページ画像・認識テキストを含めない。設定でインストール済みの版と容量を表示し、利用者が削除した後は標準 OCR を選べるようにする。採用前には Apache-2.0 の表示・必要な通知を確認し、取得時・推論時の通信を Android/iOS 実機で観測する。


## 結果（第 2 回・最終、CI run 48800203121）と結論

**状態: 一区切り。採用保留（D-014、2026-12-11）。** 標準 OCR は Android ML Kit / iOS Vision のまま。本書と `lab/ocr-paddle` ブランチは将来の拡張（縦書き・歴史資料の任意モデル）のために保存する。

測定条件: GitHub Actions ubuntu-latest、RTen、`RTEN_NUM_THREADS=2`、ネットワーク名前空間を切った完全オフライン実行、layout=auto（データセットのラベルを使わない）。採点は共通採点器（セル一致は順不同・金額は表記ゆれを正規化。標準 OCR も同じ規則で再採点済み）。歴史資料の正解は AI 下書き（抜き取り確認 1 件）のため暫定。era をまたいだ合算はしない。

### 平均 CER（era × カテゴリ、小さいほど良い）

| era | カテゴリ | Paddle mobile | Paddle server | ML Kit（Android） | Vision（iOS） |
|---|---|---:|---:|---:|---:|
| modern | horizontal | 0.0% | 0.0% | 0.0% | 0.5% |
| modern | skew（傾き補正後） | 0.0% | 0.0% | 0.0% | 0.0% |
| modern | noise | 0.3% | 0.0% | 1.6% | 2.8% |
| modern | lowres | 11.7% | 20.8% | 3.3% | 8.6% |
| modern | printed | 1.6% | 2.2% | 0.9% | 0.1% |
| modern | lecture | 0.5% | 3.7% | 6.0% | 0.0% |
| modern | multicolumn | 63.6% | 46.6% | 25.8% | 50.0% |
| modern | table | 0.0% | 0.0% | 65.8% | 66.2% |
| modern | form | 3.5% | 2.3% | 37.5% | 39.5% |
| modern | receipt | 3.4% | 4.5% | 58.4% | 45.6% |
| modern | vertical | 66.7% | 44.2% | 64.1% | 100.0% |
| historical | horizontal | 72.6% | 71.6% | 22.2% | 16.0% |
| historical | multicolumn | 94.2% | 92.3% | 69.7% | 64.4% |
| historical | table | 85.0% | 78.8% | 89.3% | 81.3% |
| historical | vertical | 54.7% | 68.8% | 91.3% | 97.6% |

表・申込書・領収書で Paddle の CER が低いのは主に出力の読み順（行単位でタブ連結）によるもので、読み順に依存しない bag_f1 は標準 OCR も 96.6〜100%。

### 完全一致（modern）

| 指標 | Paddle mobile | Paddle server | ML Kit | Vision |
|---|---:|---:|---:|---:|
| 表セル | 68/68 | 68/68 | 67/68 | 68/68 |
| 申込書セル | 44/48 | 40/52 | 47/48 | 40/52 |
| 領収書金額 | 16/16 | 16/16 | 15/16 | 16/16 |

### 容量・速度・メモリ・オフライン

| 項目 | mobile | server |
|---|---:|---:|
| モデル（det+ori+rec+辞書） | 28.3 MB | 179.5 MB |
| 推論 CLI（RTen 込み、Linux x86_64） | 6.3 MB | 6.3 MB |
| ピーク RSS（70 枚連続） | 約 300 MB | 約 1.16 GB |
| 画像あたり処理時間 中央値（modern / historical） | 約 0.8 秒 / 約 4.2 秒（第 1 回） | 約 5.4 秒（全体中央値、第 1 回） |
| オフライン | 通信インターフェースなしで完走 | 同左 |

端末上の容量差・速度・メモリは未計測（Android/iOS へのランタイム組み込みは未実施）。

### 結論

- 現代の横書き（主対象）は標準 OCR で十分。Paddle の優位は読み順の出力形式によるもので、D-014 の後処理（基本的な読み順）で標準 OCR 側でも改善できる見込み。
- Paddle の明確な優位は歴史資料の縦書きのみ（mobile 54.7% 対 ML Kit 91.3%・Vision 97.6%）。歴史資料の横書き・段組みは標準 OCR より大きく劣る。
- 将来、縦書き・歴史資料向けの**任意ダウンロードモデル**として再検討する場合の候補は mobile（28 MB、RSS 300 MB）。その際は端末上の速度・メモリ計測と、モデル配布（取得元・検証・削除・容量表示、明示操作後のみ取得）の実装が必要。
