# P08 追補調査: OCR モデルの「初回利用時ダウンロード」方式の比較

- 作成日: 2026-12-11
- 対象マイルストーン: M5（検索可能 PDF 化・日本語 OCR）
- 前提ドキュメント:
  - [DECISIONS.md](../DECISIONS.md)（D-004 原則オフライン、D-005/ADR-0008 Apache-2.0、D-011 オーナー OCR 方針）
  - [p08-ocr.md](p08-ocr.md)（バンドル前提を含む OCR 5 候補の初期比較）
  - [LICENSE_POLICY.md](../LICENSE_POLICY.md)

> **記述ルール**: 公式ドキュメント（`developers.google.com`、`developer.apple.com`、GitHub 公式ドキュメントおよび各 OSS のリポジトリ・LICENSE ファイル）を Web 上で確認し、出典 URL と確認日（`2026-12-11`）を明記した。一次情報・実機・ビルドで確認できていない事項は **未確認** と明記し、推測で断定しない。

---

## 1. 背景と追加要件（2026-12-11）

### 1.1 オーナーの追加指示（2026-12-11）
D-011（端末内完結・Android は ML Kit 第一候補・iOS 15 維持しつつ日本語 OCR のみ iOS 16+ 検討・縦書きは段階対応・容量増最小限）に加え、以下の要件が追加された。

1. **初回利用時ダウンロード優先**: OCR モデルはアプリ本体に常時同梱するのではなく、初回利用時にダウンロードする方式を優先する。
2. **取得後のオフライン完結**: 一度ダウンロードした後はオフライン環境で動作すること。
3. **未取得時の分かりやすい案内**: モデル未取得状態（特にオフライン時や非対応端末）でユーザーが迷わない案内を行うこと。
4. **ネットワーク検証の厳格化**: 通信量の比較だけで「外部送信なし」と断定せず、公式仕様・SDK のマニフェスト・依存関係・ログ・送信先ホスト・発火タイミングを総合確認すること。
5. **追加費用ゼロ**: 有料ホスティング・有料 CDN・有料 API は使用しない。

### 1.2 前回 PoC（バンドル版 ML Kit 日本語 16.0.1）の実測値（比較基準）
前回実施したバンドル版 `com.google.mlkit:text-recognition-japanese:16.0.1` の PoC で、以下の事実が実測された。

- **APK サイズ増分**: `+10.0 MB`（`armeabi-v7a`） / `+14.3 MB`（`arm64-v8a`） / `+14.8 MB`（`x86_64`）
  - ※公式ドキュメント記載の目安「約 4 MB / ABI」より実測は大幅に大きかった。
- **マニフェストへの自動追加**: `INTERNET`、`ACCESS_NETWORK_STATE`、`datatransport`（CCT: `TransportBackendDiscovery` 等）、`MlKitInitProvider` がマージされた。
- **実行時通信**: OCR 実行後に `firebaselogging.googleapis.com` へ約 1〜2 KB の TLS 送信が発生（ML Kit 未導入の baseline ビルドでは発生しない）。

この結果を踏まえ、本稿では「初回利用時ダウンロード（オンデマンド配信）」を軸に候補 A / B / C を比較する。

---

## 2. 候補別の詳細調査

### 2.1 候補 A: Android — Google ML Kit Text Recognition v2 非バンドル版

#### (1) 正確なアーティファクト名・最新バージョン
- **日本語用アーティファクト**: `com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2`
  - 2026-10-26 リリース（Play services 上で動作する Text Recognition v2 SDK 群の内部再ビルド。API 破壊的変更なし。併せてラテン文字用 `play-services-mlkit-text-recognition:19.0.2`、中国語・デーヴァナーガリー・韓国語の各 `16.0.2` も同時更新）。
- **出典（確認日: 2026-12-11）**:
  - Text Recognition v2 Android ガイド: https://developers.google.com/ml-kit/vision/text-recognition/v2/android
  - ML Kit Release Notes: https://developers.google.com/ml-kit/release-notes

#### (2) 初回利用時ダウンロードの仕組みと `DEPENDENCIES` メタデータの有無による違い
非バンドル版ではモデルおよび推論実装を Google Play 開発者サービス（GMS）が動的に配信する。取得タイミングは `AndroidManifest.xml` のメタデータ有無と `ModuleInstallClient` の利用で制御できる。

| 設定パターン | 挙動（公式仕様） | オーナー方針（初回利用時 DL）との適合 |
|---|---|---|
| `<meta-data android:name="com.google.mlkit.vision.DEPENDENCIES" android:value="ocr_japanese" />` を**記載する** | Google Play ストアからアプリをインストールした直後に、GMS がバックグラウンドで自動ダウンロードを試行する（複数指定は `ocr,ocr_japanese` のようにカンマ区切り）。 | △（OCR を使わないユーザーにもインストール直後に通信・ストレージ消費が発生する） |
| 上記 `<meta-data>` を**記載しない**＋`ModuleInstallClient` を明示利用 | インストール時にはダウンロードしない。ユーザーが OCR 機能を初回利用する際に、アプリから可用性確認・明示ダウンロード・進捗表示を行える（明示呼び出しをしない場合は最初の推論実行時に自動ダウンロードが始まる）。 | **◎（方針に合致）** |

- **`ModuleInstallClient` / `OptionalModuleApi` の公式 API（確認日: 2026-12-11）**:
  - `TextRecognizer` は `OptionalModuleApi` を実装しており、`ModuleInstall.getClient(context)` に渡して以下を制御できる。
  - **可用性確認**: `moduleInstallClient.areModulesAvailable(optionalModuleApi)` → `response.areModulesAvailable()` でモデル導入済みかを事前判定可能。
  - **即時ダウンロード要求＋進捗監視**: `ModuleInstallRequest.newBuilder().addApi(optionalModuleApi).setListener(installStatusListener).build()` を `installModules(request)` へ渡す。`InstallStatusListener.onInstallStatusUpdate(update)` 内の `update.getProgressInfo()` から `getBytesDownloaded()` / `getTotalBytesToDownload()` を取得でき、`STATE_DOWNLOADING` / `STATE_INSTALLED` / `STATE_FAILED` 等の状態遷移に応じて UI を更新できる（終了状態到達時に `unregisterListener` 必須）。
  - **遅延ダウンロード**: `deferredInstall(optionalModuleApi)` でバックグラウンド条件適合時の取得を依頼することも可能（ただし初回利用時の即時実行には `installModules` が適切）。
- **出典（確認日: 2026-12-11）**:
  - Ensure API availability with ModuleInstallClient: https://developers.google.com/android/guides/module-install-apis
  - Text Recognition v2 Android ガイド: https://developers.google.com/ml-kit/vision/text-recognition/v2/android

#### (3) ダウンロード後のオフライン動作
- 公式仕様上、モデルのダウンロード・インストール完了後は端末内の GMS 管理領域に保持され、**オフラインでオンデバイス推論が実行可能**。
- **未確認事項**: 端末のストレージ逼迫時や長期間未使用時に GMS 側がキャッシュ・オプションモジュールを自動削除する条件の有無、およびオフライン状態で GMS 更新が入った際の挙動は公式ドキュメントに詳細がなく **未確認**（実機検証が必要）。

#### (4) APK 増分と初回ダウンロードサイズ
- **APK 増分（公式目安）**: 約 **260 KB** / スクリプト・アーキテクチャ（バンドル版の公式目安 約 4 MB に対し大幅削減）。
  - ※ただし前回のバンドル版実測が公式目安（約 4 MB）の 2.5〜3.7 倍（+10.0〜14.8 MB）であったため、非バンドル版の実際の APK/AAB 増分（推移的依存・ネイティブコード有無含む）は **未確認（PoC 要実測）**。
- **初回ダウンロードされるモデルサイズ**: 公式ドキュメント上に日本語モデルの正確なダウンロード容量の明記は見当たらないため **未確認（PoC 要実測）**。バンドル版実測との差分から数 MB〜十数 MB 規模と推測されるが実測で確定する。

