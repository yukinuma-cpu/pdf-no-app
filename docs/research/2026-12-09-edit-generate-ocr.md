> 作成: Codex (gpt-6.2-sol) 2026-12-09、読み取り専用のソース調査。レビュー: Claude。Claude によるスポット確認済み: lopdf の SaveOptions::linearize は未実装（save_options.rs のコメントで確認）。その他の記述は Codex の調査結果であり、UNVERIFIED と書かれた項目は未確認。

# モバイル PDF アプリ向け OSS ソース調査

**初期構成は `lopdf` ＋ `krilla` ＋ OS 別の日本語 OCR を推奨します。** 構造編集のフォールバックは `qpdf` です。フォームの外観生成や本物の墨消しまで初期版に含めるなら、`pdf_oxide` を別途評価する価値があります。この HEAD の `lopdf` は壊れた xref を再構築し、線形化済み PDF のパラメータも読み取れます。**線形化された PDF の書き出しを確認できたのは `qpdf`** です。

調査対象はローカルの shallow clone 12 件です。ファイルの変更、モデルのダウンロード、ビルド、テスト実行は行っていません。モバイル適性はソースからの推定であり、両 ARM64 ターゲットのビルドと実機挙動は **UNVERIFIED** です。以下のパスは、各見出しのリポジトリを起点とします。機能の記載は確認できた実装に限定し、記載のない編集機能や規格上の網羅性は **UNVERIFIED** とします。

## チェックアウトと規模

直接依存数はマニフェストの通常依存行数です。任意依存を含み、ターゲット別の行は `+` で示します。開発・ビルド依存と推移依存は除外しました。`unsafe` と `.unwrap(` は Rust ソースの**マッチ行数**で、コメント、テスト、サンプル、ベンダーコードを含みます。PDF 数は検索で見えた `.pdf` ファイル数で、生成・外部取得するテストデータは含みません。

| ディレクトリ | HEAD SHA | 主な crate / 版 | edition / 宣言 MSRV | 直接依存 | `unsafe` / `unwrap` / PDF |
|---|---|---|---|---:|---:|
| `lopdf` | `b3acd079ccfbf744c00b3df19661b40ed6bb403d` | `lopdf` 0.48.0 | 2024 / 1.88 | 24 | 1 / 1,233 / 6 |
| `qpdf` | `ef1d5e746fff340928cbc8ee4dffe82074abbbc7` | CMake `qpdf` 12.4.3 | C++20 / 該当なし | zlib、libjpeg、任意の crypto provider | 該当なし / 該当なし / 720 |
| `pdf_oxide` | `a0dc25455961a4992f8d0125b47e2e9842d42608` | `pdf_oxide` 0.3.78 | 2021 / 1.88 | 74 + 2 | 595 / 5,767 / 28 |
| `oxidizePdf` | `c6e2ba6358338506e8762cb3d840c2abbf18c7fb` | `oxidize-pdf` 5.7.0 | 2021 / 1.88 | 46 + 2 | 111 / 10,959 / 578 |
| `harumi` | `894838d7b0fe1d36aad041ff2677e509db0639bf` | `harumi` 1.28.0 | 2024 / 1.88 | 23 + 2 | 9 / 2,684 / 1 |
| `pdf` | `db1676494697c1b9183e6a6fb8bedbaf427948ca` | `pdf` 0.10.0、`pdf_derive` 0.3.0、`pdf_extract` 0.1.0 | 主 crate 2021 / 未宣言 | 25 + 3 | 9 / 285 / 55 |
| `krilla` | `9a6052845fc6e822f74660483f323e40883f0d40` | `krilla` 0.8.2、`krilla-svg` 0.8.1 | 2021 / 1.92 | 24 | 2 / 573 / 13 |
| `printpdf` | `8b3d5058fd9fc596e4b1aa1bc068b733c0865e27` | `printpdf` 0.13.1 | 2021 / 1.88 | 22 + 5 | 2 / 434 / 0 |
| `ocrs` | `c35641bbcd54a12f8e831d626f7a8830ace032b3` | `ocrs`、`ocrs-cli`、`ocrs-capi` 0.14.0 | 2021 / 主 crate 未宣言 | 6 + 1 | 39 / 36 / 0 |
| `ocrs-cjk` | `2f72f76ac2152ee1112ee6b6e36048bab069f391` | `ocrs-cjk`、`ocrs-cjk-cli` 0.1.0 | 2021 / 1.84 | 5 + 2 | 0 / 43 / 1 |
| `pdfcraft` | `479fb61577d800e8be6c9f96c4818ea842348ed1` | `pdfcraft`、`pdfcraft-engine` ほか 0.23.1 | workspace 2024 / 1.95 | app 11 + 8、engine 34 + 4 | 970 / 25,331 / 3 |
| `rustpdf` | `f2684e7dcfd7eb8e965e87689eaf1a9bc48fc5f4` | `rustpdf`、内部 `pdf`、`pdf-ffi` 0.5.0 | 2021 / 1.82 | 1 / 18 / 1 | 459 / 850 / 38 |

MSRV は宣言値です。現在の依存解決や任意機能込みの実効 MSRV は **UNVERIFIED**。`unwrap` の件数から、外部入力で到達できる panic の数は判断できません。

## 構造編集

### `lopdf`

