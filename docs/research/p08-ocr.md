# P08 下調べ: 日本語 OCR・検索可能 PDF 化（M5）の方式比較

- 作成日: 2026-12-11
- 対象マイルストーン: M5（検索可能 PDF 化・日本語 OCR）
- 関連資料（重複を避け本稿で補完）:
  - [POC_PLAN.md](../POC_PLAN.md)（P08: 日本語 OCR 比較）
  - [OSS_RESEARCH.md](../OSS_RESEARCH.md)（§2.3 OCR 欄、R12〜R14 フォント/サブセット資産）
  - [2026-12-09-edit-generate-ocr.md](2026-12-09-edit-generate-ocr.md)（OCR 節: `ocrs` / `ocrs-cjk` のコード構造・依存・ライセンス初期調査）
  - [LICENSE_POLICY.md](../LICENSE_POLICY.md) / [ADR-0008](../adr/0008-project-license.md) / [ADR-0009](../adr/0009-freetext-japanese-font.md)

> **記述ルール**: Web 上の一次情報（公式ドキュメント・LICENSE 原文・リリースノート）を確認し、出典 URL と確認日（`2026-12-11`）を付記した。一次情報・実機・ビルドで確認できていない事項は **UNVERIFIED** と明記し、推測で補完しない。「未検証（技術確認）」と「要オーナー判断（費用・規約・配布方針）」を区別する。

> **オーナー決定（2026-12-11、DECISIONS D-011）**: Android は ML Kit を第一候補（PDF・画像・認識文章が外部送信されないことを通信確認のうえ採用、利用統計送信はプライバシーポリシーに明記）。iOS は最低対応 15 を維持し日本語 OCR のみ iOS 16 以上に限定する方式を検討。縦書きは段階対応。容量増は最小限、追加モデルはオンデマンドダウンロードを検討。下記 1.2 の「要オーナー判断」はこれで解消。

---

## 1. 結論（エグゼクティブサマリー）

### 1.1 OS 別の第一候補と理由

| OS | 第一候補（初期採用案） | 次点 / 代替案（縦書き・完全 FOSS 要件時） | 理由 |
|---|---|---|---|
| **iOS** | **Apple Vision**（`VNRecognizeTextRequest` / Revision 3、iOS 16.0+） | **PaddleOCR PP-OCRv5 mobile**（公式重み＋自前 ONNX 変換＋軽量推論ランタイム） | OS 標準でアプリサイズ増 0 MB・完全オフライン・外部送信ゼロ・追加ライセンス不要。ただし **iOS 16.0+ 必須**（現行 `IPHONEOS_DEPLOYMENT_TARGET = 15.0` との差分あり）かつ **縦書き直接非対応**。 |
| **Android** | **条件付きで Google ML Kit Text Recognition v2 Japanese（バンドル版）** または **PaddleOCR PP-OCRv5 mobile** | **PaddleOCR PP-OCRv5 mobile**（規約・FOSS・縦書き重視時） | ML Kit バンドル版は軽量（公式値 約 4 MB/ABI）で初回からオフライン動作し、`Symbol`（文字単位）座標と縦書きにも対応。ただし **プロプライエタリ規約かつ Google へのテレメトリ自動送信（オプトアウト API なし）** があり、オーナーの規約・プライバシー判断が必要。テレメトリや非 FOSS 依存を許容しない場合は **PaddleOCR PP-OCRv5 mobile（Apache-2.0）** が第一候補となる。 |

- **共通の設計方針**: Flutter 側に `OcrAdapter` 抽象を置き、OS 標準 OCR は **Platform Channel（Swift / Kotlin）** に隔離する。OCR からは「テキスト・四隅/矩形座標・読み順・信頼度・書字方向」だけを返し、**検索可能 PDF 化（`3 Tr` 不可視テキスト層）は Rust 側で共通実装**する。これにより将来、縦書き特化や F-Droid 向け FOSS ビルド・デスクトップ対応時に PaddleOCR（ONNX / RTen）へ差し替え可能になる。
- **既存資産の活用**: 検索可能 PDF の不可視テキスト層は、M3/W1 で構築済みの `annotations::text_font::EmbeddedFont`（Noto Sans JP OFL-1.1 + `subsetter` + `skrifa`、Type0/Identity-H + `ToUnicode`）と `page_overlays`（`q`/`Q` 隔離・`/Rotate`・`CropBox` 変換・`/Resources` 複製）の設計資産をそのまま応用できる（`printpdf` の新規追加は必須ではない）。

### 1.2 残る検証項目と要オーナー判断の区別

#### 未検証（UNVERIFIED — PoC P08 で技術確認する項目）
1. **日本語 4 類型（横書き・縦書き・ルビ付き・縦横混在）の実機 CER と速度・ピーク RAM**: 5 候補を同一日本語テストセットで実測した公開ベンチマークは確認できず、モバイル実機値はすべて **UNVERIFIED**。
2. **Apple Vision `.accurate` での日本語座標粒度**: `VNRecognizedText.boundingBox(for:)` が日本語で実質「文字単位」か「文節/単語単位」か、縦書き 90 度回転ワークアラウンドの CER、VisionKit `ImageAnalyzer` から文字/行座標を取り出せるかは実機 **UNVERIFIED**。
3. **ML Kit Japanese バンドル版の実測 AAB/APK サイズ増・縦書き/ルビ精度・非 GMS 端末での実動作**: 公式文書は「約 4 MB/ABI」と記載するが、日本語モデルの実測増分・縦書き読み順精度・GMS なし端末でのクラッシュ有無は **UNVERIFIED**。
4. **PaddleOCR PP-OCRv5 mobile のモバイル推論実行**: 公式重みの自前 `paddle2onnx` 変換物を RTen（純 Rust）または ONNX Runtime Mobile（Minimal Build）で Android/iOS 実機実行した際の演算子互換・バイナリ増分・速度・RAM は **UNVERIFIED**。
5. **検索可能 PDF（`3 Tr` + `ToUnicode`）の外部ビューア互換性**: 生成 PDF の日本語検索・選択範囲ハイライト・コピー結果（特に縦書き・回転・CropBox ページ）が PDFium / Acrobat / Apple Preview / pdf.js で一致するかは **UNVERIFIED**。