#### (5) Google Play 開発者サービス（GMS）が無い端末での挙動
- 非バンドル版は **Google Play 開発者サービス（最新かつ有効状態）が必須**。
- 中国向け Android 端末、一部 Huawei 端末、Amazon Fire タブレット、de-Googled Android（LineageOS without GApps 等）では動作しない。
- 未導入・無効・古い GMS の端末では、`GoogleApiAvailability.isGooglePlayServicesAvailable(context)` が `ConnectionResult.SUCCESS` 以外を返し、`ModuleInstallClient` や `TextRecognizer` の呼び出しは例外（`ApiException` / `MlKitException` 等）で失敗する。
  - ※具体的な例外コード・エラーメッセージおよび端末ごとの挙動差は **未確認（PoC 要実測）**。
- したがって、OCR 画面起動前に GMS 利用可否を確認し、非対応端末ではクラッシュさせず「この端末では Google Play 開発者サービスが利用できないため OCR 機能を使用できません」等の分かりやすい案内を表示する設計が必須。

#### (6) 送信される利用統計・SDK マニフェストの挙動・無効化手段の有無
- **公式記載（確認日: 2026-12-11）**:
  - 入力画像・動画フレーム・認識テキスト本体は**完全に端末内処理**であり、Google サーバーへ送信されない（ML Kit Terms of Service）。
  - 一方、Android Data Disclosure（薄型 / 非バンドル機能を含む）および ML Kit Terms of Service により、SDK は以下を **HTTPS 暗号化通信で Google サーバーへ自動送信**する（第三者提供は行わないとされる）。
    1. **デバイス情報**: メーカー、機種、OS バージョン・ビルド、利用可能な ML ハードウェアアクセラレータ（診断・利用状況アナリティクス用）
    2. **アプリ情報**: パッケージ名、アプリバージョン（診断・利用状況アナリティクス用）
    3. **デバイスまたはその他の識別子**: ユーザー個人を一意に特定する目的ではない**インストールごとの識別子**（診断・利用状況アナリティクス用。非バンドル／薄型機能での収集対象として明記）
    4. **パフォーマンス・利用メトリクス**: レイテンシ、エラーコード、初期化・モデルダウンロード等のイベント種別、API 設定情報
  - さらに Terms of Service 上、API はバグ修正・モデル更新・アクセラレータ互換性情報取得のため**定期的に Google サーバーへ接続し得る**と明記されている。
- **推移的依存・マニフェストへの影響**:
  - `play-services-mlkit-text-recognition-japanese` は `play-services-mlkit-text-recognition-common`、`com.google.mlkit:common`、`play-services-base` / `basement` およびデータ転送・ロギング基盤（`datatransport` 等）に推移的に依存する。
  - **未確認事項**: 非バンドル版を導入した際に `merged AndroidManifest.xml` へ `datatransport(CCT)` や `MlKitInitProvider` がバンドル版と同様にマージされるか、また OCR 実行後に `firebaselogging.googleapis.com` への送信が「アプリプロセスから」「GMS プロセスから」あるいは双方から発生するのかは **未確認（PoC で実測必須）**。
- **無効化手段の有無**:
  - ML Kit 公式ドキュメントおよび利用規約を調査した結果、**利用統計・診断メトリクス送信の公式な無効化手段（オプトアウト API・設定フラグ等）は確認できない**。
- **出典（確認日: 2026-12-11）**:
  - ML Kit Android Data Disclosure: https://developers.google.com/ml-kit/android-data-disclosure
  - ML Kit Terms of Service: https://developers.google.com/ml-kit/terms

#### (7) 利用規約上の制約
- **プロプライエタリライセンス**: Google ML Kit Terms of Service 下の閉鎖バイナリであり、リバースエンジニアリング禁止条項がある。
- **開発者の告知・申告義務**: 利用者に対して Google による ML Kit メトリクス処理の告知（プライバシーポリシーへの明記）を行い、Google Play の「データ セーフティ」セクションへ適切に申告する責任はアプリ開発者にある。
- **配布チャネル制約**: Google Play ストア配布には適合するが、**F-Droid 公式リポジトリ等の純 FOSS 配布ではプロプライエタリ依存（Google Maven バイナリ）が審査不可**となる。

---

### 2.2 候補 B: Android / iOS 共通の自前配布モデル（OSS）

推論エンジン本体（ネイティブライブラリ）をアプリに同梱し、OCR モデル重み（純粋なデータファイル）だけを初回利用時に無料ホスティング（GitHub Releases 等）からダウンロードする方式。外部への利用統計送信は設計上完全にゼロにできる。

#### (1) Tesseract（`jpn` / `jpn_vert`）
- **ライセンス（確認日: 2026-12-11）**:
  - 本体（`tesseract-ocr/tesseract` 5.x）: **Apache-2.0**（https://github.com/tesseract-ocr/tesseract）
  - `tessdata_fast` / `tessdata_best`（4.1.0 系）: いずれも **Apache-2.0**（https://github.com/tesseract-ocr/tessdata_fast 、https://github.com/tesseract-ocr/tessdata_best ）
  - 依存画像処理ライブラリ Leptonica: **BSD-2-Clause**（https://github.com/DanBloomberg/leptonica）
  - 本アプリ（Apache-2.0）との親和性は極めて高く、NOTICE・著作権表示の同梱で利用可能。
- **traineddata モデルサイズ（目安）**:
  - **`tessdata_fast`**（8-bit 整数量子化・高速）: `jpn.traineddata` 約 **2.3〜2.5 MB**、`jpn_vert.traineddata` 約 **2.5〜3.0 MB**（計 約 **5.0〜5.5 MB**）。
  - **`tessdata_best`**（浮動小数点・高精度・低速）: `jpn.traineddata` 約 **13.7〜15 MB**、`jpn_vert.traineddata` 約 **14.0〜14.3 MB**（計 約 **28 MB**）。
  - ※正確なバイト数はリリース版・タグで微小変動するため、採用時は対象コミットの実ファイルサイズを確定する。
- **縦書き対応**:
  - `jpn_vert.traineddata` とページ分割モード `--psm 5`（縦書き単一ブロック等）で縦書き認識が可能。ただしレイアウト解析が古典的であり、段組み・ルビ・斜めスキャン・背景ノイズに弱く、現代 DNN 系より精度（CER）が大きく劣りやすいとされる（同一日本語コーパスでの実測比較は **未確認**）。
- **エンジン（ネイティブライブラリ）サイズ増分見積もり**:
  - `libtesseract` + `libleptonica` + 画像コーデック（libpng/libjpeg 等）の C++ クロスビルドで **約 10〜25 MB**（対象 ABI 数・最適化オプション依存。実測 **未確認**）。モデルを分離してもエンジン本体が重くなりやすい点がネック。

#### (2) PaddleOCR（PP-OCR 系）
- **ライセンス（確認日: 2026-12-11）**:
  - PaddleOCR 本体（`PaddlePaddle/PaddleOCR`）: **Apache-2.0**（https://github.com/PaddlePaddle/PaddleOCR）
  - 公式モデル重み（Hugging Face `PaddlePaddle/PP-OCRv5_mobile_det`, `PP-OCRv5_mobile_rec` 等）: **Apache-2.0**
    - https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det
    - https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec
  - 公式変換ツール `Paddle2ONNX`: **Apache-2.0**（https://github.com/PaddlePaddle/Paddle2ONNX）
  - 参考ラッパー `RapidOCR`: コードは **Apache-2.0**（https://github.com/RapidAI/RapidOCR）
  - ※来歴担保のため、第三者変換済み ONNX をそのまま流用せず、PaddlePaddle 公式重みから CI 上で再現可能に自前変換する運用が望ましい（[p08-ocr.md](p08-ocr.md) §3.4）。