- **ライセンスと資産。** `LICENSE` は MIT。`assets/fonts/Montserrat-Regular.ttf` とテスト用 PDF・画像があります。個々のテスト資産の再配布条件は **UNVERIFIED**。
- **依存とモバイル。** デフォルトは `chrono-clock, rayon`。任意は `async, chrono, chrono-clock, embed_image, font_embedding, jiff, serde, time, wasm_js` と暗黙の任意依存。軽量構成は `default-features = false`。通常の編集経路は Rust のパーサー、圧縮、暗号で構成され、OpenSSL、FreeType、HarfBuzz の必須リンクは見当たりません。`load_mem` / `save_to` でアプリのファイルアクセス層から分離できます。
- **構造と暗号。** `src/reader.rs` にパース、`/Prev`、hybrid xref、xref・trailer の再構築、壊れたページツリーへの復旧経路。`src/writer.rs` に全体保存、`IncrementalDocument::save_to`、`save_modern`。object stream と xref stream の読み書きがあり、暗号化出力では object stream を抑止します。`src/encryption.rs`、`src/encryption/crypt_filters.rs`、`src/document.rs` に RC4、AES-128、AES-256 の読み書き。`src/linearization.rs` は線形化パラメータの読み取りです。`SaveOptions::linearize` を公開していますが、確認した `save_with_options` に線形化出力への分岐はありません。
- **編集と文字。** `src/processor.rs::delete_pages`、`examples/merge.rs`、`examples/rotate.rs` が出発点。分割、並べ替え、白紙挿入、crop、コンテンツの resize はページツリー、ページボックス、コンテンツ変換を使うアプリ側の実装項目です。`src/document.rs::get_page_annotations{,_mut}` と `src/creator.rs::remove_annot` で注釈辞書を操作できます。AcroForm の汎用 fill・外観再生成や領域の破壊的墨消しは **UNVERIFIED**。`src/parser_aux.rs::extract_text` と `src/encodings/cmap.rs` に抽出と ToUnicode 経路があります。日本語縦組みの読み順、既定 CJK CMap の網羅性、実用的な CJK サブセット生成は **UNVERIFIED**。
- **堅牢性と再利用。** 専用 fuzz harness は確認できませんでした。`tests/xref_reconstruction.rs`、`page_tree_rebuild.rs`、`decompression_bomb.rs`、`object_stream_limits.rs`、`incremental_document.rs` が有用です。**通常依存**で `Document::{load_mem,save_to,save_modern}` と `IncrementalDocument` を利用し、merge 例はページ以外の catalog・フォーム・リンク参照の保持をテストした上で**参照**します。

### `qpdf`

- **ライセンスと資産。** `LICENSE.txt` は Apache-2.0。`NOTICE.md` は Artistic-2.0 を選択できる旨も明記。同梱 `qtest` は Artistic-2.0、native AES の基礎となる Rijndael 実装は public domain と記載されています。テスト PDF の全件の再配布条件は **UNVERIFIED**。`fuzz/` と `OSS_FUZZ` 設定があります。
- **モバイルビルド。** NDK Clang と Xcode SDK で `libqpdf` を ABI ごとに静的ビルドする設計が可能です。`CMakeLists.txt` と `libqpdf/CMakeLists.txt` に静的ライブラリ、JPEG、zlib、native / OpenSSL / GnuTLS の選択があります。初期試作は `BUILD_STATIC_LIBS=ON`、`BUILD_SHARED_LIBS=OFF`、`USE_IMPLICIT_CRYPTO=OFF`、`REQUIRE_CRYPTO_NATIVE=ON` を出発点にし、対象アーキテクチャの zlib、libjpeg、C++ ランタイムをリンクします。CLI・テスト実行ファイルを避け、Android は Rust と同一の `.so`、iOS は静的アーカイブ側に取り込む構成です。CMake のホスト側探索とターゲット側依存の分離、iOS 実機・シミュレータの別 slice、NDK の C++ ランタイムが Rust 単体より重い部分です。
- **構造と暗号。** `libqpdf/QPDF_objects.cc::Objects::reconstruct_xref`、`QPDFWriter.cc`、`QPDF_linearization.cc` に復旧、object/xref stream 処理、線形化の生成・検査があります。writer は object stream を保持・展開・生成でき、`QPDF_encryption.cc` と C API の R2–R6 設定で RC4、AES-128、AES-256 の読み書きを扱います。確認した書き出しは全体再構成です。`lopdf` に対する実際の追加価値は、線形化出力、object stream の出力ポリシー、独立実装による再正規化、`qtest` の回帰コーパスです。どちらが多くの破損ファイルを救えるかは **UNVERIFIED**。
- **ページ・フォーム。** `QPDFJob.cc`、`QPDF_pages.cc`、`QPDFPageDocumentHelper.cc`、`QPDFPageObjectHelper.cc` にページ選択・コピー・回転などの組み立て経路。削除・並べ替え・分割はページ集合の再構成で扱えます。白紙や crop はページ辞書で構成でき、既存コンテンツをスケーリングする汎用 resize は **UNVERIFIED**。`QPDFAnnotationObjectHelper.cc` と `QPDFFormFieldObjectHelper.cc::{setV,generateAppearance}` は注釈・AcroForm の操作に使えます。文字抽出、CJK shaping・サブセット、領域墨消しのエンジンは確認できませんでした。
- **再利用。** **feature-gated dependency** として `include/qpdf/qpdf-c.h` の `qpdf_read_memory`、`qpdf_set_attempt_recovery`、`qpdf_init_write_memory`、`qpdf_write`、`qpdf_set_linearization` を薄い Rust ラッパーで利用。ページ組み立ては必要に応じ C++ helper を `extern "C"` で包みます。復旧結果の警告はアプリに返し、原本への上書きは回避する設計が適しています。