#### 要オーナー判断（費用・規約・プライバシー・配布方針）
1. **Android ML Kit の利用規約とテレメトリ送信の可否（最重要）**: ML Kit は画像・認識結果を送信しないが、**端末情報・アプリ情報・利用メトリクスを Google へ自動送信し、公式の無効化 API がない**。本アプリのプライバシー要件（[REQUIREMENTS.md](../REQUIREMENTS.md) §4「外部送信はアナリティクス無し既定、広告 SDK のみ」）および Google Play Data Safety 申告との整合についてオーナー承認が必要。
2. **Apache-2.0 リポジトリでのプロプライエタリ SDK 依存と Play 以外配布（F-Droid 等）の扱い**: Google Play 専用なら ML Kit バンドル版も技術上組込可能だが、F-Droid 公式配布や純 FOSS ビルドを将来想定するならビルドフレーバー分離（ML Kit 除外）または PP-OCRv5（Apache-2.0）採用の判断が必要。
3. **iOS の OCR 対応最小 OS バージョン**: 現行設定は `IPHONEOS_DEPLOYMENT_TARGET = 15.0`。Apple Vision 日本語は **iOS 16.0+** 必須のため、「アプリ全体は iOS 15 維持し OCR のみ iOS 16+ 限定（15 では非表示/案内）」とするか「最小 OS を iOS 16.0 へ引き上げる」かの判断。
4. **縦書き・ルビ対応の優先度とアプリサイズ増の許容上限**: 縦書き書籍 PDF の実用精度を重視する場合、Apple Vision 単体では不足する可能性が高い。PP-OCRv5 mobile 同梱（モデル約 21 MB + ランタイム数〜20 MB、またはオンデマンド配信）を許容するか、横書き優先で開始するかの判断。
5. **費用**: 今回比較した 5 候補はいずれも**利用料無料（従量課金なし）**。ただし Apple Developer / Google Play 登録以外の追加課金（クラウド OCR API 等）は本アプリ方針（D-004）に反するため対象外。

---

## 2. 比較表（5 候補）

| 観点 | (1) iOS Apple Vision | (2) Android ML Kit v2 Japanese | (3) Tesseract 5 + `jpn`/`jpn_vert` | (4) PaddleOCR PP-OCRv5 mobile | (5) `ocrs` / `ocrs-cjk`（補完・更新） |
|---|---|---|---|---|---|
| **対象 OS** | iOS 16.0+（`ja-JP`） | Android API 23+（※iOS 版もあるが約 38 MB 増） | Android / iOS / Desktop（C++ クロスビルド） | Android / iOS / Desktop（ONNX/RTen/ORT） | Android / iOS / Desktop（純 Rust / RTen） |
| **日本語（横書き）** | 高精度との報告多い（実測 **UNVERIFIED**） | 対応（実測 **UNVERIFIED**） | 対応だが現代 DNN 系に劣る傾向（実測 **UNVERIFIED**） | 単一モデルで日本語対応。公式多言語平均 81.29%（日本語単体 CER **UNVERIFIED**） | `ocrs` 既定モデルは CJK 非対応。`ocrs-cjk` は PP-OCRv5 依存（実測 **UNVERIFIED**） |
| **日本語（縦書き）** | `VNRecognizeTextRequest` 直接非対応（専用フラグなし。90°回転や `ImageAnalyzer` は要検証） | v2 日本語モデルで対応とされるが複雑レイアウト精度は **UNVERIFIED** | `jpn_vert` + `--psm 5` で対応可だが崩れやすい | PP-OCRv5 で縦書き強化（日本語縦書き CER **UNVERIFIED**） | `layout_analysis.rs` の縦書き列順・精度は **UNVERIFIED** |
| **日本語（ルビ・混在）** | 本文混入しやすいとの報告（**UNVERIFIED**） | **UNVERIFIED** | ルビ混在で CER が急悪化しやすい | ルビは本文混入・脱落の課題あり（**UNVERIFIED**） | **UNVERIFIED** |
| **オフライン動作** | **完全オフライン**（OS 内蔵） | バンドル版: **初回からオフライン可** / 非バンドル版: 初回 GMS 通信必須 | **完全オフライン** | **完全オフライン**（モデル同梱または事前取得） | **完全オフライン**（モデル同梱または事前取得） |
| **端末内処理 / 外部送信** | **端末内完結・外部送信なし** | 画像は端末内処理。ただし **診断/利用メトリクスを Google へ自動送信（無効化 API なし）** | **端末内完結・外部送信なし** | **端末内完結・外部送信なし** | **端末内完結・外部送信なし** |
| **アプリサイズ増（目安）** | **0 MB** | 非バンドル: **約 260 KB/ABI** / バンドル: **約 4 MB/ABI**（※実測 **UNVERIFIED**） | 本体 C++ 10〜25 MB + `tessdata_fast` 5.5 MB（`best` 28 MB） | モデル約 **21 MB**（det 4.7 + rec 16）+ 推論ランタイム（ORT 15〜35 MB / RTen 数 MB ※**UNVERIFIED**） | `ocrs-cjk` は RTen（数 MB ※**UNVERIFIED**）+ PP-OCRv5 モデル（mobile 約 21 MB / server 約 165 MB） |
| **座標粒度** | `boundingBox(for:)`（`.accurate` は公式上 **単語単位**、`.fast` は文字単位だが日本語非対応） | Block / Line / Element / **Symbol（日本語は 1 文字単位）** + 四隅座標・角度 | `ResultIterator` で文字（`RIL_SYMBOL`）/ 単語 / 行座標を取得可 | 検出は行ポリゴン。文字単位は CTC タイムステップからの推定が必要（**UNVERIFIED**） | 行・単語単位（文字単位の日本語精度は **UNVERIFIED**） |
| **ライセンス** | Apple OS フレームワーク（Apple SDK 規約） | **プロプライエタリ**（Google ML Kit Terms of Service） | 本体・`tessdata*`: **Apache-2.0** / Leptonica: **BSD-2-Clause** | コード・公式重み・`Paddle2ONNX`: **Apache-2.0** / ORT: **MIT** / RTen: **MIT OR Apache-2.0** | コード: **MIT OR Apache-2.0**。`ocrs` 既定重み: **CC-BY-SA-4.0**（要注意）。`ocrs-cjk` は外部 PP-OCRv5 重み依存 |
| **Apache-2.0 アプリ同梱可否・表示義務** | OS API 呼出のため同梱不要・表示義務なし | 非 FOSS バイナリ。Google Play 配布は技術上可だが **要オーナー判断**。F-Droid 公式は不可 | **同梱可**。Apache-2.0 / BSD-2-Clause の NOTICE・著作権表示が必要 | **同梱可**。Apache-2.0 / MIT の NOTICE・著作権表示が必要（自前 ONNX 変換推奨） | `ocrs` 既定重みは CC-BY-SA-4.0 のため同梱非推奨。`ocrs-cjk` + 公式 Apache-2.0 重みなら **同梱可**（NOTICE 必要） |
| **Flutter からの呼び出し** | Platform Channel（Swift） | Platform Channel（Kotlin） | FFI（Rust/C++）または Platform Channel | FFI（Rust + RTen/ORT）または Platform Channel | FFI（FRB 経由で Rust 直接呼び出し） |

---

## 3. 各候補の詳細調査（一次情報ベース）

### 3.1 (1) iOS Apple Vision（`VNRecognizeTextRequest` / `RecognizeTextRequest`）