- **モデル構成とサイズ**:
  - **PP-OCRv5 mobile（現行有力）**:
    - 検出 `PP-OCRv5_mobile_det`: 約 **4.7 MB**
    - 認識 `PP-OCRv5_mobile_rec`: 約 **16 MB**（単一モデルで日本語・英語・簡体字・繁体字・ピンインの 5 系統に対応）
    - 合計: 約 **21 MB**（テキスト行方向分類モデル等を追加する場合は数 MB 増。ONNX/ncnn 変換・量子化後の実サイズは **未確認**）。
  - **参考（旧世代・日本語専用）**: `japan_PP-OCRv3_mobile_rec` は約 **9.8 MB**（+ 検出モデル約 4〜5 MB）だが縦書き非対応で世代も古い。
- **縦書き対応の状況**:
  - PP-OCRv4 以前の日本語モデル（`lang="japan"`）は横書き学習データ中心であり、縦書きをそのまま渡すと誤読・横読み崩壊が起きやすい。
  - **PP-OCRv5** はマルチシナリオ対応として縦書き（vertical text）強化を謳っているが、公式ディスカッション等では「現状の縦書き対応は古文書等の特定シナリオが中心で、一般的な多言語（日本語等）の縦書きでは追加調整が必要になり得る」との言及もある。現代日本語 PDF の縦書き・ルビでの実用 CER は **未確認（PoC 要実測）**。
- **端末推論ランタイムの比較とアプリ本体エンジンサイズ増分見積もり**:

| 推論ランタイム | ライセンス | エンジン本体サイズ増分（目安） | メリット・課題（2026-12-11 時点） |
|---|---|---|---|
| **ONNX Runtime**（フル） | MIT（https://github.com/microsoft/onnxruntime） | Android 約 15〜20 MB/ABI、iOS 約 30〜35 MB（※**未確認**） | 演算子互換が最も高く `Paddle2ONNX` 直結だが、フルビルドはアプリ容量増が大きすぎる。 |
| **ONNX Runtime Minimal Build** | MIT（https://onnxruntime.ai/docs/build/custom.html） | 使用演算子限定で大幅削減可（実測 **未確認**） | モデル更新のたびに Android/iOS 双方でカスタムビルドを再生成する保守負荷が高い。 |
| **RTen**（純 Rust） | MIT OR Apache-2.0（https://github.com/robertknight/rten） | 数 MB 規模の見込み（モバイル実測 **未確認**） | 既存の Rust コア（FRB）へ統合しやすい。PP-OCRv5 の全演算子互換・NEON 速度・RAM は **未確認**。 |
| **ncnn**（Tencent） | BSD-3-Clause（https://github.com/Tencent/ncnn） | 標準 0.5〜数 MB/ABI、最適化で **300 KB 未満** も可（前後処理除く、実測 **未確認**） | モバイル特化で極めて軽量・高速、RapidOCR の Android 実績あり。ただし PP-OCRv5 の変換（PNNX 等）と Android/iOS C++ バインディング保守が必要。 |
| **Paddle-Lite** | Apache-2.0（https://github.com/PaddlePaddle/Paddle-Lite） | 数 MB 規模（実測 **未確認**） | Baidu 公式モバイル推論器だが近年は更新サイクルが鈍化しており、PP-OCRv5 の最新演算子互換性に懸念あり（**未確認**）。 |

#### (3) その他の有力な OSS の評価

| OSS | ライセンス（確認日: 2026-12-11） | モデルサイズ | 端末実行可能性と評価 |
|---|---|---|---|
| **`manga-ocr`**（https://github.com/kha-white/manga-ocr ） | コード・重み（`kha-white/manga-ocr-base`）とも **Apache-2.0** | 約 **444 MB**（ONNX 未量子化でも約 441〜444 MB） | 縦書き・ルビ付き日本語の認識性能は高いが、**認識器専用で文字検出器を別途要する**うえ、444 MB はオンデマンド配信でもモバイル端末の通信・ストレージ・RAM 負荷が過大。INT8 量子化でも 100 MB 超＋推論遅延の懸念があり（モバイル実測 **未確認**）、汎用 PDF アプリの標準 OCR 候補としては不向き。 |
| **`ndlocr-lite`**（https://github.com/ndl-lab/ndlocr-lite ） | **CC BY 4.0**（コード・モデル共通） | v2 ONNX 群合計 約 **157 MB**（DEIMv2 約 40 MB + PARSeq-30/50/100 計約 118 MB。表認識追加で +28 MB） | 国立国会図書館製で日本語の縦書き・横書き・ルビに強みがあり ONNX 提供済み。商用利用もクレジット表示で可能だが、157 MB はモバイルの初回ダウンロードおよび 3 GB RAM 端末での同時ロード負荷が大きく、モバイル実測も **未確認**。軽量版が出ない限り第一候補外。 |
| **`YomiToku`**（https://github.com/kotaro-kinoshita/yomitoku ） | **CC BY-NC-SA 4.0（非商用限定）** | — | 広告・課金ありの商用アプリでは利用不可（[LICENSE_POLICY.md](../LICENSE_POLICY.md) 違反）。**不採用**。 |
| **`ocrs` / `ocrs-cjk`**（https://github.com/robertknight/ocrs 、https://github.com/kent-tokyo/ocrs-cjk ） | `ocrs` コード: MIT/Apache-2.0、既定重み: **CC-BY-SA-4.0** | `ocrs-cjk` は PP-OCRv5 重み依存（約 21 MB〜） | `ocrs` 既定重みは CC-BY-SA-4.0 かつ CJK 非対応のため不採用。`ocrs-cjk` は RTen で PP-OCRv5 を動かす参照実装として位置づけ（0.1.0 段階、実測 **未確認**）。 |

#### (4) 無料配布元として GitHub Releases を使う場合の規約・技術面の検討
本アプリのリポジトリ `https://github.com/yukinuma-cpu/pdf-no-app` は Public（Apache-2.0）であるため、モデルの配布元候補として **GitHub Releases**（無料）を検討する。

- **公式の容量・帯域規定（確認日: 2026-12-11）**:
  - 出典: GitHub Docs — About releases: https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases
  - 1 ファイルあたり **2 GiB 未満**、1 リリースあたり最大 1,000 アセット。
  - 公式ドキュメント上、**リリースの合計サイズおよび帯域使用量に明示的な上限設定はない**。
- **規約上のリスク（GitHub Terms of Service / Acceptable Use Policies）**:
  - 出典: https://docs.github.com/en/site-policy/github-terms/github-terms-of-service 、https://docs.github.com/en/site-policy/acceptable-use-policies/github-acceptable-use-policies
  - GitHub Releases はソフトウェアやビルド成果物の配布を目的としており、ソフトウェア配布と無関係な汎用 CDN／ストレージ用途や、サービス基盤に過度な負荷をかける利用は Acceptable Use Policies（Services Usage Limits 等）に抵触し、帯域制限・アクセス制限の対象となり得る。
  - 本アプリの公式リポジトリからアプリ本体に紐づくモデル資産を配布する形であれば目的との整合性は比較的高いが、**ユーザー数が大規模化した場合のスロットリングや一時ブロックの明確な閾値は非公開（未確認）** であり、商用アプリ成長時の単一障害点になり得る点には留意が必要（将来的にミラー URL へ切り替えられる設定構造にしておくのが安全）。