### `pdf_oxide`

- **ライセンス。** `LICENSE-MIT` / `LICENSE-APACHE` は MIT OR Apache-2.0。`NOTICE`、`deny.toml`、`src/fonts/assets/LICENSE-*` を確認。Droid Sans Fallback は Apache-2.0、Noto Emoji は OFL-1.1、DejaVu は別掲のライセンス。`tests/fixtures/vertical_cjk/ATTRIBUTION.md` とテスト用フォントの個別 `LICENSE` があります。`CLA.md` は貢献の広い再ライセンス権を定め、本文は CLA bot 運用前の DCO を記載しています。採用する HEAD のライセンスと、上流へ変更を提供する際の条件を個別に管理できます。
- **依存とモバイル。** デフォルトは `icc`（純 Rust `icc-qcms`）と `legacy-crypto`。任意機能は `logging`、`cjk-form-fonts`、`cjk-render-fallback`、`fips`、`icc-qcms`、`icc-lcms2`、`legacy-crypto`、`python`、`ocr-tract`、`ml`、`table-ml`、`ocr`、`gpu`、`wasm`、`wasm-ocr`、`wasm-ml`、`debug-span-merging`、`test-support`、`jpeg2000`、`rendering`、`system-fonts`、`signatures`、`tsa-client`、`barcodes`、`parallel`。C/native が増えるのは `icc-lcms2`、AWS-LC の `fips`、ORT の `ocr`、PDFium を使う `table-ml` など。`fips` と `legacy-crypto` は排他です。Rust core に `staticlib`、別途 `pdf_oxide_jni` と Swift バインディングがあり、バイト API を優先できます。一部編集経路は一時ファイルを利用し、`system-fonts` は端末上のフォント探索を伴います。
- **構造・編集。** `src/document.rs`、`src/xref.rs`、`src/objstm.rs` にパース、xref stream、object stream 読み取りと xref 再構築。object stream 書き出しの通常経路は **UNVERIFIED**。`src/editor/document_editor.rs::write_incremental` は追記保存を実装し、暗号化原本の追記を拒否します。`src/encryption/{handler,write_handler}.rs` で RC4/AES-128/AES-256 の読み書き。`src/writer/linearization.rs` にヒントテーブル等の部品がありますが、通常保存での完全な出力は **UNVERIFIED**。WASM の `linearize` オプションは reserved/no-op と明記されています。
- **ページ・文字・墨消し。** `src/api/pdf_builder.rs`、`src/editor/document_editor.rs`、`src/split_bookmarks.rs` に結合、抽出・分割、削除、回転、MediaBox/CropBox 変更。並べ替え・任意位置への白紙挿入・ページ内容ごとの resize の一貫した公開経路は **UNVERIFIED**。`src/annotations.rs` と `src/writer/annotation_builder.rs` に注釈読み書き、`DocumentEditor::set_form_field_value` にフォーム fill。`src/extractors/text.rs` と `src/fonts/cmap.rs` に ToUnicode/CMap、`tests/fixtures/vertical_cjk` に縦組み資料。`src/fonts/font_subsetter.rs`、フォームの CJK フォールバック埋め込みを確認しました。`DocumentEditor::apply_redactions_destructive` は `src/redaction/` の text/image/path prune と sanitize を使う経路です。注釈・外観を作る経路とは別に呼び出す必要があります。すべての XObject とリビジョン履歴に対する除去保証は **UNVERIFIED**。
- **OCR と再利用。** `src/ocr/` に認識パイプライン。`scripts/setup_ocr_models.sh` は Hugging Face の `deepghs/paddleocr`、`monkt/paddleocr-onnx`、PaddleOCR リポジトリの辞書を参照します。`.models/` に辞書、`models/` に案内があり、正確な配布対象 ONNX・辞書のライセンスは **UNVERIFIED**。`fuzz/Cargo.toml` に parse harness。**feature-gated dependency** で `DocumentEditor::set_form_field_value` または `apply_redactions_destructive` を用途別に試し、同じ原本を二つのエンジンで順次保存する構成は互換性を評価してから選びます。

### `oxidizePdf`

