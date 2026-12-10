# PDF 注釈の外部ビューア互換性

GitHub Actions の `annotation-compat` は、注釈コアが保存した PDF を Poppler・MuPDF・pdf.js で検証する。Highlight・Underline・StrikeOut・Ink・Text（付箋）・FreeText・Square・Circle・Line の 9 種を、通常ページ、CropBox 原点が (100, 200) のページ、90 度回転ページにそれぞれ追加した計 27 件を使う。日本語の本文を持つ合成 PDF と、同じ本文を持つ注釈なしの比較用 PDF を生成する。

| 実装 | 自動確認する項目 |
|---|---|
| Poppler | `pdfinfo` で開けること、`pdftoppm` の描画差分 |
| MuPDF | `mutool draw` の描画差分、`mutool run` による注釈種別と `/Contents` の照合、FreeText 外観の埋め込みフォントの `ToUnicode` を使った文字列の復元 |
| pdf.js | `getAnnotations()` による種別・本文・矩形の照合、注釈の描画命令の検出（FreeText は `showText`） |

C15 の変更後、合成 PDF 27 件すべてが Poppler 26.09.0、MuPDF 1.28.5、pdf.js 5.4.624 の照合を通過した。

Poppler と MuPDF は 72 dpi で描画する。CropBox と回転を反映した注釈矩形内で、いずれかの RGB チャンネルが 16 階調以上変化した画素が 12 個以上あれば、描画チェックを通過する。FreeText は日本語・英数字・𠮷の復元を検証する。Markdown の結果表で `—` は対象外の項目を示す。

Acrobat・iOS プレビュー・Chrome（PDFium）の表示・検索・コピーは [RD-18](REAL_DEVICE_CHECKLIST.md) で手動確認する。

## 実行方法

リポジトリのルートで実行する。Rust、Python 3、Node.js 22 と npm が必要。Ubuntu では `poppler-utils` と `mupdf-tools` を導入する。

```sh
sudo apt-get install poppler-utils mupdf-tools
npm ci --prefix tool/compat --omit=optional --ignore-scripts
samples="$(mktemp -d)"
cargo run --offline --locked --manifest-path core/Cargo.toml -p annotations --example compat_samples -- "$samples"
python3 tool/compat/check.py "$samples"
```

ローカルの Cargo は Rust 依存がキャッシュ済みであることを前提とする。検証に失敗すると終了コード 1 を返す。`--report <ファイル>` を指定すると Markdown をファイルに出力する。CI ではジョブサマリーに保存する。

