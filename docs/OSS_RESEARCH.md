# OSS 調査・再利用台帳（OSS_RESEARCH）

最終更新: 2026-12-09 / 状態: **調査中**

ルール
- README や過去の AI の調査結果を事実として扱わない。**ソースコード・LICENSE 原文・ビルド結果・テスト結果**で確認したものだけを「確認済」とする。
- 確認できなかったものは `未確認` と明記する。
- 調査用クローンはリポジトリ外（`../pdf-no-app-oss/`）。信頼しないデータとして扱い、そこから任意のビルドスクリプトを実行しない（実行する場合は lab の PoC として隔離環境/CI で行う）。

## 1. 候補の実在・更新状況（2026-12-09、GitHub API と shallow clone で確認）

| リポジトリ | 実在 | ライセンス（LICENSE原文） | 最終push | ★ | 調査時 HEAD |
|---|---|---|---|---|---|
| espresso3389/pdfrx | ○ | MIT | 2026-12-08 | 288 | a3c2ac71511f |
| ajrcarey/pdfium-render | ○ | API表示 NOASSERTION → 原文確認は §3 | 2026-12-06 | 733 | 96a0c474791 |
| LaurenzV/hayro | ○ | Apache-2.0（API） | 2026-12-07 | 912 | bcb55ec0088 |
| pdfium.googlesource.com/pdfium | ○（バイナリ配布 bblanchon/pdfium-binaries を調査） | BSD-3 系＋third_party（§3） | — | — | pdfium-binaries af6beb52e29 |
| J-F-Liu/lopdf | ○ | MIT | 2026-12-08 | 2303 | b3acd079ccf |
| qpdf/qpdf | ○ | Apache-2.0 | 2026-12-05 | 5648 | ef1d5e746ff |
| yfedoseev/pdf_oxide | ○ | MIT/Apache-2.0（ルートに両方） | 2026-12-08 | 1225 | a0dc2545596 |
| bzsanti/oxidizePdf | ○ | MIT（API） | 2026-12-08 | 200 | c6e2ba63583 |
| kent-tokyo/harumi | ○ | MIT/Apache-2.0（ルートに両方） | 2026-12-06 | 11 | 894838d7b0f |
| pdf-rs/pdf | ○ | MIT | 2026-12-02 | 1737 | db167649469 |
| storytold/pdfcraft | ○ | MIT/Apache-2.0 | 2026-12-08 | 22773 | 479fb61577d |
| camwooloo/Aurora-PDF | **×（404）** | — | — | — | 同名の別リポジトリは存在するが指示のものとは別物のため対象外 |
| JuanSoFly/Ferrous | ○ | MIT | 2026-12-08 | 15 | 4f35b717773 |
| rustpdf/rustpdf | **×（404）** | — | — | — | 代替として civilian7/rustpdf（MIT 表示）を調査 f2684e7dcfd |
| LaurenzV/krilla | ○ | Apache-2.0（API） | 2026-12-08 | 511 | 9a6052845fc |
| fschutt/printpdf | ○ | MIT | 2026-12-05 | 1200 | 8b3d5058fd9 |
| robertknight/ocrs | ○ | Apache-2.0（API） | 2026-12-01 | 1932 | c35641bbcd5 |
| kent-tokyo/ocrs-cjk | ○ | Apache-2.0（API） | 2026-06-26 | 3 | 2f72f76ac21 |
| fzyzcjy/flutter_rust_bridge | ○ | MIT | 2026-12-07 | 5506 | 721834210f6 |
| cunarist/rinf | ○ | MIT | 2026-11-22 | 2811 | 39c259b89a2 |
| bblanchon/pdfium-binaries | ○ | MIT（ビルドスクリプト。PDFium 本体は別） | 2026-12-08 | 1534 | af6beb52e29 |

（★・日付は 2026-12-09 時点の API 値。HEAD は shallow clone 時点。）

## 2. ソース調査の要約（2026-12-09 第1回）

詳細: [research/2026-12-09-render-and-bridge.md](research/2026-12-09-render-and-bridge.md)、[research/2026-12-09-edit-generate-ocr.md](research/2026-12-09-edit-generate-ocr.md)（Codex 調査、Claude レビュー・一部スポット確認）。**ビルド・実行による検証はまだ行っていない**（P01/P02/P03 で実施）。