- **ライセンスと資産。** `LICENSE` は MIT。`oxidize-pdf-core/src/text/{cmap_resources,pdf_encoding_licenses,font_program_licenses}` に Adobe の PDF mapping/CMap・encoding データ、Apache-2.0 テキスト、FontTools・Fontations のライセンス。`tests/fixtures/writer_resources/LICENSE-OFL.txt` と `tests/fixtures/text_contracts/` に CJK・フォント契約テスト用の個別ライセンスがあります。`test-pdfs/` の Source Sans 3、Source Han Sans SC、Roboto と PDF コーパス全件の個別再配布条件は **UNVERIFIED**。
- **依存とモバイル。** デフォルトは `compression, external-images`。任意は `verbose-debug, ocr-tesseract, ocr-full, performance, real-pdf-tests, multilingual-fixtures, internal-testing, signatures, semantic, unstable-spi, language-detection, rayon, token-bench, tiktoken`。通常の圧縮・画像経路は Rust。Tesseract 機能は `rusty-tesseract` と PATH 上の実行ファイルが前提で、`src/verification/validators.rs` の qpdf/veraPDF/Acrobat/pdftk 呼び出しもデスクトップ向けです。Tesseract の `traineddata` の版、取得元、ライセンスは **UNVERIFIED**。
- **構造と編集。** `src/parser/document.rs`、`parser/object_stream.rs`、`writer/object_streams.rs`、`src/document.rs::enable_xref_streams` にパースと object/xref stream 処理。`src/writer/` の incremental 系と `examples/incremental_form_update.rs` に追記経路。`src/recovery/repair.rs` に復旧。`src/encryption/standard_security.rs` と `src/document/encryption.rs` に Standard Security と RC4/AES の処理があり、各 revision の read/write 相互運用性は **UNVERIFIED**。線形化出力も **UNVERIFIED**。
- **ページ・文字・墨消し。** `src/operations/semantic_preservation.rs::{merge_pdfs_lossless,split_pdf_lossless}`、`operations/page_extraction.rs` に選択ページの再構成があります。削除・並べ替え・白紙挿入・回転・crop・内容 resize の公開 API 対応範囲は **UNVERIFIED**。`src/parser/document.rs::get_page_annotations`、`src/annotations/`、`src/forms/` に読み書きとフォーム処理。`src/text/{extraction_cmap,encoding_cmap}.rs`、`cmap_resources/`、`vertical_metrics_tests.rs` に ToUnicode・既定 CMap・縦メトリクス。`src/text/fonts/{truetype_subsetter,cff_subsetter}.rs` にフォントのサブセット処理。`SemanticRedactor::redact_irreversible` は `redact` とは別の入口で、履歴・画像・共有リソースまで含む除去保証は **UNVERIFIED**。
- **堅牢性と再利用。** `fuzz/Cargo.toml` にパース・文字抽出。`test-corpus/`、`test-pdfs/`、writer/reader の契約テストが充実しています。**参照**として `operations/semantic_preservation.rs` の catalog・意味情報保持と分割計画、`text/cmap_resources/` の縦組みテスト設計を利用できます。CMap データを直接再配布する場合は付属の Adobe 通知も対象です。

### `harumi`

- **ライセンスと依存。** `LICENSE-MIT` / `LICENSE-APACHE` は MIT OR Apache-2.0。`src/agl/LICENSE-adobe-glyph-list.txt`、`src/cjk_cid/LICENSE-adobe-cmap-resources.txt` は個別条件。`standard-fonts` の Foxit 標準代替フォントには `fonts/standard/LICENSE` の BSD-3-Clause 条件があります。`tests/fixtures/NotoSansJP-Regular.ttf` と WASM デモの Hack フォントの、この checkout における個別再配布条件は **UNVERIFIED**。
- **モバイル。** デフォルトは空。任意は `draw, image, ocr, flow, html, digital-signature, json, svg, render, jpx, jbig2, standard-fonts, render-full`。中心は `lopdf`、`skrifa`、AES。描画は `tiny-skia`、署名は RustCrypto 系。`jpx` / `jbig2` はマニフェストの注記で Rust 1.92 を要求します。`save_to_bytes` がありコアを移植しやすい構成です。`ocr` は OCR 結果を扱う機能として使えます。認識用の同梱重みと再配布条件は **UNVERIFIED**。
- **レイアウト保持置換。** `src/document/page.rs::replace_text_preserve_font` は直前の `Tf` を追い、既存フォントの ToUnicode を使って新文字を符号化します。必要な字がサブセットに無い場合は早期にエラーを返します。`src/replace_engine.rs` は `Tj` / `TJ` を glyph と kerning の列として扱い、演算子の途中や複数演算子に渡る一致を置換し、`TJ` の補正で後続位置を保ちます。`replace_text_preserve_font_opts` は幅フィット、横倍率、フォント縮小の設定を持ちます。`replace_text_resubset` は元の非サブセットフォントを受け取り、`src/resubset.rs` で共有フォントを再サブセットし、該当する各ページを再符号化します。対応は `CIDFontType2` ＋ `/CIDToGIDMap /Identity`。混在フォントや縦組みの置換品質は **UNVERIFIED**。
- **その他の機能。** `src/document/mod.rs` に lopdf を使うパース・全体保存、結合、挿入、並べ替え、回転、AcroForm fill、ページコンテンツ・リソース修復。`src/document/page.rs` に crop、`resize_page_with_content`、注釈の作成。削除・分割の公開 API の全範囲、ネイティブの追記書き出し・線形化出力、object/xref stream の独自書き出し制御は **UNVERIFIED**。暗号は `set_encryption` と `set_encryption_aes256`、および下層の `lopdf`。harumi の表 API での各 RC4/AES revision の往復は **UNVERIFIED**。`src/extract.rs`、`src/cjk_cid/`、`src/font/subset.rs` は CJK 抽出・埋め込みの実装。`PageHandle::redact` は黒い `/Redact` 注釈を作成し、下の本文や画像を保持します。
- **成熟度と再利用。** 1.28.0。`tests/replace.rs`、`e2e_noto_jp.rs`、`e2e_ttc.rs`、`extract_japan1_no_tounicode.rs`、`fit_and_collision.rs` を確認。専用 fuzz harness は未確認。**feature-gated dependency** で `PageHandle::{replace_text_preserve_font,replace_text_resubset,add_invisible_text_runs}` を試すのが妥当です。特に既存の日本語 PDF を翻訳・訂正する機能に向きます。