- **アプリストア規約上の注意（確認日: 2026-12-11）**:
  - **Apple App Store Review Guidelines 2.5.2**（https://developer.apple.com/app-store/review/guidelines/ ）および **Google Play「Device and Network Abuse」ポリシー**（https://support.google.com/googleplay/android-developer/answer/9888379 ）はいずれも、アプリ外から**実行可能コード（`.dex`, `.jar`, `.so`, スクリプト等）** をダウンロード・動的ロードすることを禁止している。
  - 推論エンジン本体（ネイティブライブラリ）をアプリバイナリへ静的/ビルド時同梱し、GitHub Releases から取得する対象を**純粋な重みデータ（`.onnx` / `.traineddata` / `.param`+`.bin` 等）のみ**に厳密に限定し、アプリ専用領域へ保存してデータとして読み込む設計であれば原則規約適合と解釈される。ただし Google Play の自動スキャナ誤検知や App Review での確認を避けるため、App Review Notes にモデルデータ取得の旨を明記し、モデル未取得でもアプリ基本機能が問題なく動作する状態にしておく必要がある。
- **SHA-256 固定による改ざん検知**:
  - アプリ内（ビルド時埋め込みの定数マニフェスト）に、モデル ID・バージョン・取得 URL・正確なバイトサイズ・**SHA-256 ハッシュ**を固定する。
  - ダウンロードは一時ファイル（例: `model.onnx.part`）へ書き込み、完了後にストリーミングで全バイトの SHA-256 を計算。期待値と 1 バイトでも異なれば即座に削除してエラー表示し、**検証未通過のモデルを推論エンジンへ絶対に渡さない**。
- **ダウンロード再開（レジューム）の注意点**:
  - GitHub Releases のダウンロード URL（`https://github.com/<owner>/<repo>/releases/download/<tag>/<asset>`）へアクセスすると、`objects.githubusercontent.com` や `release-assets.githubusercontent.com` 等の**短命な署名付き URL（JWT トークン付き、数分で失効）** へ HTTP 302 リダイレクトされる。
  - CDN 側は HTTP `Range: bytes=<offset>-`（`206 Partial Content`）に対応するが、中断後に古いリダイレクト先 URL へ再接続すると署名期限切れ（`jwt:expired` 等）で失敗する。
  - したがって再開時は**必ず元の `github.com/.../releases/download/...` へリクエストして新しい署名付きリダイレクト先を取得しつつ `Range` ヘッダを適用する**（または PP-OCRv5 mobile 約 21 MB 程度であれば 5〜10 MB 単位の分割ファイル / 単一ファイル単位のチェックサム付き再試行で実装を簡素化する）設計が必要。なお HTTP クライアントごとのリダイレクト時 `Range` ヘッダ引き継ぎ挙動は **PoC 要実測（未確認）**。
- **容量不足・中断・削除時の扱い**:
  - ダウンロード開始前に OS の空き容量 API で **モデル展開後サイズ × 2〜2.5 倍の空き容量**（一時ファイル＋展開＋原子的置換マージン）を確認し、不足時は「残り空き容量が不足しています（必要: 約 XX MB）」と明示案内して通信を開始しない。
  - 失敗・キャンセル時は途中ファイルを安全に破棄または再開候補として管理し、原子的リネーム（`rename`）で確定済みディレクトリへ昇格させる。
  - 設定画面に「OCR モデルのダウンロード状態表示・削除（容量解放）」を用意し、不要時にユーザーが削除できるようにする。

---

### 2.3 候補 C: iOS — Apple Vision と iOS 15 維持方針の検討

#### (1) Apple Vision の公式仕様（確認日: 2026-12-11）
- **出典**:
  - `VNRecognizeTextRequest`: https://developer.apple.com/documentation/vision/vnrecognizetextrequest
  - `VNRecognizeTextRequestRevision3`: https://developer.apple.com/documentation/vision/vnrecognizetextrequestrevision3
  - `VNRecognizedText.boundingBox(for:)`: https://developer.apple.com/documentation/vision/vnrecognizedtext/boundingbox(for:)
  - `RecognizeTextRequest`（iOS 18+ Swift API）: https://developer.apple.com/documentation/vision/recognizetextrequest
  - VisionKit `ImageAnalyzer`: https://developer.apple.com/documentation/visionkit/imageanalyzer
- **特徴**:
  - **OS 内蔵・追加ダウンロード不要**: アプリ容量増分 **0 MB**、初回から完全オフライン、外部送信ゼロ、追加ライセンス・NOTICE 不要。
  - **日本語対応 OS**: 日本語（`ja-JP`）は **iOS 16.0 以上**（`VNRecognizeTextRequestRevision3` + `.accurate`、および iOS 18+ の `RecognizeTextRequest`）で正式対応。
  - **縦書き対応の公式状況**: `VNRecognizeTextRequest` および `RecognizeTextRequest` の公式ドキュメント上に**縦書き方向を指定する専用プロパティ・モードの記載は確認できない（直接非対応）**。縦書き画像を 90 度回転して入力するワークアラウンドや、VisionKit `ImageAnalyzer` から検索可能 PDF に必要な行/文字矩形を安定取得できるかは **未確認（実機検証が必要）**。

#### (2) iOS 15 を維持しつつ候補 B を iOS 15 用に使う案の是非
本アプリの現在の iOS デプロイターゲットは `IPHONEOS_DEPLOYMENT_TARGET = 15.0`（[p08-ocr.md](p08-ocr.md) §3.1 参照）。ここで「iOS 15 端末でも OCR を使えるようにするため、iOS 15 だけ候補 B（自前配布モデル）を動かす案」の是非を評価する。

- **結論（暫定評価）: iOS 15 専用のために候補 B を導入する案は費用対効果が低く、現時点では非推奨**。
- **理由**:
  1. **全 iOS ユーザーのアプリ容量が増える**: モデル重み自体はオンデマンド配信できても、候補 B の推論エンジン（ネイティブライブラリ: RTen / ncnn / ONNX Runtime / Tesseract）は App Store 規約（2.5.2）上アプリバイナリへ常時同梱する必要がある。Apple Vision により容量増 0 MB で済む大半の iOS 16+ ユーザーにも数 MB〜数十 MB のバイナリ増を負わせることになる。
  2. **実装・テスト・審査保守の二重化**: iOS 内で「iOS 16+ は Vision」「iOS 15 は候補 B（ダウンロード管理・SHA-256 検証・推論・座標変換）」と 2 系統の OCR 実装を維持する必要があり、CI（iOS 15 シミュレータ確保）やバグ調査コストが跳ね上がる。
  3. **iOS 15 の対象ユーザー比率**: 2026-12 時点では iOS 16/17/18 以降が大多数とみられる（正確な最新 OS シェアは未確認）。
- **例外的に合理的になるケース**:
  - 将来「iOS 16+ を含めた**全 iOS・Android 共通**で縦書き対応や統一品質のために候補 B（例: PP-OCRv5 + RTen/ncnn）を採用する」と決定した場合には、その副産物として iOS 15 も同じ実装でカバーできるため合理的になる。
- **当面の現実的方針（D-011 と整合）**:
  - アプリ全体の最小 OS は **iOS 15.0 のまま維持**し、日本語 OCR 機能のみ実行時 `#available(iOS 16.0, *)` で有効化。iOS 15 端末では「日本語 OCR は iOS 16 以上で利用できます」と分かりやすく案内する。

---

## 3. 候補の横断比較表