- **一次情報（確認日: 2026-12-11）**:
  - Apple Developer Documentation — `VNRecognizeTextRequest`: https://developer.apple.com/documentation/vision/vnrecognizetextrequest
  - Apple Developer Documentation — `VNRecognizeTextRequestRevision3`: https://developer.apple.com/documentation/vision/vnrecognizetextrequestrevision3
  - Apple Developer Documentation — `VNRecognizedText.boundingBox(for:)`: https://developer.apple.com/documentation/vision/vnrecognizedtext/boundingbox(for:)
  - Apple Developer Documentation — `RecognizeTextRequest`（iOS 18 Swift API）: https://developer.apple.com/documentation/vision/recognizetextrequest
  - Apple Developer Documentation — VisionKit `ImageAnalyzer`: https://developer.apple.com/documentation/visionkit/imageanalyzer

- **日本語対応 OS バージョンと認識レベル**:
  - 日本語（`ja-JP`）は **iOS 16.0 以降**の `VNRecognizeTextRequestRevision3`（および iOS 18 の Swift API `RecognizeTextRequest`）で正式対応。
  - 認識レベルは **`.accurate` が必須**。`.fast` パスは主にラテン文字系向けであり、日本語（`ja-JP`）は `.accurate` 側でのみサポートされる（実行時に `VNRecognizeTextRequest.supportedRecognitionLanguages(for:revision:)` で動的照会可能）。
  - **現行プロジェクトとの整合**: `app/ios/Runner.xcodeproj/project.pbxproj` の `IPHONEOS_DEPLOYMENT_TARGET` は現在 `15.0`。iOS 15 では Vision 日本語 OCR が利用できないため、実行時 `#available(iOS 16.0, *)` ガードで機能を制御するか、デプロイターゲット引き上げの判断が必要（**要オーナー判断**）。

- **縦書き対応**:
  - `VNRecognizeTextRequest` および iOS 18 の `RecognizeTextRequest` には、**縦書き方向を指定する専用プロパティ・モードが存在しない**。縦書き画像をそのまま渡すと認識漏れ・語順崩壊が起きやすいことが開発者コミュニティで継続して報告されている。
  - iOS 17 以降の標準「テキスト認識表示（Live Text）」や VisionKit の `ImageAnalyzer` はシステム側で縦書き認識を改善しているが、`ImageAnalyzer` は主に対話 UI（`ImageAnalysisInteraction`）や全文 `transcript` 取得向けであり、検索可能 PDF 生成に必要な **文字/行ごとの精密な矩形座標を安定取得できるか・縦書き読み順が保たれるかは UNVERIFIED**。
  - 回避策として入力画像を 90 度回転して横書きとして認識し座標を逆変換する手法があるが、句読点・約物（ー、（）など）や縦中横・混在数字で誤認識が起きやすく、実用 CER は **UNVERIFIED**。

- **文字単位の座標の有無**:
  - `VNRecognizedText.boundingBox(for: Range<String.Index>) throws -> VNRectangleObservation?` が存在する。
  - ただし Apple 公式ドキュメントは明確に、**`.fast` は文字単位（character-level）精度、`.accurate` は単語単位（word-level）精度**と記載している（`.accurate` で単語内部分範囲を渡すと単語全体の矩形が返る挙動）。
  - 日本語は空白区切りがないため、`.accurate` で `boundingBox(for:)` に 1 文字ずつ渡した際に形態素/文節単位になるのか文字単位に補間されるのかは **実機 UNVERIFIED**（検索可能 PDF では行単位の矩形＋字幅スケーリングでも実用化できるが、選択範囲のズレ確認が必要）。
  - 座標系は画像正規化座標 `[0.0, 1.0]`、**原点は左下**（PDF ユーザー空間と Y 軸向きが同じ点は実装上扱いやすい）。

- **オフライン・プライバシー・サイズ・ライセンス**:
  - OS 内蔵フレームワークのため **完全オフライン・端末内処理完結・外部送信なし・アプリサイズ増 0 MB**。
  - ライセンス上の同梱物・NOTICE 追加なし（Apple Developer Program License Agreement の範囲内）。

---

### 3.2 (2) Android Google ML Kit Text Recognition v2 Japanese

- **一次情報（確認日: 2026-12-11）**:
  - Google for Developers — Text Recognition v2 Android ガイド: https://developers.google.com/ml-kit/vision/text-recognition/v2/android
  - Google for Developers — ML Kit リリースノート: https://developers.google.com/ml-kit/release-notes
  - Google for Developers — ML Kit Terms of Service: https://developers.google.com/ml-kit/terms
  - Google for Developers — Android Data Disclosure（Play Data Safety 向け）: https://developers.google.com/ml-kit/android-data-disclosure

- **バンドル版 vs 非バンドル版、オフライン可否、APK サイズ増**:
  - **動作要件**: `minSdkVersion >= 23`（Android 6.0+）。
  - **バンドル版（静的リンク）**:
    - 依存: `com.google.mlkit:text-recognition-japanese:16.0.1`（バージョンは導入時に最新確認）
    - オフライン: **初回起動時から完全オフラインで動作**（モデル同梱）。
    - サイズ増（公式記載）: **約 4 MB / スクリプト・アーキテクチャ**（AAB 配信時は端末 ABI 分のみ、Universal APK では対応 ABI 数倍）。※日本語モデルの実際の AAB/APK 増分はビルド実測 **UNVERIFIED**。
  - **非バンドル版（動的ダウンロード）**:
    - 依存: `com.google.android.gms:play-services-mlkit-text-recognition-japanese`（`16.0.2` 等）
    - オフライン: **初回利用時に Google Play 開発者サービス（GMS）経由でモデルダウンロード（通信必須）**。完了後はオフライン実行可。
    - サイズ増（公式記載）: **約 260 KB / スクリプト・アーキテクチャ**。
  - 本アプリは「原則オフライン完結（D-004）」のため、ML Kit を選ぶ場合は **バンドル版が前提**（非バンドル版は初回オフライン不可）。

- **座標構造・縦書き対応**:
  - 出力階層: `Text` → `TextBlock` → `Line` → `Element` → **`Symbol`**。公式仕様上、非ラテン文字（日本語等）の `Symbol` は **1 文字単位** に対応し、`boundingBox`、`cornerPoints`、回転角（`angle`）、信頼度（`confidence`）を保持する。
  - v2 日本語モデルは縦書き・横書き双方のテキスト検出に対応するとされるが、縦書き書籍・ルビ付き・段組みの正確な読み順および CER は **実機 UNVERIFIED**。

- **利用規約・データ送信（最重要の懸念点 / 要オーナー判断）**:
  - **入力データ**: ML Kit Terms of Service 上、画像・認識テキスト本体は**完全に端末内処理**であり、Google サーバーへは送信されない。
  - **テレメトリ自動送信**: 同 Terms of Service および Android Data Disclosure により、ML Kit SDK は**端末情報（メーカー・機種・OS・ML アクセラレータ）、アプリ情報（パッケージ名・バージョン）、インストール単位の識別子、API 利用・性能メトリクス**を HTTPS 経由で Google サーバー（DataTransport / Firelog 基盤）へ自動送信する。Google は性能測定・デバッグ・改善・不正利用検知に利用し、第三者提供はしないとしている。
  - **オプトアウト不可**: SDK にテレメトリを停止する**公式 API / フラグは存在しない**（Manifest から `JobInfoSchedulerService` を `tools:node="remove"` で除去する非公式ワークアラウンドはあるが、規約適合性・SDK 動作安定性は保証されず採用非推奨）。また、本アプリはホーム画面広告 SDK のため `INTERNET` 権限を保持する予定であり、権限剥奪による遮断もできない。
  - **開発者義務**: Terms of Service 上、ML Kit のメトリクス送信について利用者へ告知し、Google Play Data Safety セクションへ適切に申告する責任はアプリ開発者にある。