### `pdf`（pdf-rs）

- **ライセンスと依存。** ルート `LICENSE` は MIT。`files/` にコーパスがあり、個別の再配布条件は **UNVERIFIED**。`pdf/Cargo.toml` は `sync, cache` が既定、`mmap, dump` が任意。`mmap` は `memmap2`、`dump` は `tempfile`。aarch64 用 `zune-jpeg` の設定があり、必須の OpenSSL、FreeType、HarfBuzz は見当たりません。メモリ backend を利用する構成がモバイル向きです。
- **構造。** `pdf/src/file.rs` の `Storage::save` / `File::rebuild` に追記・全体再構築、`parser/parse_xref.rs` に xref stream、`file.rs` に圧縮オブジェクト処理と object stream の再構築設定、`repair.rs` と `rebuild_object_offsets` に復旧。`pdf/src/crypt.rs::Decoder` に RC4/AES-128/AES-256 復号。RC4 primitive や AES 暗号化演算の存在だけでは、暗号化 PDF の作成を確認できないため、書き出し側は **UNVERIFIED**。
- **編集と文字。** 型付きページ・注釈・フォームを調べる用途に向きます。`examples/` にページ抽出、`pdf/src/object/types/page.rs` に CropBox 読み取り。要求されたページ編集一式、注釈書き込み・AcroForm fill、破壊的墨消し、線形化出力は **UNVERIFIED**。`pdf/src/font.rs::{to_unicode,write_cmap}` と `pdf/src/encoding.rs` に Unicode/CMap と `Identity-V` の認識があります。縦組みの読順、CJK サブセット、文書全体を順に抽出する高水準 API は **UNVERIFIED**。`pdf_extract/src/lib.rs` で確認できた具体的な再利用候補は画像抽出です。
- **堅牢性と再利用。** `pdf/fuzz/Cargo.toml` に `parse` と `overflow`。**通常依存または参照**で `pdf/src/font.rs::to_unicode` と `pdf_extract/src/lib.rs::ExtractedImage::to_rgba8` を利用。主編集エンジンのパーサーと結果を比較する用途にも適しています。

## 生成

### `krilla`

- **ライセンスと資産。** `LICENSE_MIT` / `LICENSE_APACHE` は MIT OR Apache-2.0。`crates/krilla/icc/LICENSE` は CC0-1.0。`assets/fonts/` と `assets/svg_fonts/` に CJK を含むテスト・描画参照用フォントがあり、OFL、Apache-2.0、MIT、DejaVu 等の別通知があります。全サンプル資産の再配布条件は **UNVERIFIED**。この HEAD の `pdf-writer`、`subsetter`、`xmp-writer` と任意の `hayro-write` は git rev 指定です。
- **依存とモバイル。** 既定は `raster-images, simple-text`。任意はそれらに加えて `comemo, rayon, pdf`。画像コーデック、`harfrust`、`skrifa`、`subsetter` は Rust 側。通常の生成 API に外部プロセスやシステムフォント探索は不要で、アプリがフォントバイトを渡せます。
- **生成。** `crates/krilla/src/page.rs`、`surface.rs::{draw_image,draw_text,draw_glyphs}`、`text/font.rs`、`serialize.rs` が主要経路。空ページ、画像配置、埋め込みフォントの shaping・サブセット、リンク等の注釈・widget を生成できます。`pdf` feature は既存ページの埋め込みに使えます。既存文書の一般編集、インクリメンタル保存、暗号、修復、墨消し、線形化、縦組みの round trip は **UNVERIFIED**。`src/content.rs` で確認できたテキスト描画モードは Fill、Stroke、FillStroke。専用の不可視文字 API は確認できませんでした。
- **堅牢性と再利用。** 専用 fuzz harness は未確認。`tests/`、`refs/`、CJK フォントと生成参照 PDF が比較材料です。**通常依存**でページ・画像・通常文字の生成に使用。OCR の `3 Tr` は下層 writer か別経路を評価します。透明度ゼロを試す場合は検索、選択、コピーを対象ビューアで確認する必要があります。

### `printpdf`