| 比較項目 | 候補 A: Android ML Kit 非バンドル版（`play-services-mlkit-text-recognition-japanese:16.0.2`） | 候補 B-1: Tesseract + `tessdata_fast` / `_best`（自前配布） | 候補 B-2: PaddleOCR PP-OCRv5 mobile + RTen / ncnn / ORT（自前配布） | 候補 B-3: その他 OSS（`manga-ocr` / `ndlocr-lite`） | 候補 C: iOS Apple Vision（`VNRecognizeTextRequest` Rev.3+） |
|---|---|---|---|---|---|
| **ライセンス** | **プロプライエタリ**（Google ML Kit Terms of Service）。F-Droid 公式不可 | 本体・`tessdata*`: **Apache-2.0** / Leptonica: **BSD-2-Clause**（NOTICE 同梱要） | 本体・公式重み・`Paddle2ONNX`: **Apache-2.0** / ランタイム: **MIT / Apache-2.0 / BSD-3-Clause**（NOTICE 同梱要） | `manga-ocr`: **Apache-2.0** / `ndlocr-lite`: **CC BY 4.0**（※`YomiToku` は CC BY-NC-SA 4.0 で採用不可） | Apple OS フレームワーク（Apple SDK 規約。追加同梱・NOTICE 不要） |
| **通信内容（公式記載と検証すべき項目）** | **公式記載**: 画像・認識テキストは端末内完結で非送信。ただし端末情報・アプリ情報・インストール識別子・性能/利用メトリクスを HTTPS で Google へ自動送信（**公式の無効化手段は確認できない**）。モデル更新等で定期接続あり。<br>**要検証**: 非バンドル版のマニフェスト追加物、アプリ側 vs GMS 側の送信先（`firebaselogging.googleapis.com` 等）・タイミング、入力サイズと送信量の無相関。 | **公式記載**: 推論エンジン自体は通信機能なし。通信は初回モデル DL（GitHub Releases 等）のみ。<br>**要検証**: DL 完了後オフライン完走、HTTP クライアントの余計な接続・リダイレクト先・エラー時の再送挙動。 | **公式記載**: 推論ランタイム・モデルとも通信機能なし。通信は初回モデル DL（GitHub Releases 等）のみ。<br>**要検証**: 推論ランタイム依存に外部通信・テレメトリが無いこと、DL 完了後オフライン完走、リダイレクト先。 | **公式記載**: 推論自体は端末内完結。通信は初回モデル DL のみ。<br>**要検証**: 同左（ただしサイズ大のためモバイル実運用は非現実的）。 | **公式記載**: OS 内蔵で完全端末内処理、外部送信なし。<br>**要検証**: 機内モード完走、実行時の不審なネットワーク通信が無いこと。 |
| **オフライン動作（取得後）** | **可能**（GMS 取得完了後）。※ストレージ逼迫時の GMS 側キャッシュ自動削除挙動は **未確認** | **完全オフライン**（アプリ専用領域に永続保存） | **完全オフライン**（アプリ専用領域に永続保存） | **完全オフライン**（アプリ専用領域に永続保存） | **初回から完全オフライン**（ダウンロード自体不要） |
| **対応 OS・端末の制約** | Android API 23+ かつ **Google Play 開発者サービス（GMS）必須**。中国向け・一部 Huawei・Fire・de-Googled 端末では利用不可 | Android / iOS / 将来 Desktop 共通。GMS 非依存 | Android / iOS / 将来 Desktop 共通。GMS 非依存。ただし低 RAM（3 GB）端末での推論メモリ上限は **未確認** | 理論上クロスプラットフォームだが、モデル容量・RAM 要件がモバイル低〜中位端末に厳しく実運用性は **未確認**（低） | **iOS 16.0+ のみ**（`ja-JP`）。iOS 15 では利用不可（アプリ全体は iOS 15 維持し機能限定で対応可） |
| **アプリ容量増分 / 初回 DL サイズ** | **アプリ増分**: 公式目安 約 260 KB/ABI（実測 **未確認**。バンドル版実測 +10.0〜14.8 MB から大幅減の見込み）<br>**初回 DL**: **未確認**（数〜十数 MB 推定） | **アプリ増分**: C++ エンジン約 10〜25 MB（実測 **未確認**）<br>**初回 DL**: `fast` 縦横 計約 5〜5.5 MB / `best` 縦横 計約 28 MB | **アプリ増分**: ランタイム次第（ncnn 0.3〜数 MB / RTen 数 MB / ORT フル 15〜35 MB、実測 **未確認**）<br>**初回 DL**: mobile 合計 約 **21 MB**（変換後実測 **未確認**） | **アプリ増分**: ランタイム分（数〜35 MB）<br>**初回 DL**: `manga-ocr` 約 **444 MB**（検出器別）/ `ndlocr-lite` 約 **157 MB** | **アプリ増分**: **0 MB**<br>**初回 DL**: **0 MB**（OS 内蔵） |
| **日本語精度（横書き / 縦書き）** | 横書き・縦書きとも v2 日本語モデルで対応（`Symbol` 1 文字単位座標あり）。**公開ベンチマークなし（CER 未確認）** | 横書き・縦書き（`jpn_vert`）とも対応だが、古典的レイアウト解析でルビ・段組みに弱く現代 DNN より劣る傾向（**同一条件ベンチマーク未確認**） | 公式多言語平均精度: PP-OCRv5 mobile 81.29%（出典: PaddleOCR 公式）。縦書き強化を謳うが古文書中心との言及もあり、**日本語単独の横・縦・ルビ CER は未確認** | `manga-ocr` は縦書き・ルビに強いが吹き出し単位前提。`ndlocr-lite` は日本語書籍の縦書き・ルビ特化。**本アプリ条件での比較ベンチマークは未確認** | 横書きは高精度との報告多い（公式 CER なし・**未確認**）。**縦書きは公式 API に専用機能なし（直接非対応）**。90°回転や `ImageAnalyzer` は **未確認** |
| **初回 DL の UX（進捗・失敗・未取得案内）** | `ModuleInstallClient` で可用性確認・即時 DL・バイト進捗取得可。オフライン/GMS なし時は事前判定し案内表示。DL 再開や管理は GMS 任せで実装が軽い | アプリ側で自前実装が必要（進捗バー・再開・SHA-256 検証・空き容量事前確認・モデル削除 UI）。未取得・オフライン時は明確に案内可能 | 同左（自前実装が必要だが、進捗・キャンセル・再開・空き容量チェック・モデル削除を完全に制御できる） | 同左（ただし 157〜444 MB のため Wi-Fi 推奨警告や長時間中断対策が必須となり UX 負荷大） | ダウンロード不要。iOS 15 端末のみ「iOS 16 以上で利用可能」と案内 |
| **運用コスト（無料配布・更新可否）** | **無料**。モデル配信・更新は GMS 基盤が担うため開発者側のホスティング保守ゼロ | **無料**（GitHub Releases 利用時）。ただし利用者急増時の AUP・帯域制限リスク（閾値未公開）とモデル更新マニフェスト保守が必要 | **無料**（GitHub Releases 利用時）。加えて公式重みからの自前 ONNX/ncnn 変換 CI・SHA-256 管理・AUP/帯域リスクの監視が必要 | 同左（さらに 1 ファイル 157〜444 MB で帯域消費が大きく GitHub Releases 負荷リスクが高い） | **無料**。OS アップデートに追従し運用コストゼロ |

---

## 4. 推奨案（暫定）と PoC 検証項目

現時点では実機での APK 増分・初回 DL サイズ・日本語 CER・非バンドル版 ML Kit のネットワーク挙動が未実測のため、結論は断定せず、オーナー方針の優先軸に応じた **2 つの暫定案** を提示する。

### 暫定推奨案 1: 最小容量・運用コスト最小ルート（Android ML Kit 非バンドル版 ＋ iOS Apple Vision）
- **構成**:
  - **Android**: `com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2` を採用し、`AndroidManifest.xml` の `com.google.mlkit.vision.DEPENDENCIES` メタデータは**記載せず**、`ModuleInstallClient` による初回利用時の明示ダウンロード＋進捗表示を行う。
  - **iOS**: **Apple Vision**（`VNRecognizeTextRequest` Revision 3 / `.accurate`）。アプリ最小 OS は **iOS 15.0 を維持**し、日本語 OCR のみ `#available(iOS 16.0, *)` で有効化（iOS 15 は非対応案内）。
- **適する判断軸**:
  - 「アプリ容量増を最小（Android 数百 KB〜、iOS 0 MB）にしたい」「無料かつ配信インフラ保守ゼロにしたい」「D-011 のとおり ML Kit の利用統計送信はプライバシーポリシーと Data Safety 申告で明記して許容する」「当面は Google Play 配布・GMS 端末を主対象とする」場合。
