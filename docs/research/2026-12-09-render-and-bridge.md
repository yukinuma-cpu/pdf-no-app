> 作成: Codex (gpt-6.2-sol) 2026-12-09、読み取り専用のソース調査。レビュー: Claude。Claude によるスポット確認済み: pdfium-render LICENSE.md（MIT OR Apache-2.0）、pdfrx の useProcessWidePdfiumGate 既定 false、rinf の保守モード告知、hayro MSRV 1.92。その他の記述は Codex の調査結果であり、UNVERIFIED と書かれた項目は未確認。

# モバイル PDF アプリ向け OSS 調査

**初期リリースは A を推奨します。** Flutter の `pdfrx` に PDFium と閲覧 UI を任せ、Rust は FRB 経由で PDFium を使わない処理を担当します。iOS の組み込み経路、部分レンダリング、検索、選択、リンク、描画キャンセルがすでに揃っています。注釈やフォームの変更まで含め、開いている文書の状態を Rust が一元管理する必要がある場合は B が適しています。C の Hayro はネイティブ PDFium の配布を省けますが、描画互換性とビューア機能の実装負担が大きくなります。

調査対象はローカルの shallow clone にある以下の HEAD です。バージョンは checkout 内の manifest の値です。公開レジストリの最新版、実機ビルド、署名済み IPA、配布バイナリの実体と全依存関係は **UNVERIFIED** です。ファイルの変更は行っていません。以下のパスは、特記がなければ各リポジトリのルートからの相対パスです。

## 1. リビジョンとライセンス

| リポジトリディレクトリ | `git rev-parse HEAD` | Manifest のバージョン | ライセンスの根拠 |
|---|---|---|---|
| `pdfrx` | `a3c2ac71511f96c799420dc1b5e47944fdc8c4c1` | `pdfrx` 3.5.0、`pdfrx_engine` 0.10.5、`pdfrx_coregraphics` 0.6.0、`pdfium_dart` 0.4.4、`pdfium_flutter` 0.4.4。各 `packages/*/pubspec.yaml` | ルートと各パッケージの `LICENSE` は MIT |
| `pdfium-render` | `96a0c474791952cfcdef922936e49da8ef4119e9` | 0.9.8、`Cargo.toml` | `LICENSE.md` は **Apache License 2.0 または MIT を利用者が選択**と明記。`Cargo.toml` も `MIT OR Apache-2.0`。GitHub API の `NOASSERTION` より、このライセンス本文が直接の根拠 |
| `hayro` | `bcb55ec00888fca2041090ab6b7d7c0bba914e06` | `hayro` 0.10.0。関連 crate は後述 | `LICENSE-APACHE` と `LICENSE-MIT`。workspace `Cargo.toml` は `Apache-2.0 OR MIT`。移植コードと同梱データには別条件あり |
| `pdfium-binaries` | `af6beb52e297443ae9e9df35ac85d27ba23c51e9` | `nuget/bblanchon.PDFium.nuspec` の値は `$version$`。リポジトリ固定バージョンなし。成果物はビルド入力の PDFium バージョンで識別 | ルート `LICENSE` は Benoit Blanchon の MIT。配布物内の PDFium と依存ライブラリには各自の条件が適用される |
| `flutter_rust_bridge` | `721834210f68c003cacc304cd44e248f881847f0` | 2.14.0-beta.2、workspace `Cargo.toml` と `frb_dart/pubspec.yaml` | MIT、ルートと `frb_dart/LICENSE` |
| `rinf` | `39c259b89a222e386898cb8f614bb43edbf9ac10` | 8.11.0、`flutter_package/pubspec.yaml` と runtime、proc macro、CLI の `Cargo.toml` | MIT、ルートと `flutter_package/LICENSE`。同梱 Cargokit も別著作権の MIT |
| `Ferrous` | `4f35b7177735eee0fdc291170ee0b91ebe2183c6` | アプリ 1.4.6+49、Rust crate と `rust_builder` 1.4.0 | アプリの `LICENSE` は MIT。`rust_builder/cargokit/LICENSE` は別著作権の MIT |

確認した主要ランタイムのライセンスファイルと manifest に、必須の GPL、LGPL、AGPL、商用ライセンス購入条件は見つかりませんでした。重要な例外候補は FreeType のデュアルライセンスで、`pdfium-binaries` のスクリプトは許諾型の FreeType License を採用しています。実際のリリースに入る Rust、Dart、広告 SDK、ネイティブバイナリ、フォント、テスト素材の全件監査は **UNVERIFIED** です。

## 2. PDFium の入手、リンク、再配布