- **ライセンス・Play 以外の配布（F-Droid / 非 GMS 端末）への影響**:
  - SDK バイナリは **Google ML Kit Terms of Service 下のプロプライエタリソフトウェア**（リバースエンジニアリング禁止条項あり）。Apache-2.0 のアプリソースコードから外部依存として利用すること自体は法的には可能だが、成果物バイナリは純 FOSS ではなくなる。
  - **非 GMS 端末（Huawei / de-Googled Android / サイドロード APK）**: 非バンドル版は GMS 必須で動作不可。バンドル版はモデルが同梱されるため非 GMS 端末でも動作し得るが、実機検証は **UNVERIFIED**。
  - **F-Droid 公式リポジトリ**: 非 FOSS な Google Maven バイナリ（`com.google.mlkit`）を含むため **審査不可（採用できない）**。将来 F-Droid 配布や FOSS フレーバーを提供する場合は Gradle productFlavor で ML Kit を切り離す設計が必要。

---

### 3.3 (3) Tesseract（`jpn` / `jpn_vert`）

- **一次情報（確認日: 2026-12-11）**:
  - Tesseract OCR 本体（5.4.x / 5.5.x）: https://github.com/tesseract-ocr/tesseract （`LICENSE`: Apache-2.0）
  - Leptonica: https://github.com/DanBloomberg/leptonica （`leptonica-license.txt`: BSD-2-Clause）
  - `tessdata_fast`（4.1.0）: https://github.com/tesseract-ocr/tessdata_fast （`LICENSE`: Apache-2.0）
  - `tessdata_best`（4.1.0）: https://github.com/tesseract-ocr/tessdata_best （`LICENSE`: Apache-2.0）
  - `tessdata`（4.1.0、レガシー＋LSTM 混成）: https://github.com/tesseract-ocr/tessdata （`LICENSE`: Apache-2.0）

- **`jpn` / `jpn_vert` traineddata の版・サイズ・ライセンス**:
  - いずれも **Apache-2.0**（商用利用・改変・再配布可、著作権表示とライセンス同梱が必要）。公式リリース版は 4.1.0 系（Tesseract 4/5 の LSTM エンジン互換）。

  | 系統 | 特性 | `jpn.traineddata`（横） | `jpn_vert.traineddata`（縦） | モバイル向きか |
  |---|---|---|---|---|
  | `tessdata_fast`（4.1.0） | 8-bit 整数量子化・高速 | 約 2.3〜2.5 MB | 約 3.0 MB | △（サイズ最小だが精度課題） |
  | `tessdata_best`（4.1.0） | 浮動小数点・高精度 | 約 13.7 MB | 約 14.3 MB | ×（サイズ大・低速） |
  | `tessdata`（4.1.0） | レガシー＋LSTM 混成 | 約 34 MB 前後 | 提供あり（実サイズ **UNVERIFIED**） | ×（モバイル過大） |

- **モバイルでのサイズ・速度・精度**:
  - **バイナリサイズ**: C++ ライブラリ（`libtesseract` + `libleptonica` + 画像コーデック）のモバイルビルドで **約 10〜25 MB**（対象 ABI 数・最適化に依存）に加え、モデル 5.5 MB（`fast` 縦横）〜 28 MB（`best` 縦横）が必要。
  - **速度・メモリ**: CPU バウンドで中位端末でも 1 ページあたり **1〜4 秒以上**、ピーク RAM 50〜150 MB 程度を消費しやすいとされる（実測 **UNVERIFIED**）。
  - **日本語精度**: `jpn_vert` + `--psm 5` で縦書き認識自体は可能だが、レイアウト解析が古典的であり、ルビ・段組み・斜めスキャン・影のある紙面では文字化け・順序崩壊が起きやすく、現代の DNN 系（PP-OCRv5 / Apple Vision / ML Kit）に精度で大きく劣る報告が多い。
  - **位置づけ**: ライセンスは極めてクリーンだが、モバイルでの「サイズ・速度・日本語精度」の総合バランスが悪く、**第一候補にはしない**（PoC のベースライン比較対象としてのみ残す）。

---

### 3.4 (4) PaddleOCR PP-OCRv5 系

- **一次情報（確認日: 2026-12-11）**:
  - PaddleOCR 公式リポジトリ（v3.0〜3.3 系で PP-OCRv5 提供）: https://github.com/PaddlePaddle/PaddleOCR （`LICENSE`: Apache-2.0）
  - 公式 Hugging Face モデルカード（Apache-2.0 明記）:
    - https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det （約 4.7 MB）
    - https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec （約 16 MB）
    - https://huggingface.co/PaddlePaddle/PP-OCRv5_server_det （約 84.3 MB）
    - https://huggingface.co/PaddlePaddle/PP-OCRv5_server_rec （約 81 MB）
  - Paddle2ONNX: https://github.com/PaddlePaddle/Paddle2ONNX （`LICENSE`: Apache-2.0）
  - 第三者 ONNX 配布リポジトリ（参考）:
    - https://huggingface.co/marsena/paddleocr-onnx-models （Apache-2.0 表示）
    - https://huggingface.co/monkt/paddleocr-onnx （Apache-2.0 表示）
  - ONNX Runtime: https://github.com/microsoft/onnxruntime （`LICENSE`: MIT）、カスタムビルド指針 https://onnxruntime.ai/docs/build/custom.html
  - RTen（純 Rust 推論エンジン）: https://github.com/robertknight/rten （`MIT OR Apache-2.0`）

- **日本語対応とモデルサイズ**:
  - PP-OCRv5 の標準認識モデル（`PP-OCRv5_mobile_rec` / `PP-OCRv5_server_rec`）は、単一モデルで **簡体字中国語・繁体字中国語・ピンイン・英語・日本語** の 5 文字タイプをカバーし、縦書き・手書き・レア文字への対応を強化している。
  - 公式ドキュメント記載の多言語平均認識精度は `PP-OCRv5_mobile_rec` が約 81.29%、`PP-OCRv5_server_rec` が約 86.38%。ただし日本語単独（横・縦・ルビ）での公式 CER 内訳は **UNVERIFIED**。
  - モバイル同梱可能なのは **`mobile` 系（det 4.7 MB + rec 16 MB ≒ 約 21 MB）** まで。`server` 系（合計約 165 MB）はアプリ同梱には非現実的。テキスト方向分類モデル（`doc_ori` / `textline_ori`）を追加する場合はさらに数 MB 増（要確認）。