## 既知の差異（2026-12-11 初回 CI）
- 90 度回転ページの付箋（Text）: Poppler・MuPDF は PDF 32000 12.5.6.4 に従いアイコンを正立のまま /Rect の左上基点で描くため、アイコンが /Rect の外に出る。検証では付箋のみ /Rect を四方に広げた範囲で描画を確認する。
  - 保存時の従来の `/F` は Print (4) のみだった。新規付箋は Print (4)・NoZoom (8)・NoRotate (16) の計 28 を書く。既存付箋の `/F` は編集後も保持する。`/AP /N` の Form XObject は `/BBox [0 0 w h]`、単位行列、折り返しと罫線のあるアイコンで、ページ回転の補正は外観に含めない。
  - pdfrx 3.5.0 のページプレビューは pdfrx_engine 0.10.6 を通じ、`FPDF_ANNOT` で注釈の描画を PDFium に委ねる。同梱版 PDFium chromium/8125 の `AnnotGetMatrix` は明示的な NoRotate を参照し、外観を PDF 座標の左上で逆回転させる。この外観変換では Text を特別扱いせず、NoZoom の補正も行わない。実機での表示は RD-18 で確認する。[PDFium chromium/8125 のソース](https://pdfium.googlesource.com/pdfium/+/refs/heads/chromium/8125/core/fpdfdoc/cpdf_annot.cpp?format=TEXT)
  - 従来は、新規付箋の Flutter オーバーレイが回転後の矩形全体を塗り、既存付箋は PDFium が描画していた。編集画面では両方を Flutter で描き、PDF 座標の `(x1, y2)` だけをページ回転に合わせて移動する。アイコンはズーム中も 20 論理 px 四方で正立し、タップ範囲も描画位置に追従する。編集用の一時プレビューから Text の外観を除き、他の注釈は従来どおり PDFium で描画する。編集 API は可視性フラグを返さないため、Hidden・NoView の付箋も編集画面では表示される。PDF 保存時は元のフラグを保持する。

## フォーム入力（AcroForm）の外部ビューア互換性

同じ `annotation-compat` ワークフロー内で、`core/crates/forms/examples/compat_forms.rs` が生成した AcroForm 入力済み PDF（`forms.pdf`）と比較用の空ページ PDF（`forms-baseline.pdf`）、および `forms_manifest.json` を Poppler・MuPDF・pdf.js・qpdf で検証する。

`/NeedAppearances` は `false` のまま保存し、ビューア側の自動再生成に頼らず本アプリが生成した `/AP /N` 外観ストリーム（Noto Sans JP サブセット埋め込み）だけで描画されることを確認する。対象は以下の 2 ページ・13 欄（計 15 ウィジェット）。

- 1 ページ目（`/Rotate 0`）: 単一行テキスト（日本語・英数字・`𠮷`）、複数行テキスト、Comb（`MaxLen 6`）、右寄せテキスト（`/Q 2`）、チェックボックス ON / OFF、ラジオ 3 択（中央を選択・両端は未選択）、コンボボックス、リストボックス、`/MK /R 90` 回転テキスト欄
- 2 ページ目（`/Rotate 90`）: 回転ページ上のテキスト欄、チェックボックス ON / OFF

| 実装 | 自動確認する項目 |
|---|---|
| Poppler / qpdf | `pdfinfo` で開けること、`qpdf --check` で構造エラーがないこと、`pdftoppm`（72 dpi）の描画差分（値入り欄のインク検出、`/Q 2` の右寄せ位置、チェックなし・未選択ラジオの内側にインクがないこと＋オフ状態枠の描画） |
| MuPDF | `mutool run` による `/NeedAppearances false`・`/V`・`/AS`・`/Rect`・`/AP /N` の照合、埋め込みフォントの `ToUnicode` による表示文字列の復元、`mutool draw`（72 dpi）の描画差分（Poppler と同条件） |
| pdf.js | `getFieldObjects()` および `getAnnotations()` によるフィールド値（`/V`）・`/Rect` の照合、`getOperatorList(AnnotationMode.ENABLE)` による外観描画命令の検出（テキスト・コンボ・リストの `showText`、チェック ON / ラジオ選択のマーク描画、チェック OFF / ラジオ未選択にマーク命令がないこと） |

ボタン欄（チェックボックス・ラジオ）のオフ状態は外枠・外円のみを `/AP /N /Off` で描くため、Poppler・MuPDF のラスタライズ照合では `/Rect` 全体で外枠のインク（12 画素以上）を確認しつつ、内側の領域（チェックボックスは四方 25%、ラジオは 26% 内側）の変化画素が 0 であることを検証する。

### フォーム検証の実行方法

Ubuntu では `poppler-utils`・`mupdf-tools`・`qpdf` を導入する。

```sh
sudo apt-get install poppler-utils mupdf-tools qpdf
npm ci --prefix tool/compat --omit=optional --ignore-scripts
forms="$(mktemp -d)"
cargo run --offline --locked --manifest-path core/Cargo.toml -p forms --example compat_forms -- "$forms"
python3 tool/compat/check.py "$forms" --manifest forms_manifest.json
```

### フォームの既知の差異・制約
- pdf.js は `tool/compat/package.json` の追加依存（ネイティブ canvas 等）を増やさない方針のため、Node.js 上ではピクセルラスタライズではなく `getOperatorList` による描画命令検査を行う。ピクセル単位のラスタライズ照合は Poppler と MuPDF で実施する。
- CI 上での初回実測および Acrobat・iOS プレビュー・Chrome（PDFium）での目視確認は未検証（CI 実行後に差異が見つかればここに追記する）。