### 2.1 描画（P01 関連）
| 候補 | 要点（ソースで確認） | 懸念 |
|---|---|---|
| pdfrx 3.5.0 (MIT) | PDFium chromium/8125 を固定取得。Android/Windows は native-assets hook で `.so`/`.dll`、iOS/macOS は `PDFium.xcframework`（動的 framework）。部分描画・テキスト・検索・リンク・協調キャンセル（`FPDF_RenderPage_Continue`）・Isolate ワーカー・`assemble()`/`encodePdf()` によるページ組み替え保存あり | 注釈作成・フォーム入力保存の公開APIは未確認。Rust から同じ PDFium を触るには pdfrx の C ゲート（既定無効）への参加が必要 → **Rust から PDFium を直接呼ばない**のが前提 |
| pdfium-render 0.9.8 (MIT OR Apache-2.0、LICENSE.md 原文で確認) | PDFium は同梱しない。動的ロード（libloading）または `static` feature で静的リンク（iOS 向け `PDFIUM_STATIC_LIB_PATH_<target>`）。`thread_safe` はグローバル Mutex で直列化。注釈作成・テキストフォーム値・テキストオブジェクト変更・保存 API あり | iOS/Android の ABI ごとのバイナリ管理、タイル・検索・選択 UI を自前実装 |
| hayro 0.10.0 (MIT OR Apache-2.0) | 純 Rust（vello_cpu）。Type3・CID・シェーディング・ブレンド・JBIG2・JPX・暗号(R2-6)対応。`hayro` 本体は `forbid(unsafe_code)`。MSRV 1.92 | isolated/knockout 透過グループに既知の制限。テキスト選択・検索の完成 API なし。互換性は実測が必要 |
| pdfium-binaries (MIT のビルドスクリプト) | 各OS向け PDFium バイナリ。`steps/08-licenses.sh` が third_party ライセンス収集 | 配布物に PDFium・FreeType(FTL)・libjpeg-turbo・OpenJPEG・lcms・ICU・zlib・Abseil の通知を同梱する工程が必要 |

### 2.2 Flutter↔Rust（P03 関連）
- flutter_rust_bridge: HEAD は 2.14.0-beta.2（安定版の選定は P03）。codegen、Stream、opaque handle。`Vec<u8>` のコピー回数は codec 依存で要実測。
- rinf 8.11.0: **保守モード告知（2026-11-22）**。新規採用の第一候補から外す。
- Ferrous（MIT）: FRB 2.11.1 + pdfium-render 0.8.37 で B 案を Android 実装した参考例。

### 2.3 構造編集・生成・OCR（P02/P07/P08 関連）
| 候補 | 要点 | 位置づけ（暫定） |
|---|---|---|
| lopdf 0.48.0 (MIT) | 純 Rust。xref/ページツリー再構築、追記保存、object/xref stream、RC4/AES 読み書き。C 依存なし。線形化出力は未実装（原文で確認） | **構造編集に採用** |
| qpdf 12.4.3 (Apache-2.0) | C++。復旧・線形化出力・fuzz/OSS-Fuzz。モバイルは静的ビルドが必要 | 破損修復・線形化のフォールバック（feature-gated） |
| pdf_oxide 0.3.78 (MIT OR Apache-2.0) | フォーム fill、破壊的墨消し API、CJK サブセット。依存多い・unsafe 多め・CLA | フォーム/墨消しの比較候補 |
| harumi 1.28.0 (MIT OR Apache-2.0) | lopdf ベース。日本語のレイアウト保持置換、不可視テキスト追加 | 既存文字編集（P07）・OCR レイヤーの候補 |
| krilla 0.8.2 (MIT OR Apache-2.0) | 生成（画像・shaping・サブセット）。純 Rust | 白紙PDF・画像→PDF の第一候補 |
| printpdf 0.13.1 (MIT AND BSD-3-Clause) | 不可視テキスト（`3 Tr`）あり | OCR テキストレイヤーの候補 |
| ocrs / ocrs-cjk | コードは MIT/Apache。**ocrs の既定モデルは CC-BY-SA-4.0 表示**、ocrs-cjk の PaddleOCR 変換モデルの来歴は未確認 | OCR は OS 標準（Vision / ML Kit）を先に評価 |
| pdfcraft 0.23.1 (MIT OR Apache-2.0) | vendored lopdf + hayro/vello 系。真の墨消し（redact + 保存後検証）、注釈・フォーム外観、テキスト読み順・検索の実装 | **参照実装**（ブランド資産は除外） |
| civilian7/rustpdf 0.5.0 (MIT) | 追記保存、暗号書き出し、墨消し、AcroForm | 参照 |
| oxidizePdf 5.7.0 (MIT) / pdf-rs 0.10.0 (MIT) | 構造保持の結合/分割、CMap 資源 / 型付き読み取り、fuzz あり | 参照・比較用 |