- **重みのライセンスと ONNX 変換の来歴**:
  - PaddleOCR コード・PP-OCRv5 公式重み・`Paddle2ONNX` のいずれも **Apache-2.0** であり、本アプリ（Apache-2.0）への同梱・商用利用が可能（NOTICE と著作権表示が必要）。
  - **ONNX 変換の来歴管理（重要）**: Hugging Face 上の第三者変換リポジトリ（`marsena/paddleocr-onnx-models` や `monkt/paddleocr-onnx`）も Apache-2.0 を標榜しているが、変換手順・量子化有無・同梱辞書の来歴や改ざん非存在を第三者バイナリだけで担保するのはリスクがある。採用時は **PaddlePaddle 公式重み（`PaddlePaddle/PP-OCRv5_mobile_*`）から、CI 上で公式 `Paddle2ONNX` を使って再現可能に自前変換し、元重みの URL・コミット・SHA-256 を記録する** 運用が望ましい。

- **モバイル推論ランタイムのサイズと課題**:
  - **ONNX Runtime（MIT）**:
    - 既製フルビルド: Android `libonnxruntime.so` 約 15〜20 MB/ABI、iOS `arm64` 静的ビルド約 30〜35 MB（シミュレータ込み xcframework 30〜65 MB）。PP-OCRv5 mobile 重み（21 MB）と合算すると **35〜55 MB 増**となり重い。
    - Minimal Build（`.ort` 変換 + `--include_ops_by_config`）で大幅に削減可能だが、モデル更新のたびに Android/iOS 両方のカスタムビルド保守が必要。
  - **RTen（MIT OR Apache-2.0、純 Rust）**:
    - 依存が少なく release ビルド時のエンジン本体は数 MB 規模と軽量（Android/iOS 実測 **UNVERIFIED**）。既存の Rust コア（FRB）に統合しやすい。
    - ただし PP-OCRv5 mobile の全 ONNX 演算子が RTen で誤差なく動くか、ARM64 NEON での推論速度・ピーク RAM が実用域かは **UNVERIFIED**。
  - **文字単位座標の注意**: PP-OCRv5 の検出器（DBNet 系）は行/領域ポリゴンを出力し、認識器（SVTR/CTC 系）は行文字列を出力する。検索可能 PDF で単語・文字単位にハイライト位置を合わせるには、CTC のフレーム時刻から文字位置を推定するか、行ボックス幅を字幅比で按分する後処理が必要。

---

### 3.5 (5) `ocrs` / `ocrs-cjk`（既存調査の補完・更新点のみ）

既存調査（[2026-12-09-edit-generate-ocr.md](2026-12-09-edit-generate-ocr.md) OCR 節、[OSS_RESEARCH.md](../OSS_RESEARCH.md) §2.3）でコード構成・RTen 依存・S3/HF 取得先は確認済み。ここでは一次情報調査による **補完・更新点のみ** を記す（確認日: 2026-12-11）。

- **`ocrs`（`robertknight/ocrs`）の既定モデルが CC-BY-SA-4.0 である一次理由を確認**:
  - 既定モデル（https://github.com/robertknight/ocrs-models / Hugging Face `robertknight/ocrs`）は、学習データセット（HierText、CC-BY-SA-4.0）の条件を引き継ぐため **CC-BY-SA-4.0** で公開されている。
  - 本アプリ（Apache-2.0）へ CC-BY-SA-4.0 の重みを同梱すると、改変・派生時の ShareAlike 義務やライセンス境界の法務リスクが生じるため、**`ocrs` 既定モデルは不採用**とするのが安全。また上流 `ocrs` 本体（0.13.1/0.14.0 系）は引き続き CJK 既定対応を持たない。
- **`ocrs-cjk`（`kent-tokyo/ocrs-cjk`）の位置づけ更新**:
  - 既存調査では `ocrs-cjk` が参照する PP-OCRv5 ONNX（`marsena/paddleocr-onnx-models`）のライセンス来歴が `UNVERIFIED` だった。今回、上流 `PaddlePaddle/PP-OCRv5_*` 重みと `Paddle2ONNX` が **Apache-2.0** であることを確認できたため、「`ocrs-cjk`（またはその CJK 前後処理・RTen 呼び出し設計）＋ **自前変換した PP-OCRv5 mobile ONNX**」の組み合わせであればライセンス障壁は解消できる見通し。
  - ただし `ocrs-cjk` 自体は `2026-12-09` 時点でスター 3・0.1.0 段階であり、`2026-12-09` 以降の更新内容・縦書き列順・ARM64 モバイル実測は **UNVERIFIED**。直接依存より「PP-OCRv5 を RTen で動かす参照実装・PoC 候補」として扱うのが妥当。

---

## 4. 日本語 OCR 精度の公開ベンチマーク状況

- **一次情報確認結果（2026-12-11）**:
  - 本稿の比較対象（Apple Vision / Google ML Kit v2 Japanese / Tesseract / PaddleOCR PP-OCRv5 / ocrs-cjk）を**同一の日本語評価コーパス（横書き・縦書き・ルビ・縦横混在）かつモバイル環境で横断比較した査読付き・公的ベンチマークは確認できなかった（UNVERIFIED）**。
  - 確認できた断片的な公開情報・傾向は以下の通り（いずれも試験条件が異なるため直接比較不可）:
    - **PaddleOCR PP-OCRv5**: 公式ドキュメントに多言語テストセットでの平均精度（mobile 81.29%、server 86.38%）が記載。技術ブログ等の個別検証では印刷日本語・縦書きで Tesseract より大幅に低い CER を示す報告がある一方、中国語・英語に比べると日本語固有表現や小フォントのルビで精度が落ちる指摘がある。
    - **Apple Vision**: 日本語横書き印刷物での実用精度は高いとの開発者報告が多いが、公式 CER 公開値はなく、`VNRecognizeTextRequest` 単体での縦書きは崩れやすい。
    - **Google ML Kit v2 Japanese**: 公式 CER 公開値なし。古い技術記事（v1 時代）には「日本語非対応」との記述が残るため混同注意（v2 で公式対応済み）。
    - **Tesseract（`jpn` / `jpn_vert`）**: 複数検証で、単一段組み横書き以外（特に縦書き＋ルビ・背景ノイズあり）で CER 20〜50% 超へ悪化しやすい傾向が報告されている。
  - **結論**: 採用判断には **P08 PoC での同一テストセット実測（CER・速度・メモリ）が必須**。

---

## 5. Flutter からの呼び出し設計（プラットフォームチャネル想定）

[ARCHITECTURE.md](../ARCHITECTURE.md) §1・§2 に従い、OCR エンジンをアプリ層から隔離する。

```text
Flutter (Dart)
  ├── UI: 検索可能PDF化ダイアログ（対象ページ範囲・進捗・キャンセル）
  ├── OcrService (抽象インターフェース)
  │     ├── MethodChannelOcrAdapter (iOS: Vision / Android: ML Kit)
  │     └── RustOcrAdapter (将来・FOSS版: FRB経由で PP-OCRv5 / RTen)
  └── PdfOcrPipeline:
        1. pdfrx (PDFium単一所有者) で対象ページを 200〜300 DPI ラスタライズ
           ※ Rust から PDFium は呼ばない（ARCHITECTURE.md §2 原則2 遵守）
        2. OcrService.recognizePage(imageBytes, width, height, langHint)
        3. 返却された OcrPageResult を FRB 経由で Rust へ渡す
        4. Rust (lopdf + EmbeddedFont + 3 Tr) で不可視テキスト層を追記し安全保存
```