- **残る懸念・割り切り**:
  - Android で Google への利用統計送信を無効化できない点、非 GMS 端末で OCR 不可となる点、プロプライエタリ SDK 依存となる点、iOS の縦書きが段階対応となる点。

### 暫定推奨案 2: 完全 OSS・テレメトリゼロ・将来拡張ルート（Android PaddleOCR PP-OCRv5 自前配布 ＋ iOS Apple Vision）
- **構成**:
  - **Android**: **PaddleOCR PP-OCRv5 mobile（Apache-2.0、公式重みから CI で自前変換）** ＋ 軽量推論ランタイム（**RTen** または **ncnn** のいずれかを PoC で比較選定）＋ **GitHub Releases からの初回利用時オンデマンドダウンロード（SHA-256 固定・空き容量チェック・モデル削除 UI 付き）**。
  - **iOS**: 当面は容量増 0 MB の **Apple Vision（iOS 16.0+）** を維持し、将来「縦書き高精度化」や「デスクトップ（Windows/macOS）共通化」が必要になった段階で同じ PaddleOCR エンジンへ展開可能にする。
- **適する判断軸**:
  - 「利用統計を含め外部への常時送信を完全にゼロにしたい（[REQUIREMENTS.md](../REQUIREMENTS.md) §4 のプライバシー方針を厳格適用）」「非 GMS 端末や将来的な F-Droid 配布・デスクトップ対応を見据え Apache-2.0 互換 OSS で統一したい」場合。
- **残る懸念・割り切り**:
  - 推論エンジン本体がアプリバイナリへ常時含まれる点（ncnn / RTen でも数 MB 規模の増分見込み）、初回 DL 約 21 MB のダウンロード/再開/検証 UI の自前実装・保守コスト、GitHub Releases の大規模トラフィック時の AUP・帯域スロットリングリスク。

> **共通設計の推奨**: いずれの案を選ぶ場合も、[p08-ocr.md](p08-ocr.md) §5 のとおり Flutter 側に `OcrService`（モデル状態照会・オンデマンド取得・進捗通知・認識実行を含む抽象インターフェース）を置き、エンジンをアダプター層で隔離することで、案 1 から案 2 への将来移行（または Android の `play` / `foss` フレーバー分離）を低コストに保つ。

---

## 4A. PoC O2 の結果（非バンドル版 ML Kit、2026-12-11、CI run 48756866553）

Android エミュレータ（API 34、Google Play ストア付きイメージと、Google Play 開発者サービスなしの標準イメージ）で確認。生データは CI の artifact（保持 7 日）。

| 項目 | 結果 |
|---|---|
| APK 増分 | 全 ABI で +0.59 MB（バンドル版は +10.0〜14.8 MB） |
| モデルの取得 | 「ダウンロード」押下から 4.5 秒で利用可能。受信約 4.0 MB は Google Play 開発者サービスの UID（10130）側で、アプリの UID は受信 5.7 KB・送信 1.6 KB（同じ区間のバックグラウンド通信を含む） |
| 取得後のオフライン認識 | ネットワーク無効で成功（合成 3 枚、CER 0%） |
| 未取得かつオフライン | 「インターネットに接続してから再度お試しください」を表示し、認識を開始しない |
| Google Play 開発者サービスなし | 「この端末では文字認識を利用できません」を表示し、ダウンロードボタンを出さない |
| ML Kit 有効時だけに現れる送信先（OCR 後） | `firebaselogging.googleapis.com` のみ |
| 同ホストへの TLS アプリケーションデータ | 短文 2,076 B／長文 2,078 B（認識テキストは 132 B → 6,131 B、46 倍） |
| マニフェスト | `INTERNET` と `ACCESS_NETWORK_STATE` が加わる（ML Kit 無効ビルドは INTERNET なし） |

解釈（断定しない、D-012）:
- 公式のデータ開示（https://developers.google.com/ml-kit/android-data-disclosure 、確認日 2026-12-11）は「入力画像と認識結果は端末内で処理し、送信するのは端末・アプリ情報と性能などの利用統計」としており、SDK の挙動（モデル取得は Google Play 開発者サービスが担い、アプリ自身の通信は数 KB、認識テキストを 46 倍にしても送信量が変わらない）と整合する。暗号化のため中身は未確認で、通信量は補助証拠にとどまる。
- 利用統計の送信を止める公式の手段は見つかっていない。プライバシーポリシーとデータセーフティには「文字認識の利用時に Google へ利用統計が送信される」旨の記載が必要（文言の確定はオーナー確認事項）。
- 初回取得の方式（D-012）・オフライン動作・未取得時の案内という条件は満たした。ただし Google Play 開発者サービスのない端末では使えないため、その端末向けに案 2（PaddleOCR＋RTen）を用意するかは別途判断する。
- 次: 評価データセット（`lab/ocr-eval`、歴史的文書と現代文書を分けて集計）で縦書き・低解像度・傾き・段組み・表・領収書・申込書の精度を測る。実機（RD）でのモデル取得とキャンセルも確認する。

## 4B. 精度評価 第 1 回（2026-12-11、CI run 48765567852、現代文書の合成 56 枚）

Android は非バンドル版 ML Kit（日本語）、iOS は Apple Vision（シミュレータ）。数値は文字誤り率（CER、NFKC 正規化・空白除去後の平均。小さいほど良い）。歴史的文書（国立国会図書館の 14 件）は画像の取得と SHA-256 照合までは成功したが、正解テキストが未作成のため今回は採点していない。歴史的文書と現代文書は今後も別々に集計し、合算しない。

| カテゴリ（現代） | Android ML Kit | iOS Vision | 備考 |
|---|---:|---:|---|
| 横書き | 0.0% | 0.5% | |
| 傾き（±2〜5 度） | 0.0% | 0.0% | |
| ノイズ | 1.8% | 2.8% | |
| 低解像度 | 3.1% | 8.7% | |
| 一般印刷文書 | 0.5% | 0.1% | |
| 講義資料 | 6.5% | 0.0% | |
| 複数段組み | 5.3% | 10.5% | 読み順の指標は別（下記） |
| 領収書 | 58.4% | 45.7% | 金額の完全一致は Android 87.5%（14/16）、iOS 100%（16/16） |
| 申込書 | 37.5% | 39.5% | セル完全一致 約 32〜33% |
| 表 | 65.7% | 66.2% | セル完全一致 約 14% |
| 縦書き | 67.4% | 100.0% | iOS は認識結果が空 |

読み取り:
- 横書きの本文（印刷文書・講義資料・傾き・ノイズ・低解像度）は両 OS とも実用的な水準。
- 表・申込書・領収書の数値が悪いのは、両 OS とも文字は読めているが出力が列順・行順になり、正解（行ごとの TSV）と並びが合わないため（表は両 OS の出力が同一）。文字の読み取り精度と読み順を分けて測る指標（並び順を問わない文字一致率）を追加する。
- 縦書きは課題。Android は列単位では読めるが誤字と並びの乱れが多く、iOS Vision は日本語の縦書きを認識しなかった。オーナー方針どおり縦書きは段階対応とし、第 1 段階は横書きを対象にする。縦書きは案 2（PaddleOCR＋RTen）の PoC で比較する。
- 実機と実際のスキャン書類での確認はまだ。歴史的文書の正解テキストを作成してから採点する。

## 4C. 歴史的文書の精度評価（2026-12-11、CI run 48775033149）

国立国会図書館（NDL）の公開資料 14 件を評価した。正解テキストは AI が下書きし、抜き取り確認は 1 件のため、結果は暫定。歴史的文書（historical）と現代文書（modern）は era 別に集計する。

| era | category | 資料数 | Android 平均 CER | iOS 平均 CER |
|---|---|---:|---:|---:|
| historical | horizontal | 4 | 22.2% | 16.0% |
| historical | multicolumn | 3 | 69.7% | 64.4% |
| historical | table | 3 | 89.3% | 81.3% |
| historical | vertical | 4 | 91.3% | 97.6% |