### 2.4 暫定の設計方針（P01〜P03 で検証して ADR 化）
- 初期リリースは **A案（pdfrx が PDFium を所有）＋ Rust は PDFium を使わない構造編集（lopdf）** が有力。Rust の編集結果は新しい revision として pdfrx 側で開き直す。
- 注釈・フォーム編集で Rust の一元管理が必要と判明したら B 案へ移行できるよう、Rust 側は `PdfEditor` trait の背後に置く。
- hayro は P01 で互換性を実測し、補助エンジン（サムネイル・検証・デスクトップ）候補として評価する。

## 3. 再利用台帳

| # | リポジトリ / SHA | 対象 | 再利用方法 | ライセンス | モバイル | 採用理由 | 検証結果 |
|---|---|---|---|---|---|---|---|
| R1 | pdfrx a3c2ac7 | `pdfrx`, `pdfrx_engine`（PdfDocument/PdfPage.render/loadText/assemble/encodePdf, PdfViewer） | 通常依存（pub） | MIT | Android/iOS/desktop | A 案の描画・閲覧 | 採用（3.5.0）。M1 受入テストで Android/iOS のスマホ・タブレット表示・検索・選択を CI で確認、Firebase Test Lab の Android 実機（Robo）で起動確認 |
| R2 | lopdf 0.48.0 | `Document::load_mem_with_options/save_to`、ページツリー操作 | `engine_lopdf` の通常依存（`default-features = false`） | MIT | 純 Rust | 構造編集 | P02 検証済み、ADR-0004 で採用 |
| R2 (E2) | getrandom 0.4.4、stringprep 0.1.5、aes 0.9.4、cbc 0.2.1、sha2 0.11.3 | OS 乱数、SASLprep、R6 の 127 バイト境界補完 | 既存 lock のクレートを `engine_lopdf` の通常依存に追加 | MIT OR Apache-2.0 | Rust | PDF 2.0 のパスワード保護 | 採用 |
| R3 | hayro bcb55ec | `hayro::render`, `hayro-write::extract_pages_to_pdf` | 比較評価用依存（lab） | MIT OR Apache-2.0 | 純 Rust | C 案評価 | 未検証（P01） |
| R4 | pdfium-render 96a0c47 | `Pdfium::bind_to_library`, 描画・注釈 API | 比較評価用依存（lab） | MIT OR Apache-2.0 | 要バイナリ | B 案評価 | 未検証（P01） |
| R5 | flutter_rust_bridge 7218342 | codegen + cargokit テンプレート | 通常依存 | MIT | Android/iOS | Dart↔Rust | 採用（2.13.0）。P03 を CI と Firebase Test Lab の iPhone 実機（XCTest、2026-12-10）で確認 |
| R6 | pdfcraft 479fb61 | `crates/redact`, `crates/render/src/text/{order,search}.rs` | 参照のみ | MIT OR Apache-2.0 | — | 墨消し・読み順の設計参照 | — |
| R7 | Ferrous 4f35b71 | `rust/src/api/pdf.rs::render_pdf_page`, `PdfGpuImageCache` | 参照（必要時 MIT 表示付きで部分コピー） | MIT | Android | キャッシュ・世代管理の参照 | — |
| R8 | pdfium-binaries af6beb5 | `steps/08-licenses.sh` | 参照（ライセンス収集手順） | MIT | — | NOTICE 生成 | — |
| R9 | [path_provider 2.1.6](https://pub.dev/packages/path_provider/versions/2.1.6) | `getApplicationSupportDirectory` | 通常依存（既存の推移依存を同じバージョンで直接指定） | BSD-3-Clause | Android/iOS | 履歴 DB とホーム設定の保存先 | 実機での起動を CI で確認予定 |
| R10 | [printing 5.15.1](https://pub.dev/packages/printing/versions/5.15.1)（`DavBfr/dart_pdf`） | `Printing.layoutPdf`（`PdfPrintAdapter` / `PrintingPdfAdapter` で隔離） | 通常依存（pub: `printing: 5.15.1`） | Apache-2.0（§3.1） | Android/iOS（PDFium 不使用） | 閲覧中 PDF の OS 標準印刷ダイアログ呼び出し | モック MethodChannel テストは CI 確認予定、実機印刷は未検証 |
| R11 | [rusqlite 0.41.1](https://crates.io/crates/rusqlite/0.41.1)（`bundled` で SQLite 同梱） | 履歴 DB（`core/crates/pdfapp_core`） | `core` の通常依存 | MIT（SQLite 本体はパブリックドメイン） | Android/iOS（SQLite を静的リンク） | OS 差のない履歴・しおり保存 | M1 の履歴テスト（Rust 単体・結合テスト）で確認。ライセンス文は `app/assets/licenses/rust.txt` に自動収集済み（`tool/gen_third_party_licenses.py --check` を CI で検査） |

| R12 | subsetter 0.2.6（Typst） | `subset`、`GlyphRemapper` | 通常依存（annotations） | MIT OR Apache-2.0 | 純 Rust | FreeText 用 CFF サブセット化 | 採用（ローカルのクレート配布物で確認）。外部ビューア検証は RD-18 |
| R13 | skrifa 0.42.1（read-fonts 0.39.2 を再公開） | cmap・字幅・フォントメトリクス・CFF charset | 通常依存（annotations、subsetter と共有） | MIT OR Apache-2.0 | 純 Rust | FreeText の文字・字幅・CID の取得 | 採用（ローカルのクレート配布物で確認） |
| R14 | Noto Sans JP Regular（notofonts/noto-cjk、Sans2.004 の SubsetOTF/JP） | `app/rust/assets/fonts/NotoSansJP-Regular.otf` | アプリ同梱フォント | OFL-1.1 | Android/iOS | FreeText のグリフ | 同梱ファイルと OFL 原文を確認。SHA-256 は `dff723ba59d57d136764a04b9b2d03205544f7cd785a711442d6d2d085ac5073` |
| R15 | image 0.25.10 | `JpegEncoder` | `pdf_optimize` の通常依存（既定機能を無効化、`jpeg` のみ） | MIT OR Apache-2.0 | 純 Rust | 画像の非可逆圧縮 | オフラインキャッシュの配布物を確認。代替候補の `jpeg-encoder` はキャッシュになし |
| R16 | zune-jpeg 0.5.15 / zune-core 0.5.4 | `JpegDecoder`、寸法制限と出力色空間 | `pdf_optimize` の通常依存 | MIT OR Apache-2.0 OR Zlib | 純 Rust | ヘッダー検査付き JPEG デコード | オフラインキャッシュの配布物を確認 |
| R17 | Noto Sans SC Regular / Noto Sans TC Regular（notofonts/noto-cjk、Sans2.004 の SubsetOTF/SC・TC） | `app/ios/Runner/CJKFonts/`（OFL 原文 `OFL.txt` を同じフォルダに同梱） | iOS アプリ同梱フォント（Xcode のフォルダ参照でバンドルに複製、Android には含めない） | OFL-1.1 | iOS | 非埋め込みの中国語フォントの代替（PDFium がファイルをそのまま読む） | 公式リポジトリのタグ Sans2.004 から取得し、GitHub の blob SHA と一致を確認。無改変。SHA-256 は SC `faa6c9df652116dde789d351359f3d7e5d2285a2b2a1f04a2d7244df706d5ea9`、TC `5bab0cb3c1cf89dde07c4a95a4054b195afbcfe784d69d75c340780712237537`。収録は SC が GB2312・GBK・Big5 の漢字すべて、TC が Big5・HKSCS の漢字すべて |

### 3.1 `printing 5.15.1` ライセンス・推移的依存・モバイル使用経路（2026-12-09 確認）

- **採用バージョン**: `printing: 5.15.1`（`app/pubspec.yaml` / `app/pubspec.lock`、sha256: `0f72f29f2e08b8453b7a45b6c7781eb792b1da3468bf0910be0eb3b1d6781f49`）
- **LICENSE 原文の確認元**: pub.dev 配布アーカイブ `https://pub.dev/api/archives/printing-5.15.1.tar.gz` 内の `LICENSE` 原文（Apache License, Version 2.0）。Flutter の `LicenseRegistry` によりアプリ内「ライセンス」画面へ自動収集される。
- **新規追加された推移的依存（`app/pubspec.lock` 差分・全 8 件、すべて pub.dev 配布アーカイブ内の `LICENSE` 原文で確認、許可ライセンスのみ）**:
  - `pdf 3.13.1`: Apache-2.0（`pdf-3.13.1.tar.gz` の `LICENSE` 原文）
  - `pdf_widget_wrapper 1.0.4`: Apache-2.0（`pdf_widget_wrapper-1.0.4.tar.gz` の `LICENSE` 原文）
  - `barcode 2.2.9`: Apache-2.0（`barcode-2.2.9.tar.gz` の `LICENSE` 原文）
  - `bidi 2.0.13`: MIT（`bidi-2.0.13.tar.gz` の `LICENSE` 原文）
  - `path_parsing 1.1.0`: MIT（`path_parsing-1.1.0.tar.gz` の `LICENSE` 原文）
  - `petitparser 7.3.0`: MIT（`petitparser-7.3.0.tar.gz` の `LICENSE` 原文）
  - `qr 3.0.3`: BSD-3-Clause（`qr-3.0.3.tar.gz` の `LICENSE` 原文）
  - `xml 7.2.0`: MIT（`xml-7.2.0.tar.gz` の `LICENSE` 原文）
- **既存と共有される推移的依存（いずれも pub.dev 配布アーカイブ内の `LICENSE` 原文で確認、許可ライセンス）**:
  - `http 1.6.0` (BSD-3-Clause), `image 4.13.1` (MIT), `meta 1.19.0` (BSD-3-Clause), `plugin_platform_interface 2.1.8` (BSD-3-Clause), `web 1.1.2` (BSD-3-Clause), `archive 4.7.1` (MIT), `crypto 3.0.8` (BSD-3-Clause), `vector_math 2.4.3` (BSD-3-Clause), `collection 1.19.1` (BSD-3-Clause)
- **Android / iOS の使用経路（`printing-5.15.1.tar.gz` のソースで確認）**:
  - **Android**: `Printing.layoutPdf`（`dynamicLayout: false`）→ MethodChannel `net.nfet.flutter.printing` (`printPdf`) → `PrintingJob`（`android.print.PrintDocumentAdapter` 継承）が `android.print.PrintManager.print()` 経由で OS 印刷スプーラへ PDF バイト列を書き出す（`onWrite` で `ParcelFileDescriptor` に出力）。`android/build.gradle` に追加の外部ネイティブ依存はなく、PDFium は使用しない。
  - **iOS**: `Printing.layoutPdf` → `PrintJob`（`UIPrintPageRenderer` / `UIPrintInteractionControllerDelegate`）が `CGPDFDocument` で PDF を読み込み、`UIPrintInteractionController.shared` で OS 印刷ダイアログを表示して描画する（`drawPage`）。`ios/printing.podspec` / `ios/printing/Package.swift` に外部ネイティブ依存はなく、PDFium は使用しない。
  - ※ デスクトップ向け実装（Windows / Linux / macOS）は本アプリの対象外。Rust 側クレート依存の追加もない。


### M4 画像変換の Rust 依存

| クレート | ライセンス | 用途 |
|---|---|---|
| `png` 0.18.1 | MIT OR Apache-2.0 | PNG の展開。パレット、透過、16 bit、Adam7 に対応 |
| `zune-jpeg` 0.5.15 / `zune-core` 0.5.4 | MIT OR Apache-2.0 OR Zlib | JPEG の寸法・EXIF 取得とデータ検証。PDF には元の JPEG を格納 |
| `flate2` 1.x | MIT OR Apache-2.0 | PDF の画像・ソフトマスクを zlib 圧縮。既存の lopdf の依存も使用 |

## 4. 広告・課金の依存

google_mobile_ads 9.2.0（固定、Apache-2.0）を採用。UMP は同プラグインに含まれる Google User Messaging Platform SDK（Apache-2.0）。ライセンス一覧は生成処理で更新する。

- Flutter 公式 `in_app_purchase` 3.3.2（BSD-3-Clause）を課金プラットフォームのアダプターとして追加。Dart/Flutter パッケージのライセンスは Flutter `LicenseRegistry` が pub パッケージから収集し、`showLicensePage` で表示される。`tool/gen_third_party_licenses.py` は Dart パッケージを対象外とする既存仕様のため変更不要。
- StoreKit Configuration は Xcode のローカル Sandbox テスト専用のプレースホルダ商品を定義。本番商品 ID と価格ではない。

## 5. スキャン・OCR のネイティブ依存

- Android は Google Maven の `com.google.android.gms:play-services-mlkit-document-scanner:16.0.0` を追加。配布 POM のライセンス欄は **ML Kit Terms of Service** で、Google APIs Terms of Service も適用される。公式 Android ガイドが案内する AAR をアプリから利用し、スキャンモデルや UI のモジュールは Google Play 開発者サービスから取得する。iOS は OS 同梱の VisionKit と AVFoundation を利用する。[Google Maven POM](https://dl.google.com/dl/android/maven2/com/google/android/gms/play-services-mlkit-document-scanner/16.0.0/play-services-mlkit-document-scanner-16.0.0.pom)・[ML Kit 規約](https://developers.google.com/ml-kit/terms)・[Google APIs 規約](https://developers.google.com/terms)
- 公式 POM で AndroidX Activity、Google Data Transport、Play services（base・basement・tasks）、Firebase（components・encoders）、ML Kit common の直接依存を確認した。AAR 内に `third_party_licenses.json` と `third_party_licenses.txt` があり、Apache-2.0 等の同梱表示を確認した。AAR のマニフェストは最小 API 23 でカメラ権限の宣言なし。既存 Flutter SDK の最小 API は 24。

設定のライセンス画面に、`app/android/app/build.gradle.kts` の直接実行時依存 2 件を Maven 座標で追加した。Android 用 SDK と明記した共通の規約案内を `app/assets/licenses/android_ml_kit.txt` に置き、既存の `LicenseRegistry` に登録する。

| 直接依存 | 根拠 |
| --- | --- |
| `com.google.android.gms:play-services-mlkit-document-scanner:16.0.0` | [ML Kit Document Scanner の Android 向けガイド](https://developers.google.com/ml-kit/vision/doc-scanner/android) |
| `com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2` | [ML Kit Text Recognition v2 の Android 向けガイド](https://developers.google.com/ml-kit/vision/text-recognition/v2/android) にある Google Play 開発者サービス版 |

両エントリに [ML Kit Terms of Service](https://developers.google.com/ml-kit/terms) の抜粋と、同規約が参照する [Google APIs Terms of Service](https://developers.google.com/terms) の原文 URL を表示する。

同じ Gradle ファイルの `junit:junit` 4.13.2、`androidx.test:runner` 1.3.0、`androidx.test:rules` 1.2.0、`androidx.test.espresso:espresso-core` 3.3.0 はテスト構成専用のため表示対象外。iOS の Vision、VisionKit などの Apple システムフレームワークも表示対象外。

Noto Sans JP Regular は既存の `rust.txt` に OFL 原文とともに含まれている。Rust クレートでは、最初のターゲットで訪問済みのクレートを後続ターゲットで辿らなかったため、iOS 側の `oslog` など 7 件が漏れていた。ターゲットごとに依存を辿り、全ターゲットの結果を 1 つの一覧にまとめるよう修正した。

配布版のライセンスと推移依存の照合は [#103](https://github.com/yukinuma-cpu/pdf-no-app/issues/103)。