### Platform Channel 設計上の注意
- **チャネル名案**: `jp.pdfnoapp.app/ocr`（`MethodChannel`）。
- **画像受け渡し**: 1 ページ（A4 300 DPI ≒ 2480×3508 px、RGBA で約 34 MB）をそのまま MethodChannel の `Uint8List` でコピー往復すると 8GB 未満の端末や低位 Android（3GB RAM 目標）で OOM リスクがある。**一時 PNG/JPEG ファイルをアプリ専用キャッシュディレクトリへ書き出し、ファイルパスを Platform Channel で渡す**方式（完了後即削除）を第一案とする。
- **返却データ構造（OS 非依存の共通 DTO）**:
  - `OcrPageResult { imageWidth, imageHeight, blocks: List<OcrBlock> }`
  - `OcrBlock { lines: List<OcrLine>, readingOrder }`
  - `OcrLine { text, quad: [Point; 4], direction: Horizontal | Vertical, confidence, elements: List<OcrSpan> }`
  - 座標は **画像ピクセル座標（左上原点）に正規化** して Dart/Rust へ渡す（iOS Vision の左下原点 `[0,1]` と Android ML Kit の左上原点 px の差異をネイティブ側アダプターで吸収する）。
- **バックグラウンド実行・キャンセル**: OCR は 1 ページ数百 ms〜数秒かかるため、iOS は `DispatchQueue.global(qos: .userInitiated)` / Swift concurrency、Android はコルーチン `Dispatchers.Default` で実行し、ページ単位のキャンセルと進捗通知を行えるようにする。
- **ビルドフレーバー分離（Android）**: ML Kit を採用する場合でも、`play` フレーバーと `foss` フレーバーで `OcrPlugin` 実装を切り替えられるよう Kotlin 側にインターフェース境界を切る。

---

## 6. 検索可能 PDF 化（不可視テキスト層）の実装上の注意

一次情報: PDF 1.7（ISO 32000-1:2008）§9.3.6 Text Rendering Mode、§9.7 Composite Fonts、§9.10.3 `ToUnicode` CMaps、§14.11.2 Page Boundaries（PDF Association 仕様索引: https://pdfa.org/resource/pdf-specification-index/ 、確認日: 2026-12-11）。

### 6.1 不可視テキスト（`3 Tr`）と `ToUnicode` CMap
- **描画モード**: `BT ... 3 Tr ... ET`（Text Rendering Mode 3: Neither fill nor stroke）を使う。透明度 0（`ca 0`）は一部ビューアや印刷スプーラで最適化削除・選択不能になる恐れがあるため使わず、仕様上の **`3 Tr`** を必須とする。
- **Type0 フォントと `ToUnicode` CMap**:
  - 日本語は `Type0` / `CIDFontType0` + `Identity-H`（縦書きは `Identity-V` も検討）で埋め込み、**`/ToUnicode` CMap を必ず付与**する。`ToUnicode` が欠けると検索・コピーが文字化けする。
  - **既存資産の再利用**: 本リポジトリには既に `core/crates/annotations` の `EmbeddedFont`（Noto Sans JP Regular OFL-1.1 + `subsetter 0.2.6` + `skrifa 0.42.1` による CFF サブセット・`/W`・`/ToUnicode` 生成）が存在する。不可視層でグリフ輪郭自体は描画されないが、多くの PDF ビューア・PDF/A 検証器は正当な埋め込みフォント＋字幅 `/W` を前提として選択ハイライト矩形を計算するため、**既存の Noto Sans JP サブセット埋め込み経路をそのまま再利用する**のが互換性・保守性ともに最も確実である（新 crate `ocr_layer` または `page_overlays` と同階層に配置すれば循環依存も避けられる）。
  - フォントに含まれない文字（異体字・絵文字等）は `ToUnicode` へ元の Unicode スカラー値をマッピングする（外観描画が不可視なので「？」への置換表示は不要だが、`ToUnicode` だけは元文字を保持することで検索・コピーを壊さない工夫が必要。検証項目とする）。

### 6.2 OCR 座標の合わせ込み（`/W`・`Tz`・`Tm`）
- OCR で得た行矩形の幅 $W_{\text{ocr}}$（PDF pt 換算）と、フォントの理論文字列幅 $W_{\text{font}}$ はフォント差・スキャン歪みにより一致しない。
- 一致させないと、ユーザーが画面上でテキストをドラッグ選択した際に**選択ハイライトが大きくズレる**。
- 対策:
  - 行（またはスパン）ごとにフォントサイズ $T_{fs}$ を矩形高さに合わせ、水平スケーリング **`Tz`**（$100 \times W_{\text{ocr}} / W_{\text{font}}$）または `Tm` の X スケール成分で幅を一致させる。
  - 文字/単語単位座標が取れる場合（ML Kit `Symbol` 等）は、`TJ` 配列のカーニング調整またはスパン単位の `Tm` でより精密に合わせ込める。
  - 傾いた行（スキューあり）は 4 点座標から回転角 $\theta$ を求め、`Tm`（`cos θ, sin θ, -sin θ, cos θ, tx, ty`）へ反映する。

### 6.3 回転（`/Rotate`）・`CropBox`・`MediaBox`・`UserUnit` の補正
- **描画画像と PDF 座標のズレ要因**:
  1. **継承属性**: `/MediaBox`、`/CropBox`、`/Rotate` は親 `/Pages` ノードから継承され得るため、ページツリーを辿って実効値を解決する必要がある（`page_overlays` / `annotations` の既存解決ロジックを再利用）。
  2. **原点オフセット**: 有効表示領域は `CropBox ∩ MediaBox`（`CropBox` 未指定時は `MediaBox`）。`CropBox` の左下 `(x0, y0)` が `(0, 0)` でない PDF では、ラスタライズ画像は `(x0, y0)` を基準に描画されるため、逆変換時に `(x0, y0)` を加算する。
  3. **`/Rotate`（0 / 90 / 180 / 270）**: ビューアが時計回りに回転して描画した画像上の座標を、未回転のページコンテンツ座標系へ逆変換して配置する（`page_overlays` の正立配置ロジックと同系。さらに `Tm` でテキスト自体も表示上の正立方向へ向ける）。
  4. **`/UserUnit`**: 既定は `1.0`（1/72 inch）だが、大きな図面 PDF 等で `UserUnit > 1.0` の場合はスケーリング考慮が必要。
- **既存コンテンツストリームの保護**:
  - 既存のページ描画を壊さないよう、`page_overlays` と同様に **既存ストリームを改変せず前後に `q` / `Q` を挟んだ独立コンテンツストリームとして不可視テキストを追加**し、`/Resources` が共有・継承辞書の場合はページ専用に複製してリソース名衝突を防ぐ。
  - 既存ストリーム内に元々テキストがあるページへの重複 OCR（二重選択・二重コピー）を避けるため、UI/コア側で「既にテキストがあるページはスキップ / 警告」オプションを設ける。