## 4D. 読み順を除いた文字一致と読み順の影響

`lab/ocr-eval` の `lab/p08-ocr/dataset/score.py` は、正解と認識結果から空白を除き、文字ごとに両者の出現回数の小さい方を合計して一致文字数を求める。文字の重複は出現回数に含め、出現順は問わない。

- `bag_recall` は一致文字数を正解の文字数で割った値。
- `bag_precision` は一致文字数を認識結果の文字数で割った値。
- `bag_f1` は recall と precision の調和平均（一致文字数の 2 倍を両者の文字数の合計で割った値）。
- `order_gap` は `max(0, CER_normalized - (1 - bag_f1))`。`CER_normalized` は NFKC 正規化・空白除去後の CER。この差は読み順の影響を見積もる参考値。

正解・認識結果がともに空なら bag の 3 指標は 1、片方だけが空なら 0。表は採点済み画像ごとの値の単純平均。

### CI 成果物の再集計

各セルは **Android / iOS**。`order_gap` の単位はポイント、ほかの指標は % です。

| era | category | 各OSの画像数 | 平均CER | bag_recall | bag_precision | bag_f1 | order_gap |
|---|---|---:|---:|---:|---:|---:|---:|
| historical | horizontal | 4 | 22.2 / 16.0 | 84.9 / 85.3 | 86.1 / 85.8 | 85.4 / 85.5 | 7.7 / 1.7 |
| historical | multicolumn | 3 | 69.7 / 64.4 | 81.1 / 48.4 | 76.7 / 91.3 | 78.2 / 52.9 | 47.9 / 17.2 |
| historical | table | 3 | 89.3 / 81.3 | 24.3 / 33.3 | 64.0 / 79.8 | 28.3 / 41.9 | 17.6 / 23.1 |
| historical | vertical | 4 | 91.3 / 97.6 | 57.0 / 2.5 | 74.0 / 54.5 | 59.8 / 4.5 | 51.0 / 2.1 |
| modern | form | 4 | 37.5 / 39.5 | 97.4 / 97.7 | 97.4 / 97.7 | 97.4 / 97.7 | 34.9 / 37.2 |
| modern | horizontal | 5 | 0.0 / 0.5 | 100.0 / 99.5 | 100.0 / 100.0 | 100.0 / 99.8 | 0.0 / 0.2 |
| modern | lecture | 4 | 6.0 / 0.0 | 94.0 / 98.2 | 95.8 / 98.2 | 94.9 / 98.2 | 0.9 / 0.0 |
| modern | lowres | 5 | 3.3 / 8.6 | 96.7 / 91.4 | 98.0 / 93.5 | 97.3 / 92.4 | 0.6 / 1.1 |
| modern | multicolumn | 10 | 25.8 / 50.0 | 88.3 / 50.0 | 93.7 / 50.0 | 90.7 / 50.0 | 16.5 / 0.0 |
| modern | noise | 5 | 1.6 / 2.8 | 98.4 / 97.2 | 98.5 / 97.9 | 98.5 / 97.6 | 0.1 / 0.3 |
| modern | printed | 4 | 0.9 / 0.1 | 97.2 / 99.9 | 97.1 / 100.0 | 97.1 / 99.9 | 0.0 / 0.1 |
| modern | receipt | 4 | 58.4 / 45.6 | 96.6 / 100.0 | 96.6 / 100.0 | 96.6 / 100.0 | 55.1 / 45.6 |
| modern | skew | 5 | 0.0 / 0.0 | 100.0 / 100.0 | 100.0 / 100.0 | 100.0 / 100.0 | 0.0 / 0.0 |
| modern | table | 5 | 65.8 / 66.2 | 98.7 / 100.0 | 100.0 / 100.0 | 99.3 / 100.0 | 65.1 / 66.2 |
| modern | vertical | 5 | 64.1 / 100.0 | 63.4 / 0.0 | 82.9 / 0.0 | 71.7 / 0.0 | 35.8 / 0.0 |

現代の表・申込書・領収書では、CER が約 37〜66% でも `bag_f1` は 96.6〜100% だった。この評価セットでは、読み順の乱れが CER を押し上げた主因と考えられる。読み順や文書構造の復元は [OCR 後処理の設計](p08-ocr-postprocess.md) を参照。

## 4E. 初回ダウンロードの開始条件（2026-12-11、CI run 48787014079）

Play Store 版 AVD で Google Play 開発者サービス（GMS）の自己更新完了後に確認した。アプリを起動しただけでは取得は始まらなかった。`TextRecognition.getClient` で認識器を作った時点で `ChimeraConfigurator urgentFeatures: mlkit.ocr.japanese` がログに出て、モデル取得が始まった。

[D-013](../DECISIONS.md) に従い、未取得時はユーザーが「ダウンロード」を押すまで ML Kit の API に触れない。取得済みかどうかはアプリ側のフラグで記録し、フラグはバックアップ対象外とする。`poc/ocr-unbundled` に実装し、押下前に取得が始まったら失敗とする検査を CI に追加した。検査結果は待機中。

## 5. 各案の PoC で確認すべき項目

### 5.1 ネットワーク検証の共通手順（通信量比較だけで断定しない）
オーナー追加指示に基づき、案 1・案 2 いずれの PoC でも以下の **4 層チェック** をすべて実施し、結果を記録する。

1. **公式仕様・規約の確認（事前照合）**:
   - 採用 SDK・ランタイム・HTTP クライアントの公式ドキュメント（Data Disclosure / Terms of Service / LICENSE）に、テレメトリ・モデル自動更新・クラッシュ送信等の記述がないか確認し、想定通信先リストを作成する。
2. **ビルド成果物の静的検査**:
   - `merged AndroidManifest.xml`（Android）および `Info.plist` / リンクフレームワーク一覧（iOS）を baseline ビルドと diff 比較する。
   - Android では特に `INTERNET`、`ACCESS_NETWORK_STATE`、`datatransport(CCT)`（`TransportBackendDiscovery`、`JobInfoSchedulerService`）、`MlKitInitProvider`、`com.google.mlkit.vision.DEPENDENCIES` の有無を確認する。
   - `./gradlew :app:dependencies`（および Rust `cargo tree`）で、`transport-runtime` や意図しない分析 SDK が推移的に混入していないか確認する。
3. **実行時ログ（logcat / OSLog）の確認**:
   - 「起動直後」「モデル未取得での OCR 画面遷移」「初回ダウンロード中」「ダウンロード完了後の初回 OCR」「オンライン状態での連続 OCR」「オフライン OCR → オンライン復帰後（バッチ遅延送信の有無）」の各フェーズでログを採取する。
   - ML Kit では `MlKit` / `TransportRuntime` / `CctTransportBackend` / `ModuleInstall` 等のタグ、自前配布では HTTP クライアントのリダイレクト・リトライログを確認する。
4. **パケット・送信先・入力相関の動的検証**:
   - pcap による総通信量の増減だけで判断せず、**DNS クエリ・TLS SNI（接続先ホスト）・通信発生タイミング・プロセス由来（アプリ UID か GMS UID か）** を記録する。
   - 案 1（ML Kit 非バンドル版）では、**入力画像のサイズ・認識文字数を大きく変えた複数パターン**（例: ほぼ白紙の小画像 vs 濃密テキストの高解像度画像、短い文 vs 長文）で OCR を実行し、送信回数・TLS ペイロード長に画像サイズや文字数との相関がないか確認する（公式仕様「画像・テキスト非送信、メトリクスのみ送信」との整合検証）。あわせて GMS プロセス側の通信も対象に含めて観察する。
   - 案 2（自前配布）では、初回モデル DL 時の接続先が `github.com` および GitHub のリリースアセット CDN（`objects.githubusercontent.com` / `release-assets.githubusercontent.com`）のみであること、DL 完了後のオンライン OCR で外部接続が **0 回** であることを確認する。
   - **オフライン完走確認**: モデル取得完了後に機内モードへ切り替え、アプリ完全終了→再起動後に複数ページの OCR がエラーなく完了することを確認する。