- **ライセンスと依存。** ルート `LICENSE` は MIT、crate の宣言は `MIT AND BSD-3-Clause`。`third_party/foxit-fonts/LICENSE` は PDFium Authors の BSD-3-Clause で、`include_base_fonts` が埋め込みを有効にします。`src/res/sRGB-v4.icc.LICENSE.txt`、Roboto の例用ライセンス、Noto Sans JP 等の例・テスト資産があります。サンプル資産の条件はファイル単位で確認が必要です。
- **モバイル。** 既定は `html`。任意は `text_layout` と hyphenation 系、`html_hyphenation_all`、`html_multithreaded`、`svg`、`include_base_fonts`、`images`、`js-sys`、`gif/jpeg/png/pnm/tiff/bmp/ico/tga/hdr/dds/webp`、`rayon`。既定の HTML は `azul-*` とフォント探索を持ち込むため、空ページ・画像・OCR では `default-features = false` と必要なコーデックから始められます。`text_layout` は `rust-fontconfig` を含みます。`allsorts` は Rust のフォント処理。システム依存まで含めたモバイルリンクは **UNVERIFIED**。
- **機能。** `src/lib.rs::PdfDocument::{parse,with_pages,save,extract_text}` と `src/ops.rs::PdfPage::extract_text` にパース・ページ生成・再シリアライズ・文字抽出。`src/serialize.rs` にフォント/文字/描画演算の出力、`src/graphics.rs::TextRenderingMode::Invisible` は `3 Tr` に対応します。Noto Sans JP の例と TTF/CFF サブセットテストがあります。既存 PDF の arbitrary round trip、incremental、暗号の読み書き、object/xref stream の独立制御、AcroForm fill、縦組み抽出、線形化、破壊的墨消し、破損修復は **UNVERIFIED**。
- **堅牢性と再利用。** 専用 fuzz harness は未確認。`tests/` の mock CFF/CID、variable fonts、Arabic、Mongolian が有用です。**feature-gated dependency** で `Op::SetTextRenderingMode { mode: TextRenderingMode::Invisible }`、`PdfDocument::add_font`、`with_pages` を使えば、画像に検索可能な文字を重ねる生成経路を構築できます。

## OCR

| 項目 | `ocrs` | `ocrs-cjk` |
|---|---|---|
| コードのライセンス | `LICENSE-MIT.txt` / `LICENSE-APACHE.txt`、MIT OR Apache-2.0 | 同左 |
| デフォルトと任意機能 | 既定 `export-wasm, onnx`、任意 `rten`。RTen 0.28、Rayon | 既定 `export-wasm, rten`、任意 `onnx`。RTen 0.24、native Rayon。CLI は既定 `onnx` |
| 実装 | `ocrs/src/lib.rs::OcrEngine` の `prepare_input → detect_words → find_text_lines → recognize_text`。認識 alphabet と decode method を設定可能 | 同じ入口に加え、`recognition.rs` の CTC、`cjk_text.rs` の CJK 処理、CLI の CJK モデル選択。`layout_analysis.rs` の行グルーピングから、日本語縦書きの列順・ルビ精度までは確認できません |
| 重みの取得元 | `ocrs-cli/src/main.rs` と `ocrs/examples/download-models.sh` が `ocrs-models.s3-accelerate.amazonaws.com` の `text-detection.onnx` / `text-recognition.onnx` を使用 | `ocrs-cli/src/main.rs` は英語系の同 S3 `.rten`、CJK は Hugging Face `marsena/paddleocr-onnx-models` の `PP-OCRv5_server_det_infer.onnx` / `PP-OCRv5_server_rec_infer.onnx` |
| 重みの条件 | 同一 URL の ONNX 2 点を `pdfcraft/ATTRIBUTION.toml` が **CC-BY-SA-4.0** と明記し、上流モデルカードのコミットを記録。実際に取得・固定するバイナリとの照合は **UNVERIFIED** | `.rten` と第三者変換 PP-OCRv5 ONNX の正確な重みライセンス・来歴は **UNVERIFIED**。`models/` に認識設定とテスト画像があり、重みのライセンス文は確認できませんでした |
| モバイルと堅牢性 | 純 Rust 推論を in-process で使う候補。CLI のダウンロード・キャッシュをアプリのモデル管理から外せます。`tools/test-e2e.py` とライブラリ内テスト。専用 fuzz は未確認 | RTen で対象 ONNX をロードできる feature を明示します。`models/test_cjk.png` と `test_zh.png` がスモーク入力。専用 fuzz は未確認。実機の速度、ピーク RAM、日本語縦書きの精度は **UNVERIFIED** |

両者の再利用は **feature-gated dependency** で `OcrEngine` に限定し、`recognize_text` の座標付き結果をアプリ共通型に変換するのが自然です。PDF の描画、既存テキスト抽出、構造編集、検索レイヤー書き出しはそれぞれ別の PDF 処理です。

## 参照アプリと独立エンジン

### `pdfcraft`

**レンダリング系と編集系の両方に再利用できる実装があります。** この HEAD では `vendor/lopdf` と、Hayro 系・Vello 系のコードや依存を組み合わせています。完全な独自 PDF スタックという説明より、この依存境界の方が採用判断に役立ちます。スター数はローカルから確認できず **UNVERIFIED**。

`crates/` の全 33 ディレクトリは `a11y`, `annot`, `audit`, `automation`, `compare`, `content`, `cos`, `create`, `crypt`, `edit`, `engine`, `export`, `filters`, `fonts`, `forms`, `geom`, `js`, `measure`, `model`, `ocr`, `optimize`, `oracle`, `organize`, `platform`, `prc-render`, `preflight`, `print`, `redact`, `render`, `sign`, `testkit`, `ui-egui`, `xfa`, `xfdf` です。