| 経路 | Android | iOS | Windows | macOS |
|---|---|---|---|---|
| `pdfrx` 3.5.0 | native-assets hook が `libpdfium.so` を取得しアプリに同梱。動的ロード | CocoaPods または SwiftPM で `PDFium.xcframework` をリンク。通常の Flutter 実行時は `DynamicLibrary.process()` で解決 | hook が `pdfium.dll` を取得し同梱。動的ロード | Flutter アプリは Apple 用 XCFramework をリンクして `DynamicLibrary.process()`。Flutter テスト向けに hook の `libpdfium_dart.dylib` も残る |
| `pdfium-render` 0.9.8 | アプリ側で ABI ごとの `.so` を同梱し `bind_to_library()`。または自前の `libpdfium.a` を Rust ライブラリにリンク | `static` と対象別 `libpdfium.a` が使える。動的 framework を使う場合はアプリ側が Xcode のリンク・埋め込み・署名を構成 | アプリ側で `pdfium.dll` を同梱して動的ロード。静的経路には別途ツールチェーンと互換のあるアーカイブが必要 | アプリ側が `.dylib`、framework、または `libpdfium.a` を選択。静的ビルド補助に `libc++` と `core_graphics` |
| `pdfium-binaries` のビルド | `libpdfium.so` と `libpdfium.a` の staging 経路 | `libpdfium.a`、または環境・ABI ごとの動的 `pdfium.framework`。この clone の XCFramework 組み立て経路は **UNVERIFIED** | DLL と import library を staging。`steps/07-stage.sh` に `win-shared` の重複分岐があり、後段の `pdfium.lib` 移動は到達不能。静的アーカイブの配布成果物は **UNVERIFIED** | `libpdfium.dylib` と `libpdfium.a` の staging 経路 |
| `Ferrous` | `scripts/setup-pdfium-android.sh` が `.so` を `jniLibs/<abi>/` に配置。Rust が `libpdfium.so` をロード | Rust 自体の Cargokit podspec はある。PDFium の Apple 用リンク経路は **UNVERIFIED** | **UNVERIFIED** | Rust の podspec はある。PDFium の macOS 用ロード経路は **UNVERIFIED** |
| `hayro`、FRB、`rinf` | PDFium の取得・リンクなし | 同左 | 同左 | 同左 |

### iOS の根拠と配布上の違い