- **縦書き不可視テキストの注意（UNVERIFIED）**:
  - `Identity-H` + `Tm` 90 度回転で 1 文字ずつ縦に並べる方式と、`Identity-V`（`WMode = 1`）＋縦書きメトリクス（`/DW2`, `/W2`）を使う方式がある。ビューアごとの検索・選択・コピー時の改行挿入挙動（特に PDFium / Apple Preview / Acrobat）は差が出やすいため、P08 で外部ビューア互換テスト（既存の X1/X2 方式: pdf.js・Poppler・MuPDF・qpdf）に組み込んで検証する。

---

## 7. PoC 計画（P08: 日本語 OCR 比較）

[POC_PLAN.md](../POC_PLAN.md) P08 の実施詳細案。作業ディレクトリは `lab/p08-ocr/`（本番コードに依存されない領域）とする。

### 7.1 評価用テスト画像（権利・ライセンスが明確なもののみ）
**利用者の実 PDF・著作権不明の画像・非商用限定データセット（例: 学術限定コーパス）は使用しない。**

1. **アプリ/スクリプト生成の合成画像（メイン・再現性重視）**:
   - リポジトリ同梱済みの Noto Sans JP（OFL-1.1）等を用い、決定論的スクリプトで以下の 6 カテゴリ（各 5〜10 ページ、200 DPI / 300 DPI、クリーン版＋軽度回転 2°・JPEG 劣化・コントラスト低下版）を生成し、完全な正解テキスト（Ground Truth）と対にする。
     - (A) 横書き・一般ビジネス文書（漢字・ひらがな・カタカナ・英数字・記号混在）
     - (B) 横書き・2 段組み＋表組み
     - (C) 縦書き・一般文章（句読点・長音「ー」・括弧・縦中横数字）
     - (D) 縦書き・ルビ（振り仮名）付き文章
     - (E) 縦書き・横書き混在（見出し横＋本文縦など）
     - (F) 小文字・低コントラスト（領収書・注釈相当の 7〜8 pt）
2. **ライセンス明確な公開データセット（実スキャン補完・CI 取得、リポジトリ非コミット）**:
   - **国立国会図書館 `ndl-lab/pdmocrdataset-part1` / `pdmocrdataset-part2`**（パブリック・ドメイン・マーク [PDM]。確認日: 2026-12-11、https://github.com/ndl-lab/pdmocrdataset-part1 、https://github.com/ndl-lab/pdmocrdataset-part2 ）。※利用時は対象ファイルの権利表記・注記を `lab/p08-ocr/` の取得スクリプトに明記し、近代印刷（横・縦・ルビ含む）の実スキャン耐性を補助評価する。

### 7.2 CER（Character Error Rate）の測り方
- **計算式**:
  $$\text{CER} = \frac{S + D + I}{N}$$
  （$S$: 置換文字数、$D$: 削除文字数、$I$: 挿入文字数、$N$: 正解テキストの文字数。Unicode スカラー値または書記素クラスタ単位の Levenshtein 距離で算出。）
- **前処理・正規化ルール（全候補で厳密に統一）**:
  - **Raw CER** と **Normalized CER** の 2 種類を併記する。
  - Normalized CER の正規化規則: Unicode NFKC 正規化（全角/半角英数・記号の揺れを吸収）、空白・改行の除去（レイアウト改行差の影響を分離）。
  - **読み順評価**: 段組み・縦書きは行単位の順序崩壊を検知するため、全文連結での CER に加え、行順序（ブロック順序）の一致率も記録する。
  - **ルビ評価**: (D) ルビ付きカテゴリでは「本文のみの正解」に対する CER（ルビ混入を挿入誤り $I$ として可視化）と「本文＋ルビ」での参照値を併記する。

### 7.3 測定項目と合格基準（案）
1. **精度**: カテゴリ (A)〜(F) および実スキャン抜粋での Normalized CER / Raw CER（中央値・p95）。
   - 目安: 横書き印刷 (A) で **CER ≤ 3%**、縦書き (C) の実用水準を把握し、縦書きを M5 初期範囲に含めるか段階導入とするかを決定。
2. **速度・メモリ**: 1 ページあたり推論時間（中央値・p95）、ピーク RSS 増分（低位 Android 3GB RAM 目標に対し安全マージン確保）。
   - ※デスクトップ/CI での Rust 測定は「代理」と明記し、モバイル実機（Firebase Test Lab / 実機チェックリスト）での実測値を最終判定に使う（[ADR-0007](../adr/0007-test-environment.md)）。
3. **サイズ**: リリース APK / AAB（ABI 別）および iOS IPA の実測サイズ増分。
4. **オフライン・通信監査**: 機内モードでの完走確認、および Android でプロキシ/ログ監視による外部通信（ML Kit テレメトリ等）の有無確認。
5. **検索可能 PDF 検証**: OCR 結果を `3 Tr` + `ToUnicode` で埋め込んだ PDF について、既存 X1/X2 と同じ外部ツール群（Poppler `pdftotext`、MuPDF、pdf.js、qpdf `--check`、および pdfrx/PDFium）でテキスト抽出・検索・回転/CropBox 座標一致を自動検査。

---

## 8. 確認した一次情報一覧（確認日: 2026-12-11）