| 実装箇所 | 確認した内容と再利用方法 |
|---|---|
| `crates/geom/src/lib.rs`、`crates/content/`、`crates/filters/` | 矩形・回転型、PDF コンテンツ、フィルタ処理。`geom` が最も切り出しやすく、後二者も UI から独立した候補。**固定した git/workspace 依存**として試作し、単独公開状況と workspace 外での依存解決は **UNVERIFIED** |
| `crates/cos/`、`vendor/lopdf/`、`crates/engine/src/session/save.rs`、`crates/optimize/src/lib.rs` | パースと構造の下層、復旧記録、追記/全体保存、object stream の保存制御。xref stream と暗号は下層を含む構成。`crates/crypt/` に暗号層があり、RC4/AES-128/AES-256 のアプリ経由の全組み合わせは **UNVERIFIED**。線形化出力も **UNVERIFIED** |
| `crates/organize/src/lib.rs`、`import/combine.rs` | ページの結合・分割、回転、削除、白紙挿入。並べ替え、ボックス編集はページ整理・UI に実装箇所があり、コンテンツまで変える resize の全範囲は **UNVERIFIED**。`insert_blank_page` と `split` は**参照**または `cos` と組み合わせた依存候補 |
| `crates/annot/src/{create,modify,lookup}.rs`、`crates/forms/src/{read,values,appearances}.rs` | 注釈の読み書き、ウィジェット・フィールド値・外観。**参照**で値・外観・フィールド木の更新を対応づける |
| `crates/render/src/raster/`、`crates/render/src/text/{device,layout,order,search}.rs` | Hayro 系の PDF 演算解釈と Vello 系の描画経路、文字位置の収集、行・読み順・検索の組み立て。CMap、代替字形、合成フォントの処理を持つ。日本語縦組み、CJK サブセット出力の対応範囲は **UNVERIFIED**。まずは**参照** |
| `crates/edit/src/text/{interp,rewrite,fallback}.rs`、`text_regions/grouping.rs` | 既存演算の解釈、行や領域へのグルーピング、内容ストリームの再構成と代替フォント。選択・ヒットテストとストリーム書き換えをつなぐ**参照**実装 |
| `crates/redact/src/lib.rs::apply`、`verify/snapshot.rs::prove_saved`、`crates/audit/src/lib.rs::audit_redactions` | 真の墨消しを実装。本文、パス、画像、Form、注釈、タグや関連メタデータの除去・検査を扱い、共有 JBIG2 データ等を安全に処理できない条件では拒否する経路があります。保存済み出力の検査まで含めた**参照**候補 |
| `crates/ocr/src/{ocrs,merge,tiles,tesseract}.rs` | Ocrs、タイル処理、`rover_merge`、Tesseract 外部実行。タイル境界と認識結果の統合は**参照**。英語モデルは上記 CC-BY-SA-4.0 の ONNX 2 点。追加モデルの `license` は manifest で扱いますが、個々の配布バイナリは **UNVERIFIED** |

- **ライセンス台帳。** `LICENSE-MIT` / `LICENSE-APACHE` は MIT OR Apache-2.0。`ATTRIBUTION.md` / `ATTRIBUTION.toml` は資産、著者、条件、出所、用途を記録し、外部取得モデルと `craft-i18n` も扱います。`LICENSES.toml` は同梱通知文と依存経由の資産の台帳で、Adobe CMap、ICU/Unicode、egui の Hack・Ubuntu・絵文字、Hayro の Foxit と ICC/CGATS、PRC 等を列挙。Inter、JetBrains Mono、Dancing Script は OFL-1.1、Lucide は ISC AND MIT。ArtCraft のブランド資産には `LicenseRef-Storyteller-Trademark` の制限があります。
- **ベンダーと依存。** `vendor/` は `edit-session`, `egui-wgpu`, `lopdf`, `vello_common`, `vello_cpu`, `winit`。`lopdf` は MIT、`winit` の同梱テキストは Apache-2.0、他の確認したパッチは MIT/Apache の両文書を収録。`deny.toml` は MPL-2.0 を許容し、フォントとモデル等に個別例外を置いています。`pdfcraft-engine` と app に専用 `[features]` はなく、CLI と `automation` の既定は `mcp`。アプリ全体は eframe/egui、wgpu、Wayland/Windows/macOS、外部 OCR・印刷を含みます。
- **モバイルと堅牢性。** デスクトップ app と WASM app を確認しました。vendored winit に iOS/Android 条件があっても、PdfCraft アプリの両ターゲット対応は **UNVERIFIED**。ヘッドレスの小さい crate からの再利用が現実的です。`crates/{filters,js,ocr,preflight,redact}/fuzz` と描画差分・生成フィクスチャがあります。少数の実体 PDF だけではテスト規模を表せません。

### `rustpdf`（`civilian7/rustpdf`）