- **pdfrx** の証拠は `packages/pdfium_flutter/darwin/pdfium_flutter.podspec` の `s.ios.vendored_frameworks`、`packages/pdfium_flutter/darwin/pdfium_flutter/Package.swift` の `binaryTarget`、`packages/pdfium_flutter/darwin/pdfium_flutter/Sources/main/pdfium_flutter.swift` の linker stripping 対策です。Podspec の deployment target は iOS 15.0、macOS 12.0。`packages/pdfium_dart/hook/build.dart` は iOS で PDFium 本体の取得をスキップし、`packages/pdfium_dart/lib/src/pdfium_loader.dart` は Flutter の Apple 実行時に process symbols を探します。XCFramework を作る上流 `build.sh` は dylib を framework 内に配置し、install name を設定して `xcodebuild -create-xcframework` を呼びます。この経路は動的 framework です。指定 ZIP 内の Mach-O、署名、スライスの実測は **UNVERIFIED** です。 [指定リリース](https://github.com/espresso3389/pdfium-xcframework/releases/tag/v158.0.8125.0-20261029-150241) · [上流の組み立てスクリプト](https://raw.githubusercontent.com/espresso3389/pdfium-xcframework/main/build.sh)
- **pdfium-render** の証拠は `Cargo.toml` の `static`、`build.rs::statically_link_pdfium()`、`src/pdfium.rs::bind_to_statically_linked_library()`。例えば device 用は `PDFIUM_STATIC_LIB_PATH_aarch64_apple_ios`、Apple Silicon simulator 用は `PDFIUM_STATIC_LIB_PATH_aarch64_apple_ios_sim` で分けられます。Xcode で最終リンクする場合は独自のリンク設定も可能です。crate 内の turnkey XCFramework は **UNVERIFIED** です。
- **pdfium-binaries** の証拠は `steps/05-configure.sh`、`steps/07-stage.sh`、`patches/ios/Info.plist`、`nuget/bblanchon.PDFium.iOS.nuspec`。device、simulator、Catalyst の組み合わせがあり、shared staging は `pdfium.framework` を作ります。ターゲットの最低 OS は選んだ成果物の `args.gn` と Mach-O で確認が必要です。iOS では静的アーカイブをリンクするか、動的ライブラリを適切な framework として埋め込み・署名します。 [Apple TN2435](https://developer.apple.com/library/archive/technotes/tn2435/_index.html)

### バイナリのライセンス

`pdfium-binaries/steps/02-checkout.sh` が上流ソースを取得し、`steps/05-configure.sh` が GN 設定を作ります。`steps/08-licenses.sh` は `build.ninja` から `third_party` の名前を抽出し、ライセンスを `staging/licenses/` に収集します。未知の名前は警告扱いです。この手順をライセンス目録の出発点にし、採用するバージョン、ABI、機能フラグごとの実体と照合する必要があります。V8 有効時は XFA も有効になり、スクリプトは V8、fdlibm、Strongtalk の通知を追加します。

| コンポーネント | 確認できた条件・収集元 |
|---|---|
| PDFium 本体 | BSD 3-Clause の条件。上流 `LICENSE` には Apache 2.0 の全文も含まれるため、配布では切り詰めず、選んだリビジョンの全文を保持。`steps/08-licenses.sh` は `pdfium.txt` を生成。 [PDFium LICENSE](https://pdfium.googlesource.com/pdfium/+/refs/heads/main/LICENSE) |
| FreeType | `FTL.TXT` を収集。FreeType License を選ぶ経路で、著作権表示と FreeType を使用していることの告知を維持 |
| libjpeg-turbo | `LICENSE.md` と `README.ijg` を収集。IJG、BSD 3-Clause、zlib 系の条件がコード部分によって適用される。採用版の IJG 帰属文も保持。 [libjpeg-turbo LICENSE](https://github.com/libjpeg-turbo/libjpeg-turbo/blob/main/LICENSE.md) |
| OpenJPEG | `third_party/libopenjpeg/src/openjpeg.c` のヘッダーを抽出。BSD 2-Clause 系。採用リビジョン内の追加通知は **UNVERIFIED** |
| Little CMS | `third_party/lcms/src/include/lcms2.h` の先頭を抽出。MIT |
| ICU | `third_party/icu/LICENSE` を収集。Unicode/ICU の許諾文と同ファイル内の付随通知を保持。採用版の条項の全件は **UNVERIFIED** |
| zlib | `zlib.h` の著作権ブロックを抽出。zlib License |
| Abseil | `third_party/abseil-cpp/LICENSE` を収集。Apache 2.0 |
| その他 | スクリプトには TIFF、LLVM 系ランタイム、simdutf などの分岐もある。実際に入るコードは ABI とビルド設定に依存し、採用品の一覧は **UNVERIFIED** |

これらの許諾型ライセンスは、所定の通知を同梱すれば、有償・広告付き・クローズド配布と両立する構成を取れます。静的・動的リンクのどちらでも、再配布するコードの通知を保持します。特に `pdfrx` の `packages/pdfium_dart/hook/build.dart::_downloadPdfium()` はアーカイブを検証して指定のライブラリファイルだけを抽出するので、アプリ側で `licenses/` を取得し、配布物の OSS 表示・同梱資料に収録する工程が必要です。Apple 用 XCFramework ZIP の通知同梱状況は **UNVERIFIED** です。

## 3. `pdfrx`

### 構成と機能

- **構成**。`packages/pdfrx` が Flutter ウィジェット、表示用画像変換、検索 UI を提供。`packages/pdfrx_engine` が Dart の文書・ページ API、キャッシュ、ネイティブ PDFium 実装を持ちます。`packages/pdfium_dart` が FFI バインディング、ローダー、native-assets hook、C のプロセスゲートを持ち、`packages/pdfium_flutter` が Apple 向け統合を担います。`packages/pdfrx_coregraphics/lib/pdfrx_coregraphics.dart` には別バックエンドの `PdfrxCoreGraphicsEntryFunctions` があります。以下の機能は PDFium バックエンドを基準にしています。
- **レンダリング**。`packages/pdfrx_engine/lib/src/pdf_page.dart::PdfPage.render()` はページ全体と領域描画に対応。`pdf_image.dart::PdfImage.pixels` は `Uint8List` を返します。ネイティブ実装の `pdfrx_pdfium.dart` はネイティブバッファの `asTypedList()` を使うため、画像の `dispose()` までをビューの有効期間として扱う必要があります。Flutter 画像化は `packages/pdfrx/lib/src/pdfrx_flutter.dart` にあります。
- **テキスト・検索・リンク**。`PdfPage.loadText()`、`loadStructuredText()`、`loadSearchText()`、`loadLinks()` があります。リンクは PDF 内リンクと自動検出を扱います。`packages/pdfrx/lib/src/widgets/pdf_text_searcher.dart::PdfTextSearcher` がビューア検索を提供します。
- **注釈・フォーム**。`pdf_page.dart::PdfAnnotationRenderingMode` で表示モードを指定でき、ネイティブ実装は `FPDF_FFLDraw` でフォームの外観を描画します。`pdf_annotation.dart::PdfAnnotation` はリンクに関連する注釈メタデータを表現します。本調査で公開 API として確認できたのはこの範囲です。汎用の注釈作成・更新、インタラクティブなフォーム入力・保存、XFA 動作は **UNVERIFIED** です。
- **ページ操作と保存**。`pdf_document.dart` に `PdfDocument.createNew()`、`pages` setter、`assemble()`、`encodePdf()` があり、ページの並べ替え・抽出・文書間組み立てと保存に使えます。`pdf_page.dart` に回転・番号付けの API があり、`packages/pdfrx/example/pdf_combine` が組み立ての実例です。任意の既存ページ内容の編集は **UNVERIFIED** です。
- **複数文書とキャンセル**。独立した `PdfDocument` を同時に開けます。ネイティブ処理は `packages/pdfrx_engine/lib/src/native/worker.dart` の Dart `Isolate` とキューで処理されます。ネイティブ実装は描画フラグ、`FPDF_RenderPageBitmap_Start`、`FPDF_RenderPage_Continue`、`FPDF_RenderPage_Close` を使って協調的に中断します。テキスト読み込みにもキャンセル経路があり、保存は `pdfium_file_write.dart` で `PdfDocumentSaveCancellationToken` を確認します。個々の同期 C 呼び出しが任意の時点で中断できるかは **UNVERIFIED** です。

### PDFium の所有権

`packages/pdfium_dart/lib/src/pdfium_archive_integrity.dart` は `chromium/8125` とアーカイブの SHA-256 を固定します。Android・Windows の取得とバンドルは `packages/pdfium_dart/hook/build.dart` が担当します。この HEAD のプラグイン配布経路に該当する CMake は確認できず、見つかった CMake は Flutter のサンプルアプリ側です。Apple の podspec と `Package.swift` も 8125 系を固定しています。

**Rust が同じ PDFium を独自に初期化・操作する構成は安全と確認できません。** `packages/pdfrx_engine/lib/src/pdfrx.dart` の `useProcessWidePdfiumGate` は既定で `false`。有効にすると `worker.dart` が同期呼び出しや協調タスクの各ステップを `packages/pdfium_dart/src/pdfrx_pdfium_gate.c` の C グローバルゲートで保護します。`pdfrx_pdfium_gate_claim_init()` が初期化を調停し、`pdfrx_pdfium.dart` はゲート使用時に通常の終了処理で `FPDF_DestroyLibrary()` を呼ばない設計です。

`pdfium-render` の mutex は別管理なので、このゲートに自動参加しません。共有するには、同じバイナリと同じグローバルゲートに双方を接続し、初期化・破棄の責任を一箇所に置き、全呼び出しとコールバックを直列化する統合が必要です。`PdfDocument.useNativeDocumentHandle()` は存在しますが、ハンドルの寿命や Rust 側の呼び出しを自動調停するものではありません。その共有構成の実機動作は **UNVERIFIED** です。

**第三者素材**。生成された PDFium FFI は `packages/pdfium_dart/tool/ffigen.dart` で上流の公開ヘッダーから作られます。PDFium の通知は別途保持します。`packages/pdfrx_engine/test/assets/search_text_hebrew.LICENSE` は埋め込み DejaVu Sans を記録しています。テスト PDF を転用する場合は添付ライセンスを適用します。

## 4. `pdfium-render`

- **バイナリと ABI**。ラッパーは PDFium を取得・同梱しません。`src/pdfium.rs` の動的バインドは `libloading` を使用します。`build.rs` は `static` 有効時に `PDFIUM_STATIC_LIB_PATH[_<target>]` を参照し、必要なら `PDFIUM_DYNAMIC_LIB_PATH` でビルド時に動的ライブラリへリンクできます。Android はアプリに同梱した `.so`、iOS は静的リンクまたは組み込み framework が実用的です。`pdfium_latest` は **8179**。pdfrx と同じ **8125** 系成果物を使う場合は `default-features = false` と `pdfium_8125` を明示し、必要な `thread_safe` や `image_025` を選びます。
- **スレッド安全性**。`src/bindings/thread_safe.rs` は `ThreadSafePdfiumBindings` とグローバル `Mutex<PdfiumThreadMarshall>` で PDFium 呼び出しを直列化します。`src/pdfium.rs` にもライフサイクル管理の mutex があります。既定の `thread_safe` を使っても PDFium 自体が並列描画できるわけではありません。また API 呼び出し一回の保護と、ページ編集から保存までの一貫性は別です。アプリ側で文書操作を直列化する設計が適しています。
- **Features**。既定は `pdfium_latest`、`image_latest`、`thread_safe`。`image_latest` は `image_025` に対応し、0.24 と 0.23 の選択肢もあります。`image_api` は画像連携の共通フラグです。生バイトは `src/pdf/bitmap.rs::as_raw_bytes()`、`as_rgba_bytes()`。この 0.9.8 の manifest に `sync` feature はありません。Ferrous が使用する `sync` は旧 0.8.37 の設定です。manifest 上の MSRV は Rust 1.70。解決した依存を含めた実効 MSRV は **UNVERIFIED** です。
- **編集**。`src/pdf/document/pages.rs` が別文書からのページコピー、`page.rs` が削除と flatten、`page/objects.rs` がオブジェクト操作、`page/object/text.rs::set_text()` がテキストオブジェクト変更を提供します。`page/annotations.rs` は highlight、ink、free text、link などの作成・削除を提供し、`page/field/text.rs::set_value()` はテキストフォームフィールドを変更できます。`src/pdf/document.rs` は writer、bytes、file に保存できます。既存 PDF の段落リフロー、全フォーム種別の双方向編集、XFA の編集往復は **UNVERIFIED** です。
- **Wasm**。`src/bindings/wasm_bindings.rs` と `examples/wasm.rs` がブラウザ用経路です。Rust 側の Wasm と別途用意する PDFium Wasm を接続します。ネイティブ向けの `.so`／`.a` を使う構成とは別です。
- **第三者コード**。`include/` に複数バージョンの PDFium ヘッダー、`src/bindgen/` に生成済みバインディングがあります。`build.rs` 冒頭は由来となった `pdfium-sys` の著作権と Apache 2.0／MIT を明示しています。PDFium 実体と選択した依存の通知は別途必要です。

## 5. Hayro

| Crate | この HEAD のバージョン | 役割 |
|---|---|---|
| `hayro`、`hayro-syntax`、`hayro-interpret` | 各 0.10.0 | CPU ラスタライズ、PDF 構文・オブジェクト・復号、描画命令の解釈 |
| `hayro-write`、`hayro-svg` | 各 0.10.0 | ページ／Form XObject の抽出・書き出し、SVG 出力 |
| `hayro-font`、`hayro-cmap`、`hayro-postscript` | 0.6.0、0.1.2、0.2.0 | フォント、CMap、PostScript 関連 |
| `hayro-ccitt`、`hayro-jbig2`、`hayro-jpeg2000` | 0.6.0、0.5.0、0.6.0 | CCITT、JBIG2、JPX のデコード |
| `hayro-tests`、`hayro-bench`、`hayro-demo`、`hayro-fuzz` | 0.1.0、0.1.0、0.1.0、0.0.0 | テスト、計測、デモ、fuzz |

Workspace の MSRV は **Rust 1.92**。`hayro/Cargo.toml` と `hayro/src/lib.rs` で確認したラスターバックエンドは **`vello_cpu`** です。`render()` は `Pixmap` を返し、`render_into()` でレンダーコンテキスト再利用が可能です。この HEAD の主描画経路に `tiny-skia` は見つかりませんでした。

- **描画対応**。`hayro-font/src/lib.rs` と `hayro-interpret/src/font/mod.rs` に Type 3、複合 CID フォント、グリフと Unicode の扱いがあります。既定の `embed-fonts`、`embed-cmaps` により標準フォント代替と CJK 用 CMap を利用できます。任意の未埋め込み CJK フォントの代替品質、縦書きの画面一致率は **UNVERIFIED** です。`hayro-interpret/src/encode.rs` は function-based、axial/radial、mesh shading を扱い、`hayro-interpret/src/device.rs` と `hayro/src/lib.rs` に blend mode の描画経路があります。
- **画像と暗号化**。`hayro-syntax/src/filter/` と各デコーダ crate に JBIG2 と JPX の経路があります。JPX デコーダには unsupported marker／feature のエラー経路があります。`hayro-syntax/src/crypto/mod.rs` はパスワード付き Standard Security Handler の revision 2〜6、RC4、AES-128、AES-256 の処理を持ちます。公開鍵暗号化や全 PDF での互換性は **UNVERIFIED** です。
- **制限**。`hayro/src/lib.rs` の crate 文書に isolated／knockout transparency group の制限が明記されています。動的 XFA、JavaScript、インタラクティブフォーム編集、注釈編集、PDF/A や印刷色の完全な互換性は **UNVERIFIED** です。
- **テキストと編集**。`hayro-interpret/src/device.rs::Device` と `font/mod.rs` の Unicode・グリフ変換を使って抽出器を実装できます。検索、選択、読み順、文字境界を揃えた完成済みビューア API は **UNVERIFIED** です。`hayro-write/src/lib.rs` の `extract()`、`extract_pages_to_pdf()`、`extract_pages_as_xobject_to_pdf()` は実装済みです。一般的なインプレース編集や暗号化を維持した編集保存は **UNVERIFIED** です。
- **`unsafe` とテスト**。`rg -c '\bunsafe\b' hayro -g '*.rs'` の合計は **19 一致行**。コメントと feature 参照を含みます。`hayro` 本体は `#![forbid(unsafe_code)]` を宣言し、`hayro-syntax/src/page.rs` に実際の `unsafe` な `transmute` が一箇所あります。`hayro-syntax` の任意 feature `unsafe` は別の高速経路を選びます。推移的依存まで含めた `unsafe` の総量は **UNVERIFIED** です。`git ls-files '*.pdf'` は `tests/` 配下に **457 件**。crate 文書には **1,500 件超**の回帰コーパスとあり、`tests/tests/harness/assets.rs` が外部素材を取得します。ダウンロード込みの正確な件数と合格率は **UNVERIFIED** です。

**第三者コードとデータ**。`NOTICE.md` は PDFBox 由来のエンコーディング表・辞書キー、pdf.js 由来の色変換・flate・暗号処理、`png` crate 由来の predictor を Apache 2.0 と記録しています。`hayro-font/assets/LICENSE_FOXIT` は PDFium 由来のフォント資産に付く BSD 3-Clause 系の通知、`hayro-cmap/assets/LICENSE.txt` は Adobe CMap の BSD 系再配布条項です。`hayro-interpret/assets/CGATS_LICENSE.txt` と `hayro-jpeg2000/assets/LICENSE.txt` は CC0 1.0、`tests/assets/LICENSE_LIBERATION` は SIL OFL 1.1。外部回帰 PDF やテスト資産をアプリに転用する場合のファイル単位の許諾は **UNVERIFIED** です。

## 6. Flutter–Rust ブリッジ

| 項目 | `flutter_rust_bridge` 2.14.0-beta.2 | `rinf` 8.11.0 |
|---|---|---|
| Codegen | Rust 関数・型を読み、Dart API と Rust/Dart wire code を生成。`frb_codegen/src/library/codegen/` が実装。関数呼び出し、`Result`、opaque handle、`StreamSink` をモデル化しやすい | `DartSignal`、`RustSignal`、`DartSignalBinary`、`RustSignalBinary`、`SignalPiece` を derive。`rust_crate_cli/src/tool/generate.rs` が Rust の宣言を解析し、`serde_generate` と Bincode で Dart 型・信号コードを生成 |
| 大容量バッファ | 公開 API では `Vec<u8>` を使う。`frb_codegen/src/library/codegen/parser/mir/parser/ty/concrete.rs` は `ZeroCopyBuffer<T>` を入力型として拒否し、直接 `T` を使うよう案内。ランタイムは `frb_rust/src/generalized_isolate/io.rs` で同型を再公開。DCO の `IntoDart` 経路と SSE のシリアライズ経路があるため、採用する codec と関数の生成コードでコピー回数を確認する必要がある | `rust_crate/src/interface_os.rs::send_rust_signal_real()` が別添の `Vec<u8>` を `ZeroCopyBuffer` に渡し、`flutter_package/lib/src/interface_os.dart` が `Uint8List` で受ける。Rust→Dart のネイティブ別添経路が明示的。Dart→Rust は確認した `load_os.dart` の `malloc`＋`setAll` 経路でコピーあり |
| Async・stream・cancel | Dart の `Future` と `Stream`、Rust async、`StreamSink`。`frb_dart/lib/src/stream/stream_sink.dart` で購読解除を扱う。既に始まった CPU 描画の強制停止は **UNVERIFIED**。描画側は job ID、協調キャンセル、古い結果の破棄を実装する | Dart のストリームと Rust 側の signal/channel で非同期通信。要求と応答の照合、バックプレッシャー、描画ジョブの中断はアプリ層で実装する構成。汎用の自動中断は **UNVERIFIED** |
| iOS・Android | `frb_codegen/assets/integration_template/cargokit/app/rust_builder/ios/REPLACE_ME_RUST_CRATE_NAME.podspec` と同階層 `android/build.gradle`。別途 `native_assets/shared/hook/build.dart` のテンプレートあり | `flutter_package/ios/rinf.podspec` と `flutter_package/android/build.gradle` が Cargokit を使用。iOS は `-force_load` で Rust 静的ライブラリのシンボルを保持 |
| 保守 | HEAD は 2026-12-06。manifest は beta。採用する安定版で必要な生成機能と Flutter/Rust バージョンの組み合わせを実機確認する必要がある | HEAD は 2026-11-22 の `docs: announce maintenance mode (#703)`。manifest は 8.11.0、Rust runtime の MSRV は 1.91。新規採用では保守モードを考慮 |

ブリッジのゼロコピーは主にネイティブメモリから Dart typed data への境界の話です。PDFium の bitmap から `Vec` を作る処理、ピクセル形式変換、Flutter の画像作成、GPU アップロードには別のコストがあります。FRB の特定シグネチャでのコピー回数、両者の iOS／Android 実機スループットは **UNVERIFIED** です。

**第三者コード**。FRB の `frb_rust/src/dart_api/dart_api.h` と `dart_native_api.h` は Dart SDK 由来の BSD 系ヘッダーです。FRB のサンプル、Rinf、Ferrous に同梱の Cargokit には Matej Knopp の MIT 通知があります。ネイティブの typed data 転送は `allo_isolate` に依存します。選んだバージョンの全推移依存ライセンスは **UNVERIFIED** です。

## 7. Ferrous

- **構成**。`pubspec.yaml`、`rust/Cargo.toml`、`flutter_rust_bridge.yaml` により FRB **2.11.1** を使用。`rust/Cargo.lock` の `pdfium-render` は **0.8.37**。`rust/src/api/pdf.rs` が `pdfium_render` を使い、`lib/src/rust/api/pdf.dart` が生成 API、`lib/features/reader/controllers/pdf_page_controller.dart` が Flutter 側消費者です。Rust の PDFium 所有を実装した B の参考例です。
- **Android**。`scripts/setup-pdfium-android.sh` が `pdfium-binaries` から ABI 別 `.so` を導入します。スクリプト既定のセレクターは `latest` で、固定タグも指定可能です。`.github/workflows/release.yml` が `arm64-v8a`、`armeabi-v7a`、`x86_64` の取得を実行します。`rust/src/api/pdf.rs::get_pdfium()` は `OnceLock` で初期化し、`libpdfium.so` を動的ロードします。iOS や desktop の PDFium 配布例としての動作は **UNVERIFIED** です。
- **描画・キャッシュ**。`rust/src/api/pdf.rs::with_document()` は開いた文書の再利用を、`render_pdf_page()` は RGBA と世代番号による古い要求の扱いを示します。`PdfGpuImageCache` はページ単位の `ui.Image` LRU と遅延 dispose、`PdfPageController` はプリフェッチと描画世代の管理を持ちます。汎用タイルキャッシュの実装は **UNVERIFIED** です。Rust 側のテキスト抽出、文字境界、アウトライン API も B の設計参照になります。
- **ライセンス**。アプリは MIT、Cargokit は別著作権の MIT、Android の PDFium は前述の独自通知が必要です。`rust/Cargo.toml` には `unrar-rs` など PDF と無関係な依存もあるため、アプリ全体を移植する場合の全依存・素材監査は **UNVERIFIED** です。

## 8. 具体的な再利用候補

| パスと関数・モジュール | 再利用方法 | 理由 |
|---|---|---|
| `pdfrx/packages/pdfrx/lib/src/widgets/pdf_viewer.dart` の `PdfViewer`、`pdf_text_searcher.dart` の `PdfTextSearcher` | 依存として利用 | A のタブレット用ズーム、スクロール、検索、選択の初期実装を短縮 |
| `pdfrx/packages/pdfrx_engine/lib/src/pdf_document.dart` の `assemble()`、`encodePdf()` | 依存として利用 | A でページ組み替え・保存を既存の文書所有者に任せられる |
| `pdfrx/packages/pdfrx/lib/src/widgets/pdf_image_cache_budget.dart` の `PdfImageCacheBudget` | 設計参照 | B の描画画像をページ枚数とバイト予算で管理する際の参照 |
| `pdfrx/packages/pdfium_dart/src/pdfrx_pdfium_gate.c` の `pdfrx_pdfium_gate_*` | 設計参照 | native call の直列化と、プロセス内での初期化調停を検討する根拠 |
| `pdfium-render/src/pdfium.rs` の `bind_to_statically_linked_library()`、`src/pdf/bitmap.rs` の `as_rgba_bytes()` | 依存として利用 | B の iOS リンクと Flutter への RGBA 受け渡しの出発点 |
| `pdfium-binaries/steps/07-stage.sh` と `steps/08-licenses.sh` | 設計参照 | ABI ごとの pack、ライセンス収集、GN 設定の記録。Windows 静的分岐は実装時に修正・検証が必要 |
| `hayro/hayro/src/lib.rs` の `render_into()` と `hayro/hayro-write/src/lib.rs` の `extract_pages_to_pdf()` | 依存として利用 | C の描画評価とページ抽出を標準 API で試せる |
| `flutter_rust_bridge/frb_codegen/assets/integration_template/cargokit/` | 公式 generator のテンプレートから生成 | Android／iOS の Rust ライブラリ組み込みを既存テンプレートに委ねられる |
| `rinf/rust_crate/src/interface_os.rs` の `send_rust_signal_real()` | 依存として利用、または設計参照 | Rust→Dart の別添バイト列の明示的な所有権移転を評価できる |
| `Ferrous/rust/src/api/pdf.rs` の `with_document()`、`render_pdf_page()` | 設計参照 | 文書キャッシュ、RGBA、古い描画要求を抑制する構成。旧 `pdfium-render` 固有の API は移植時に読み替える |
| `Ferrous/lib/features/reader/controllers/pdf_page_controller.dart` の `PdfGpuImageCache` | MIT 通知を添えて必要部分をコピー可能 | `ui.Image` の寿命管理の出発点。複数文書やタイルを扱うなら、キャッシュキーに文書世代・ページ・倍率・領域が必要 |

## 9. 設計比較と推奨

| 選択肢 | PDFium と文書の所有者 | 強み | 主な開発・配布リスク | 判断 |
|---|---|---|---|---|
| **A. pdfrx が PDFium を管理し、Rust は非 PDFium 処理** | `pdfrx`。Rust は必要に応じて `lopdf` 等で文書構造を処理 | Flutter ビューア、検索、選択、リンク、部分描画、Apple 組み込みを利用可能。通常描画でピクセルを Rust ブリッジに通す必要がない | 注釈・フォーム編集要件によって公開 API が不足。Rust が構造編集した後は文書を開き直し、表示・検索キャッシュを更新する必要がある。`lopdf` の互換性と許諾は本調査範囲外で **UNVERIFIED** | **初期リリース推奨** |
| **B. Rust の pdfium-render が PDFium を管理** | Rust。Flutter は bytes または platform texture を表示 | 文書・レンダー・編集・保存を一箇所で管理。注釈とフォームの変更 API が豊富。Ferrous に Android の参考実装あり | iOS の device／simulator リンク、ABI 固定、Android ABI ごとのパッケージ、タイル、検索、選択 UI を自前で統合。platform texture はプラットフォーム別実装が必要。bytes 方式のバッファコストは **UNVERIFIED** | Rust 所有の編集が製品要件なら採用 |
| **C. Hayro で純 Rust 描画** | Rust。`hayro-syntax`、`hayro-interpret`、`hayro` | PDFium のビルド・署名・ABI 管理が不要。解析と描画を Rust 側で統合しやすい | 透明グループの既知の制限。CJK、帳票、複雑な画像や色の互換性、検索・選択・フォームの補完、Rust 1.92 を含むモバイルビルドの検証が必要 | 互換性目標を限定できる場合、または比較評価用 |

**A では PDFium の所有者を一つにし、Rust との境界をファイルまたは文書バイトに置きます。** ページの並べ替えや抽出が `pdfrx` で足りる場合は、同じ API で保存できます。Rust で構造を変更する場合は結果を別の文書リビジョンとして開き、その時点で表示・検索・サムネイルを更新します。これで二言語間の PDFium ハンドル共有とロック統合を避けられます。

出荷前に優先するのは、**署名済み iPad／Android リリースビルドでの PDFium 起動、採用バイナリのライセンス同梱、代表的な日本語・暗号化・フォーム・大容量 PDF での表示と保存の往復**です。製品の中心がフォーム入力や注釈作成になり、Rust が開いている文書の状態を一元管理する必要があると分かった時点で B を選びます。その場合はまず固定 ABI の PDFium と RGBA を返す FRB 経路で描画・編集・署名を通し、タブレット実測で転送が支配的な場合に texture を評価する順序が妥当です。