| 分類 | 資料名 / リポジトリ | URL | 確認内容 |
|---|---|---|---|
| Apple Vision | `VNRecognizeTextRequest` | https://developer.apple.com/documentation/vision/vnrecognizetextrequest | リクエスト仕様、`.accurate`/`.fast`、`supportedRecognitionLanguages` |
| Apple Vision | `VNRecognizeTextRequestRevision3` | https://developer.apple.com/documentation/vision/vnrecognizetextrequestrevision3 | iOS 16.0+、日本語（`ja-JP`）対応 |
| Apple Vision | `VNRecognizedText.boundingBox(for:)` | https://developer.apple.com/documentation/vision/vnrecognizedtext/boundingbox(for:) | `.fast` は文字単位、`.accurate` は単語単位の精度仕様 |
| Apple Vision | `RecognizeTextRequest` | https://developer.apple.com/documentation/vision/recognizetextrequest | iOS 18 Swift API、縦書き専用フラグなし |
| Apple VisionKit | `ImageAnalyzer` | https://developer.apple.com/documentation/visionkit/imageanalyzer | Live Text 相当解析 API（座標制御は要実機検証） |
| Google ML Kit | Text Recognition v2 Android | https://developers.google.com/ml-kit/vision/text-recognition/v2/android | バンドル/非バンドル依存、サイズ目安（4 MB / 260 KB）、minSdk 23、`Symbol` 階層 |
| Google ML Kit | ML Kit Release Notes | https://developers.google.com/ml-kit/release-notes | `text-recognition-japanese` 16.0.1 / GMS 連携版の更新状況 |
| Google ML Kit | ML Kit Terms of Service | https://developers.google.com/ml-kit/terms | 端末内処理、メトリクス送信、開発者の告知・申告義務 |
| Google ML Kit | Android Data Disclosure | https://developers.google.com/ml-kit/android-data-disclosure | 収集データ項目（端末情報・アプリ情報・インストール識別子）、HTTPS 暗号化 |
| Tesseract | `tesseract-ocr/tesseract` | https://github.com/tesseract-ocr/tesseract | 本体 5.4/5.5 系、Apache-2.0 |
| Tesseract | `tesseract-ocr/tessdata_fast` / `_best` / `tessdata` | https://github.com/tesseract-ocr/tessdata_fast https://github.com/tesseract-ocr/tessdata_best https://github.com/tesseract-ocr/tessdata | `jpn` / `jpn_vert`（4.1.0）、サイズ目安、Apache-2.0 |
| Tesseract | `DanBloomberg/leptonica` | https://github.com/DanBloomberg/leptonica | BSD-2-Clause |
| PaddleOCR | `PaddlePaddle/PaddleOCR` | https://github.com/PaddlePaddle/PaddleOCR | v3.0〜3.3、PP-OCRv5 日本語対応、Apache-2.0 |
| PaddleOCR | 公式 PP-OCRv5 Hugging Face モデル | https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec | Apache-2.0、mobile モデルサイズ（4.7 MB / 16 MB） |
| PaddleOCR | `PaddlePaddle/Paddle2ONNX` | https://github.com/PaddlePaddle/Paddle2ONNX | 公式 ONNX 変換ツール、Apache-2.0 |
| PaddleOCR (3rd) | `marsena/paddleocr-onnx-models` / `monkt/paddleocr-onnx` | https://huggingface.co/marsena/paddleocr-onnx-models https://huggingface.co/monkt/paddleocr-onnx | Apache-2.0 表示（来歴担保のため自前変換推奨） |
| 推論ランタイム | `microsoft/onnxruntime` / Custom Build | https://github.com/microsoft/onnxruntime https://onnxruntime.ai/docs/build/custom.html | MIT、モバイルバイナリサイズと Minimal Build 手順 |
| 推論ランタイム | `robertknight/rten` | https://github.com/robertknight/rten | MIT OR Apache-2.0、純 Rust ONNX 推論 |
| ocrs | `robertknight/ocrs` / `ocrs-models` / `kent-tokyo/ocrs-cjk` | https://github.com/robertknight/ocrs https://github.com/robertknight/ocrs-models https://github.com/kent-tokyo/ocrs-cjk | 既定重みの CC-BY-SA-4.0（HierText 由来）、CJK 対応状況 |
| 公開データセット | `ndl-lab/pdmocrdataset-part1` / `part2` | https://github.com/ndl-lab/pdmocrdataset-part1 https://github.com/ndl-lab/pdmocrdataset-part2 | 日本語 OCR 評価データ（パブリック・ドメイン・マーク [PDM]） |
| PDF 仕様 | PDF Association Specification Index | https://pdfa.org/resource/pdf-specification-index/ | ISO 32000-1 / PDF 1.7（`3 Tr`、`ToUnicode`、`Identity-H/V`、`CropBox`/`Rotate`） |

---

## 9. PoC の実行方法と確認項目

1. GitHub Actions の **OCR PoC** を手動起動するか、作業を取り込んだ `poc/**` ブランチへの push で起動する。
2. `android-ocr (offline)` では新規 API 34 エミュレータの機内モードを有効にし、Wi-Fi とモバイルデータを無効にする。テスト前後に既定ネットワークがないことを確認する。`android-ocr (online)` では両方を有効にし、待機・認識テスト・テスト後の観測区間を記録する。
3. Android と iOS のテストは日本語横書き PNG 3 種を端末内で描画する。フォントファミリーの指定、ウェイト、サイズを変える。日本語グリフは OS のフォールバックに依存する。各画像について四隅・信頼度を検査し、Unicode スカラー単位の Raw CER と NFKC・空白除去 CER を出力する。暫定合格基準は各画像の正規化 CER 25% 以下。
4. `android-ocr-offline` と `android-ocr-online` の artifact から pcap、送信フレーム TSV、DNS クエリ名・TLS SNI・宛先 IP・送信バイトの集計を確認する。送信バイトは、観測したゲスト IP を送信元とするフレーム長の合計。OS や Google Play 開発者サービスの通信、制御パケット、再送を含み、プロセス別の帰属や TLS 内の内容は判別できない。観測窓外の遅延送信、暗号化 DNS や SNI の秘匿も考慮する。D-011 の採用判断では、Google の入力・出力の取り扱いの明記と照合し、必要に応じてテスト端末上の UID 別通信や長時間観測で絞り込む。
5. `android-ocr-size-and-manifest` のサマリー・artifact で、同一ソースの ARM 32-bit、ARM 64-bit、x86_64 リリース APK の容量差と、APK に格納されたマージ済みマニフェストの差を見る。マージログで `INTERNET` を含む権限、サービス、プロバイダ、DataTransport 等の追加元を確認する。ソース上の `INTERNET` 宣言は従来どおり debug・profile にある。release の最終状態は計測結果を参照する。
6. `ios-ocr` は iOS 16 以上のシミュレータで Vision の日本語 `ja-JP`・revision 3 を検証する。iOS 15 の端末またはランタイムがある場合は同じ統合テストを `--dart-define=OCR_POC=true --dart-define=OCR_EXPECT_UNAVAILABLE=true` で起動し、操作が非表示で理由が表示されることと、チャネルの `unavailable` を確認する。

Android の ML Kit は `PDFNOAPP_OCR_POC=1` のビルドでのみ組み込む。`com.google.mlkit:text-recognition-japanese:16.0.1`（バンドル版）を使用し、Google の公称目安は文字体系・ABI あたり約 4 MB 増。実測値は CI で確認する。iOS は OS 同梱の Vision を使用する。OCR の操作と理由表示は PoC 用の検証画面で扱う。四隅は画像左上原点のピクセル座標で、EXIF 回転補正前の画像を基準とする。書字方向は現段階では `unknown` を返す。縦書き・ルビ・段組み、実機の精度・速度・通信は後続評価とする。

ML Kit の SDK・モデルには [ML Kit 利用規約](https://developers.google.com/ml-kit/terms) と Google API 利用規約が適用される。製品採用時は配布条件と推移的依存の表示義務を確認し、サードパーティ一覧に SDK・モデルの規約を明示する。`tool/gen_third_party_licenses.py` の対象は Rust、PDFium と既存フォントで、Gradle の依存関係は収集対象外。PoC では生成一覧を変更しない。Google は入力と認識結果を端末内で処理し、サーバーに送信しないと説明している。一方で、利用状況・性能指標などは送信されるため、採用時にプライバシーポリシーと Google Play データ セーフティに反映する。[バンドル版の仕様](https://developers.google.com/ml-kit/vision/text-recognition/v2/android)、[Android データ開示](https://developers.google.com/ml-kit/android-data-disclosure)。