- **ライセンスと資産。** `LICENSE` は MIT。`NOTICE`、`assets/fonts/LICENSE.txt`、`assets/icc/LICENSE.txt` によると、ランタイムの Roboto は Apache-2.0、埋め込み sRGB ICC は CC0-1.0、サイトの Schibsted Grotesk は OFL-1.1。`deny.toml` は許容ライセンスを列挙。`corpus/` とテスト PDF の出所・再配布条件の全件照合は **UNVERIFIED**。
- **依存とモバイル。** `bindings/rust` は `libloading` を使う Rust 向け FFI ローダー。直接組み込む候補は `crates/pdf` か `crates/ffi`。`pdf-ffi` は `cdylib, staticlib, rlib` を出力し、`cbindgen` はホスト側のビルド依存です。コアは RustCrypto、`rustybuzz`、`subsetter`、`tiny-skia` 等を使い、必須の OpenSSL/FreeType/HarfBuzz は見当たりません。Swift リリース workflow は iOS 実機とシミュレータのターゲットを列挙。Android の CI・実機は **UNVERIFIED**。主要 3 crate に専用 `[features]` は確認できませんでした。
- **構造・編集・文字。** `crates/parser/src/{xref,crypt}.rs` に xref stream、圧縮オブジェクト参照、復号。`crates/writer/src/lib.rs::set_object_streams` と `crates/pdf/src/edit.rs::to_bytes_incremental` に圧縮書き出しと追記。`crates/pdf/src/encrypt.rs` で RC4-128、AES-128、AES-256/R6 の書き出しを確認。`EditableDoc` に rotate/delete/reorder/merge、AcroForm fill・flatten、注釈処理。白紙挿入・分割・crop/resize を含む公開 API の網羅性、広範な破損復旧と線形化は **UNVERIFIED**。`crates/pdf/src/extract.rs` は ToUnicode を読み、`crates/fonts` と `edit.rs` は shaping・サブセット・ToUnicode 出力を持ちます。縦組み読順や広い Adobe CMap フォールバックは **UNVERIFIED**。
- **墨消しと堅牢性。** `crates/pdf/src/{edit,redact}.rs` は領域と演算を突き合わせて除去し、デコードできない対象でエラーを返す経路があります。旧リビジョンや全共有オブジェクトまで含めた保証は **UNVERIFIED**。`crates/pdf/tests/{redact,redact_dump}.rs` とレンダリング回帰テストを確認。専用 fuzz harness は未確認。**参照**または**固定した git 依存**で `EditableDoc::{to_bytes_incremental,redact}` を比較し、モバイルでは `bindings/rust` の動的ロード経由よりコア crate か静的 C ABI が適しています。

## 採用判断

1. **構造編集は `lopdf` を主、`qpdf` をフォールバックにする。** `lopdf` のバイト入出力、ページ辞書操作、全体・追記保存で初期機能を実装できます。`qpdf` は難しい破損の独立した復旧経路と線形化出力に割り当てます。破損 PDF の救済率は同一コーパスで比較するまで **UNVERIFIED**。フォームと墨消しが必須なら `pdf_oxide` の API を先に検証し、墨消しの保存テストでは旧 revision、添付、注釈、隠れた文字、共有リソースの残存も確認します。
2. **空 PDF と画像→PDF は `krilla`。初期の検索可能 OCR レイヤーで明示的な `3 Tr` が必要なら `printpdf` を選ぶ。** `krilla` の画像・フォント生成は軽い構成にしやすく、`printpdf` には不可視の PDF text rendering mode があります。OCR 出力はページの回転と crop を含めて画像座標から PDF 座標へ変換し、埋め込み可能な日本語フォントと ToUnicode を用います。`printpdf` の OCR 出力で、日本語の検索・選択・コピー、縦書きの順序が OS ビューア間で一致するかは **UNVERIFIED**。既存のスキャン PDF を保持したままレイヤーを足す場合は、`harumi::PageHandle::add_invisible_text_runs` も候補です。
3. **日本語 OCR は iOS の Apple Vision、Android の Google ML Kit を最初の実機比較対象にする。** 両者の日本語対応の詳細、縦書き・ルビ、オフライン提供形態、SDK 条件、対応 OS はこの checkout からは **UNVERIFIED**。Flutter 側に認識器の差を閉じ込め、Rust へ文字列・矩形または四角形・順序・信頼度を渡すと、後から `ocrs-cjk` やデスクトップ認識器を追加できます。`ocrs-cjk` は共通 Rust バックエンド候補ですが、モデルの再配布条件と端末上の精度・RAM が採用条件です。標準 `ocrs` の既定モデルによる日本語品質も **UNVERIFIED** です。
4. **配布前のライセンス確認は、実際に同梱するバイナリと資産で行う。**
   - **OCR 重み。** Ocrs の ONNX 2 点には CC-BY-SA-4.0 の表示があります。第三者変換の PaddleOCR ONNX、旧 `.rten`、辞書、Tesseract `traineddata` は、取得先・版・ハッシュ・ライセンスが一致するものを確定する必要があります。
   - **フォント・CMap・ICC。** Foxit の BSD 通知、OFL の各フォント、Adobe CMap/AGL、DejaVu、ICC の個別条件を、アプリに組み込む資産と生成 PDF に埋め込む資産の両方で確認します。テスト PDF・サンプルフォントの出所が **UNVERIFIED** のものは出荷資産から外すのが妥当です。
   - **依存・ネイティブ SDK。** 調査した主コードの LICENSE に GPL/LGPL/AGPL の必須条件は確認できませんでした。最終 feature graph、qpdf のネイティブ依存、任意の ORT/PDFium/LCMS2、各 OCR SDK・配布バイナリの条件は **UNVERIFIED**。PdfCraft の MPL-2.0 許容と asset 例外は、実際に選んだ依存・ファイルに照らして判断します。
   - **CLA・ブランド・商用条件。** `pdf_oxide` の CLA/DCO は上流へ貢献する際に確認する項目。PdfCraft の制限付きブランド素材は再利用候補から外します。選んだ feature と配布物について、広告付きストア配布に追加の商用契約が必要かどうかは **UNVERIFIED** です。