### 5.2 案 1（ML Kit 非バンドル版 ＋ Apple Vision）固有の PoC 確認項目
1. **サイズ実測**:
   - Android の ABI 別リリース APK / AAB 増分（`armeabi-v7a` / `arm64-v8a` / `x86_64`）を baseline および前回バンドル版実測（+10.0〜14.8 MB）と比較。
   - 初回 `ModuleInstallClient.installModules()` 実行時の `totalBytesToDownload` 実測値。
2. **初回ダウンロード UX 実測**:
   - `DEPENDENCIES` メタデータなし構成で、アプリインストール直後に通信・DL が走らないことを確認。
   - `areModulesAvailable()` → `installModules()` + `InstallStatusListener` で進捗（% / MB）が滑らかに更新されるか、機内モード・通信切断・キャンセル時のエラーコードと再試行動作。
3. **非 GMS 環境での安全動作**:
   - Google Play 開発者サービスを含まないエミュレータ（AOSP イメージ）または非 GMS 環境で、クラッシュせず事前判定（`GoogleApiAvailability`）と分かりやすい非対応案内が表示されること。
4. **精度・速度・座標粒度**:
   - [p08-ocr.md](p08-ocr.md) §7 の共通評価セット（横書き・2 段組み・縦書き・ルビ・小文字）で CER・処理時間・ピーク RSS を測定。
   - Apple Vision は iOS 16+ 実機での `boundingBox(for:)` 日本語粒度および iOS 15 シミュレータ/実機での `#available(iOS 16.0, *)` ガード挙動を確認。

### 5.3 案 2（PaddleOCR PP-OCRv5 自前配布 ＋ RTen / ncnn）固有の PoC 確認項目
1. **変換再現性と推論ランタイム選定**:
   - 公式重み（`PaddlePaddle/PP-OCRv5_mobile_det` / `rec`）を CI 上で `Paddle2ONNX`（または ncnn 向け PNNX）変換し、RTen と ncnn のそれぞれで Android（arm64-v8a / armeabi-v7a）での演算子互換・推論時間・ピーク RAM（3 GB 端末目標内か）・エンジン本体 APK 増分を実測比較。
2. **配布・改ざん検知・再開の堅牢性**:
   - テスト用 Public Release アセットからダウンロードし、SHA-256 正常一致での確定、意図的ハッシュ不一致での即時破棄を確認。
   - ダウンロード途中で機内モード→5 分以上待機（JWT リダイレクト URL 失効後）→再開した際に、元 URL 再取得＋`Range` リクエストで正しく再開・完了できるか確認。
   - 空き容量不足シミュレーション時の事前エラー案内、アプリ内からのモデル削除→再取得サイクルを確認。
3. **日本語精度（特に縦書き・ルビ）**:
   - 案 1 と同一の合成テストセット＋国立国会図書館 `pdmocrdataset` 抜粋で横書き・縦書き・ルビの CER と読み順を比較し、案 1 に対する優位性（エンジン増分・保守コストに見合うか）を評価する。

---

## 6. 確認した一次情報一覧（確認日: 2026-12-11）

| 分類 | 資料名 / リポジトリ | URL | 確認内容 |
|---|---|---|---|
| Google ML Kit | Text Recognition v2 Android ガイド | https://developers.google.com/ml-kit/vision/text-recognition/v2/android | 非バンドル版依存、`DEPENDENCIES` メタデータ、サイズ目安（約 260 KB / ABI） |
| Google ML Kit | ML Kit Release Notes | https://developers.google.com/ml-kit/release-notes | `play-services-mlkit-text-recognition-japanese:16.0.2`（2026-10-26）確認 |
| Google Play services | ModuleInstallClient API ガイド | https://developers.google.com/android/guides/module-install-apis | `areModulesAvailable`、`installModules`、`deferredInstall`、`InstallStatusListener`、`ProgressInfo` |
| Google ML Kit | Android Data Disclosure | https://developers.google.com/ml-kit/android-data-disclosure | 収集データ（端末情報・アプリ情報・インストール識別子・性能/利用メトリクス）、HTTPS 暗号化、Data Safety 申告責任 |
| Google ML Kit | ML Kit Terms of Service | https://developers.google.com/ml-kit/terms | 端末内処理、定期サーバー接続・メトリクス送信、告知義務、公式オプトアウト手段の記載なし |
| Apple Vision | `VNRecognizeTextRequest` / Revision 3 / `RecognizeTextRequest` | https://developer.apple.com/documentation/vision/vnrecognizetextrequest https://developer.apple.com/documentation/vision/vnrecognizetextrequestrevision3 https://developer.apple.com/documentation/vision/recognizetextrequest | iOS 16.0+ 日本語対応（`.accurate`）、縦書き専用プロパティ記載なし |
| Apple Vision | `VNRecognizedText.boundingBox(for:)` / `ImageAnalyzer` | https://developer.apple.com/documentation/vision/vnrecognizedtext/boundingbox(for:) https://developer.apple.com/documentation/visionkit/imageanalyzer | 座標粒度仕様、VisionKit 解析 API |
| Apple 規約 | App Store Review Guidelines | https://developer.apple.com/app-store/review/guidelines/ | 2.5.2（外部からの実行コードダウンロード禁止と純データファイルの扱い） |
| Google Play 規約 | Device and Network Abuse ポリシー | https://support.google.com/googleplay/android-developer/answer/9888379 | Google Play 外からの実行コード（dex/JAR/.so 等）ダウンロード禁止 |
| GitHub | About releases | https://docs.github.com/en/repositories/releasing-projects-on-github/about-releases | 1 ファイル 2 GiB 未満、1 リリース 1,000 アセット、合計サイズ・帯域上限なし |
| GitHub | Terms of Service / Acceptable Use Policies | https://docs.github.com/en/site-policy/github-terms/github-terms-of-service https://docs.github.com/en/site-policy/acceptable-use-policies/github-acceptable-use-policies | リリース資産の本来の目的と過度な負荷・汎用 CDN 利用に関する規約制約 |
| Tesseract | `tesseract` / `tessdata_fast` / `tessdata_best` / `leptonica` | https://github.com/tesseract-ocr/tesseract https://github.com/tesseract-ocr/tessdata_fast https://github.com/tesseract-ocr/tessdata_best https://github.com/DanBloomberg/leptonica | Apache-2.0 / BSD-2-Clause、`jpn`/`jpn_vert` モデルサイズ目安 |
| PaddleOCR | `PaddleOCR` / `Paddle2ONNX` / 公式 PP-OCRv5 モデル | https://github.com/PaddlePaddle/PaddleOCR https://github.com/PaddlePaddle/Paddle2ONNX https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec | Apache-2.0、PP-OCRv5 mobile サイズ（4.7 MB + 16 MB）、縦書き対応状況 |
| 推論ランタイム | `onnxruntime` / `rten` / `ncnn` / `Paddle-Lite` / `RapidOCR` | https://github.com/microsoft/onnxruntime https://github.com/robertknight/rten https://github.com/Tencent/ncnn https://github.com/PaddlePaddle/Paddle-Lite https://github.com/RapidAI/RapidOCR | 各ライセンス（MIT / Apache-2.0 / BSD-3-Clause）、モバイルサイズ目安、保守状況 |
| その他 OSS | `manga-ocr` / `ndlocr-lite` / `yomitoku` | https://github.com/kha-white/manga-ocr https://github.com/ndl-lab/ndlocr-lite https://github.com/kotaro-kinoshita/yomitoku | ライセンス（Apache-2.0 / CC BY 4.0 / CC BY-NC-SA 4.0）、モデルサイズ（約 444 MB / 約 157 MB） |
