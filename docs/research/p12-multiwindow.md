# P12 下調べ: OS のマルチウィンドウ対応（M3）

- 作成日: 2026-12-11
- 対象マイルストーン: M3（OS が許容するマルチウィンドウ）
- 対象環境: Flutter 3.50 + Rust / Android・iOS（スマートフォン＋タブレット）、オフライン完結
- 関連資料:
  - [POC_PLAN.md](../POC_PLAN.md)（P12: OS のマルチウィンドウ制約）
  - [FEATURES.md](../FEATURES.md)（マルチタスク「OS が許容するマルチウィンドウ」）
  - [ARCHITECTURE.md](../ARCHITECTURE.md)（§2 設計原則、§3 DocumentSession、§5 ファイル安全性）
  - [ADR-0003](../adr/0003-render-engine.md)（PDFium は pdfrx が単一所有）
  - [ADR-0007](../adr/0007-test-environment.md) / [REAL_DEVICE_CHECKLIST.md](../REAL_DEVICE_CHECKLIST.md)（RD-11）

> **記述ルール**: Web 上の一次情報（Flutter 公式ドキュメント・リリースノート・GitHub Issue、Apple / Android 公式ドキュメント）および本リポジトリの実コードを確認し、出典 URL と確認日（`2026-12-11`）を付記した。一次情報・CI・実機で確認できていない事項は **UNVERIFIED** と明記し、推測で補完しない。

---

## 1. 結論（エグゼクティブサマリー）

### 1.1 段階ごとの推奨

本アプリは既にアプリ内マルチタスク（複数タブ・左右/上下分割・複数フローティング・同一 PDF の `DocumentSession` 共有）を M1〜M2 で実装済みである。OS レベルのマルチウィンドウは「1 ウィンドウの分割・リサイズ追従」と「同一アプリの複数 OS ウィンドウ同時起動」で技術的難易度とリスクがまったく異なるため、以下の **3 段階** に分けて進めることを推奨する。

| 段階 | スコープ | 推奨時期 | 技術的実現性・判断 | 工数感 |
|---|---|---|---|---|
| **Phase 1: 最小限の対応（推奨・即着手可）** | **現在の 1 ウィンドウが OS の分割画面・Slide Over（320pt）・Stage Manager・Android フリーフォーム／Desktop モードの動的リサイズに破綻なく追従すること** | **M3 で今すぐ実施** | **高（現行土台で対応可能）**。iOS は既に `UIScene`（`FlutterSceneDelegate`）採用済みかつ `UIRequiresFullScreen` 未設定、Android も `configChanges` 対応済みでリサイズ可能。残課題は狭幅 UI の不具合修正・マニフェスト明示・自動テスト整備。 | **1〜2 日**（PR 1〜2 本） |
| **Phase 2: 準マルチウィンドウ／大画面最適化** | 他アプリとの並置利用を実用化する連携（他アプリからの「共有/開く」受信、ドラッグ＆ドロップ、外付けキーボード/マウス操作、Android 16 適応要件・Desktop モードのシステムバー調整） | M3 後半〜M4 | **高**。単一エンジン・単一 Isolate のまま実現でき、ADR-0003（PDFium 単一所有）や安全保存と衝突しない。 | **3〜5 日** |
| **Phase 3: 完全対応（同一アプリの複数 OS ウィンドウ）** | iPadOS `UIApplicationSupportsMultipleScenes = true` / Android 多重インスタンス（`PROPERTY_SUPPORTS_MULTI_INSTANCE_SYSTEM_UI` + 複数 `Activity`）で **本アプリ自体を 2 ウィンドウ以上同時表示** | **M5 以降または上流対応待ち（現時点は非推奨）** | **低〜中（重大なブロッカーあり）**。Flutter 3.50 の単一エンジン multi-view API はデスクトップ向け実験段階であり、モバイル（iOS/Android）向け公式 API は未提供。`FlutterEngineGroup` による複数エンジン方式は **同一プロセス内に複数 Dart Isolate を生むため、`pdfrx` の PDFium プロセスグローバル競合（`espresso3389/pdfrx#722`）と本アプリ原則（ADR-0003「PDFium は 1 経路のみ」）に直接衝突する**。また `workspace.json`・Rust 履歴 DB シングルトン・iOS ブックマークキー・保存後リロード同期の大改修が必要。 | **2〜4 週間**（＋ `pdfrx` / Flutter 上流対応待ち） |

**結論の要約**:
1. **M3 では Phase 1（1 ウィンドウの分割・リサイズ完全追従）を確実に仕上げる**。iPadOS の Split View / Slide Over / Stage Manager や Android の分割画面・フリーフォーム・Desktop ウィンドウイングで「他アプリ（メモ・ブラウザ等）と本アプリを並べて使う」用途は **Phase 1 だけで成立**し、本アプリ内の PDF 比較は既存の左右/上下分割・フローティング機能で完結する。
2. **Phase 3（同一アプリの複数 OS ウィンドウ）は M3 では着手しない**。Flutter のモバイル向け単一エンジン multi-view 対応、または `pdfrx` のプロセス横断 PDFium ゲート対応（`pdfrx#722`）の見通しが出るまで延期し、現時点では `UIApplicationSupportsMultipleScenes = false` および単一インスタンス構成を維持する。

### 1.2 今すぐ着手できる最小対応（Phase 1）のタスク案

以下の 4 タスク（計 1〜2 日、1〜2 PR）に分解すれば、CI のみで検証しつつ即着手できる。

1. **T1: 狭幅（320pt / 320dp）および動的リサイズで崩れる既存 UI の修正**
   - `app/lib/editor/page_edit_flow.dart`（L284-286）の PDF 結合順ダイアログ固定幅 `SizedBox(width: 420, height: 280)` を `MediaQuery.sizeOf(context)` に基づく上限クランプへ修正（`library_page.dart` L588 の `math.min(420, ...)` と統一）。
   - `app/lib/editor/page_edit_dialogs.dart`（L232-234）のトリミングダイアログ固定幅 `SizedBox(width: 460, ...)` を同様に画面幅クランプへ修正し、四隅ハンドル（`-18` オフセット）のクリップ・操作性を確認。
   - `app/lib/ui/app.dart`（L507-538）の `HomePage` AppBar（アクション 4 個＋タイトル）を 320pt＋文字拡大時にオーバーフローしないよう調整（タイトルに `overflow: TextOverflow.ellipsis`、狭幅時は一部アクションを `PopupMenuButton` 格納等）。
   - `app/lib/ui/workspace_view.dart` の `_floating`（既定 `360×480`）で、狭幅時（例: 320pt）にフローティングが開いても背面操作不能・移動不能にならない最小サイズ調整または幅クランプ方針の整備。
   - `app/lib/history/history_page.dart` カレンダー日付セル（固定高さ `48`）、`app/lib/forms/forms_page.dart` 入力シート、`app/lib/annotations/annotations_page.dart` ツールバーの 320pt・狭高（横向き分割画面＋キーボード）時のオーバーフロー確認と修正。
2. **T2: OS マニフェスト・ウィンドウ設定の明示と確認**
   - Android `app/android/app/src/main/AndroidManifest.xml`: `<activity>` に `android:resizeableActivity="true"` を明示し、Android 15/16 のマルチウィンドウ・Desktop モードでのリサイズ意図を明確化。
   - Android `MainActivity.kt` / `workspace_view.dart`: マルチウィンドウ中（`Activity.isInMultiWindowMode`）に全画面モード（`setImmersive`）を実行した際の挙動を確認し、システムバー非表示が効かない環境でも全画面終了ボタンが常に操作可能であることを担保。
   - iOS `app/ios/Runner/Info.plist`: `UIRequiresFullScreen` を設定しない（現行どおり未設定維持）、`UIApplicationSupportsMultipleScenes` は Phase 1 では `false` のまま維持。必要に応じ iPadOS の最小ウィンドウサイズ制限（`UISceneSizeRestrictions`）の要否を検証。
3. **T3: 狭幅・動的リサイズの Widget テスト追加（CI `analyze-test` で常時検証）**
   - `320×568`（iPad Slide Over 相当）、`360×400`（横向き分割画面の狭高相当）、`768×1024`（iPad 縦）、`1180×820`（iPad 横）の各サイズおよび表示中の動的サイズ変更で、`HomePage` / `WorkspacePage`（分割・フローティング含む）/ `PageOrganizer` / `AnnotationsPage` / `FormsPage` / `HistoryPage` / 結合・トリミングダイアログに RenderFlex overflow や例外が出ないことを検証する Widget テストを追加。
4. **T4: Android エミュレータでのリサイズ統合テスト・実機チェック項目詳細化**
   - CI の `android-integration` で `adb shell wm size` による動的解像度切替時にアプリがクラッシュ・状態消失しないスモークテストを検討（API 34 エミュレータでの安定性は事前検証）。
   - 実機でしか確認できない Split View / Slide Over / Stage Manager / DeX 項目を RD-11 の確認手順として整理。

---

## 2. (1) Flutter 3.50 時点の iOS `UIScene`・Multi-Window の状況

### 2.1 本リポジトリの現状（iOS）

コード確認結果（2026-12-11）:
- [app/ios/Runner/Info.plist](../../app/ios/Runner/Info.plist)（L29-49）:
  - `UIApplicationSceneManifest` を設定済み。
  - `UIApplicationSupportsMultipleScenes` は `false`。
  - `UISceneDelegateClassName` は `$(PRODUCT_MODULE_NAME).SceneDelegate`、`UISceneStoryboardFile` は `Main`。
  - `UIRequiresFullScreen` は **未設定**（Apple 非推奨キーを使っていないため、1 ウィンドウでの Split View / Slide Over / Stage Manager リサイズを阻害しない）。
  - `UISupportedInterfaceOrientations~ipad` は 4 方向すべて対応（L62-68）。
- [app/ios/Runner/SceneDelegate.swift](../../app/ios/Runner/SceneDelegate.swift): `class SceneDelegate: FlutterSceneDelegate {}` で標準の `UIScene` ライフサイクルを採用済み。
- [app/ios/Runner/AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift)（L8-25）: `FlutterAppDelegate, FlutterImplicitEngineDelegate` を実装し、`didInitializeImplicitFlutterEngine(_:)` でプラグインと `FileAccessChannel` を登録している。
- `app/ios/Runner.xcodeproj/project.pbxproj`: `TARGETED_DEVICE_FAMILY = "1,2"`（iPhone / iPad 両対応）、`IPHONEOS_DEPLOYMENT_TARGET = 15.0`。
- [app/ios/Runner/Base.lproj/Main.storyboard](../../app/ios/Runner/Base.lproj/Main.storyboard): `FlutterViewController` を初期 VC として生成（暗黙エンジンを使用）。

### 2.2 iOS `UIScene` 対応と 1 ウィンドウ vs 複数シーンの違い

一次情報（確認日: 2026-12-11）:
- Flutter 公式 — UIScene 移行ガイド: https://docs.flutter.dev/to/uiscene-migration / https://docs.flutter.dev/reference/ios-updates
- Apple Developer — `UIApplicationSupportsMultipleScenes`: https://developer.apple.com/documentation/bundleresources/information-property-list/uiapplicationscenemanifest/uiapplicationsupportsmultiplescenes
- Apple Technical Note TN3192 — `UIRequiresFullScreen` 非推奨化と移行: https://developer.apple.com/documentation/technotes/tn3192
- Apple Developer — `UISceneSizeRestrictions`: https://developer.apple.com/documentation/uikit/uiscenesizerestrictions
- Flutter GitHub Issue #48838（iPad 複数ウィンドウ）: https://github.com/flutter/flutter/issues/48838
- Flutter GitHub Issue #170178（エンジン側 UIScene API 移行）: https://github.com/flutter/flutter/issues/170178

確認された仕様と重要ポイント:
1. **`UIScene` ライフサイクル自体は完了済み**:
   - Apple は新しい iOS SDK（Xcode 27 / iOS 27 世代以降）で `UIScene` ライフサイクル採用を必須化している。
   - Flutter は **3.38** で `UIScene` 移行ツールを導入し、**3.41** で `UIScene` を既定有効化した。本リポジトリは既に `FlutterImplicitEngineDelegate` + `FlutterSceneDelegate` 構成になっており、Apple の `UIScene` 必須要件は満たしている。
2. **「1 ウィンドウでの iPad マルチタスク」は `UIApplicationSupportsMultipleScenes = false` のままで動作する**:
   - Split View（他アプリとの左右分割）、Slide Over（幅約 320pt のオーバーレイ）、Stage Manager / iPadOS のウィンドウサイズ変更は、`UIRequiresFullScreen` を有効化しない（未設定）かつ 4 方向回転対応していれば、**単一シーン（`UIApplicationSupportsMultipleScenes = false`）のまま参加できる**。
   - Apple TN3192 で `UIRequiresFullScreen` は非推奨（Deprecated）となり、Stage Manager やウィンドウ化された iPadOS 環境ではアプリが動的リサイズに追従することが前提となっている。サイズ下限を伝えたい場合は `UIWindowScene.sizeRestrictions`（`UISceneSizeRestrictions`）を用いる。
3. **「同一アプリの複数ウィンドウ（`UIApplicationSupportsMultipleScenes = true`）」は Flutter 標準では自動対応しない**:
   - Flutter の `FlutterImplicitEngineDelegate` は**単一の暗黙エンジン**を前提としており、`UIApplicationSupportsMultipleScenes = true` にしても複数 `UIWindowScene` へ自動でエンジンや `FlutterView` を割り当ててはくれない。
   - 複数シーンを動かすには、`SceneDelegate.scene(_:willConnectTo:options:)` でシーンごとに `FlutterEngineGroup` から `FlutterEngine` と `FlutterViewController` を手動生成・登録する必要がある。
   - 本アプリの [AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift) には単一シーン前提の箇所がある:
     - `private var fileAccess: FileAccessChannel?` が `AppDelegate` に 1 つだけ（複数エンジン時はエンジンごとの登録が必要）。
     - `FileAccessChannel.presentPicker`（L199-208）が `pickerResult` を単一保持し、`UIApplication.shared.connectedScenes` から `.foregroundActive` かつ `isKeyWindow` を探している（複数シーンで同時にフォアグラウンド表示され得る iPadOS では、呼び出し元シーンの `UIWindowScene` / `FlutterViewController` を明示しないと別ウィンドウにピッカーが出る恐れがある）。
     - `printing` プラグイン（v5.15.1）の `UIPrintInteractionController` / `UIActivityViewController` が複数シーン環境で正しいシーンにポップオーバー表示されるかは **UNVERIFIED**。

### 2.3 Flutter 3.50 時点の Multi-Window（複数 `FlutterView` / 複数 Engine）の状況

一次情報（確認日: 2026-12-11）:
- Flutter 公式 — Multiple Flutters（`FlutterEngineGroup`）: https://docs.flutter.dev/add-to-app/multiple-flutters
- Flutter GitHub Issue #30701（Desktop multi-window）: https://github.com/flutter/flutter/issues/30701
- Flutter GitHub Issue #142845（Multi View for Windows/macOS）: https://github.com/flutter/flutter/issues/142845
- `pdfrx` GitHub Issue #722（Process-wide PDFium gate for multiple Flutter engines）: https://github.com/espresso3389/pdfrx/issues/722

Flutter の複数ウィンドウ実現アプローチは大きく 2 系統あるが、モバイルでの状況は次のとおり:

| 方式 | 仕組み | Flutter 3.50 時点のモバイル対応状況 | 本アプリとの適合性 |
|---|---|---|---|
| **方式 A: 単一 Engine・複数 `FlutterView`（Multi-View / Windowing API）** | 1 つの Dart Isolate 内で `PlatformDispatcher.views` / `View` ウィジェット経由で複数 OS ウィンドウを描画。状態・`DocumentOpener`・`pdfrx` を同一 Isolate で安全共有できる。 | **モバイル未対応**。3.44〜3.50 で進展している実験的 Windowing API（`WindowController` 等）は **デスクトップ（Windows / macOS / Linux）向け**。iOS（#48838）/ Android 向け公式単一エンジン multi-window API の安定提供は確認できない（今後の提供時期は **UNVERIFIED**）。 | **理想構成**。将来モバイルで安定提供されれば、ADR-0003（PDFium 単一所有）を崩さずに複数 OS ウィンドウへ拡張できる。 |
| **方式 B: 複数 Engine（`FlutterEngineGroup`）** | iOS `SceneDelegate` や Android 複数 `FlutterActivity` から `FlutterEngineGroup` でエンジンを複製。GPU コンテキストやスナップショットを共有し追加メモリは約 180 KB（公式値）。 | **API 自体は iOS/Android で利用可能**（本来は add-to-app 向け）。ただし**各エンジンが独立した Dart Root Isolate** になり、Dart メモリ・Widget ツリー・状態は共有できない。 | **本アプリでは重大なブロッカーあり（下記参照）**。 |

**方式 B（`FlutterEngineGroup`）が本アプリで直面する重大ブロッカー**:
1. **`pdfrx` / PDFium のプロセスグローバル競合（致命的）**:
   - PDFium はプロセスグローバルな状態（`FPDF_InitLibrary` / `FPDF_DestroyLibrary`）を持ちスレッドセーフでない。本アプリは [ADR-0003](../adr/0003-render-engine.md) および [ARCHITECTURE.md](../ARCHITECTURE.md) §2 で「プロセス内で PDFium を呼ぶ経路を 1 つに限定する」と定めている。
   - `FlutterEngineGroup` で 2 つのエンジンが同一 OS プロセス内に起動すると、2 つの Dart Root Isolate がそれぞれ独立した `pdfrx` ワーカーを起動し、同一の `libpdfium` へ並行アクセス・終了時破棄を行う競合リスクが生じる（`espresso3389/pdfrx#722` で追跡されている課題）。`pdfrx 3.5.0` のモバイル実機で 2 エンジン同時描画・片側破棄が安全に動作するかは **UNVERIFIED** であり、検証なしに有効化するとネイティブクラッシュの原因になる。
2. **`flutter_rust_bridge` v2 と Rust 側グローバル状態**:
   - `flutter_rust_bridge` では Isolate ごとに `await RustLib.init()` が必要だが、ネイティブ `.so`/`.dylib` はプロセス内で共有される。
   - 本アプリの [app/rust/src/api/history_api.rs](../../app/rust/src/api/history_api.rs)（L7-27）は `static STORE: OnceLock<Mutex<Option<HistoryStore>>>` を持ち、`history_open` が呼ばれるたびに `*guard = Some(HistoryStore::open(db_path)?)` で既存接続を上書きする実装になっている。2 つ目のエンジンが `main()` で `history.open(...)` を呼ぶと、1 つ目のエンジンが使用中の接続を差し替える（冪等化・接続再利用への改修が必要）。
3. **プラグインの複数エンジン対応**:
   - `printing`（印刷・共有）、`path_provider`、および自前の `FileAccessChannel` / `reader_system_ui` を全エンジンで独立登録し、静的状態が競合しないことを検証する必要がある（`printing 5.15.1` の複数エンジン同時動作は **UNVERIFIED**）。

---

## 3. (2) Android のマルチウィンドウ・フリーフォーム・多重インスタンス・Desktop モード

### 3.1 本リポジトリの現状（Android）

コード確認結果（2026-12-11）:
- [app/android/app/src/main/AndroidManifest.xml](../../app/android/app/src/main/AndroidManifest.xml):
  - `android:resizeableActivity` は未指定（API 24+ の既定値は `true`）。
  - `android:launchMode="singleTop"`、`android:taskAffinity=""`。
  - `android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"`（分割画面切替・リサイズ・回転で Activity が破棄再生成されない設定）。
  - `android:windowSoftInputMode="adjustResize"`。
  - `android.window.PROPERTY_SUPPORTS_MULTI_INSTANCE_SYSTEM_UI` や `android:documentLaunchMode` は未設定。
- [app/android/app/build.gradle.kts](../../app/android/app/build.gradle.kts): `compileSdk = flutter.compileSdkVersion`、`minSdk = flutter.minSdkVersion`、`targetSdk = flutter.targetSdkVersion`。
- [app/android/app/src/main/kotlin/jp/pdfnoapp/app/MainActivity.kt](../../app/android/app/src/main/kotlin/jp/pdfnoapp/app/MainActivity.kt): `FlutterActivity` を継承し、`configureFlutterEngine` で `FileAccessChannel` と `jp.pdfnoapp.app/reader_system_ui`（API 35+ の `WindowInsetsController` 制御）を登録。

### 3.2 Android 公式仕様の整理

一次情報（確認日: 2026-12-11）:
- Android Developers — マルチウィンドウモードのサポート（Views）: https://developer.android.com/develop/ui/views/layout/support-multi-window-mode
- Android Developers — マルチウィンドウモードのサポート（Compose）: https://developer.android.com/develop/ui/compose/layouts/adaptive/multi-window-mode
- Android Developers — Large screens multi-window & multi-resume: https://developer.android.com/guide/topics/large-screens/multi-window-support
- Android Developers — Desktop windowing: https://developer.android.com/develop/ui/compose/layouts/adaptive/desktop-windowing
- Android Developers — Android 16（API 36）動作変更（大画面の適応レイアウト必須化）: https://developer.android.com/about/versions/16/behavior-changes-16

確認された仕様と本アプリへの影響:

1. **分割画面・フリーフォーム・Desktop ウィンドウイング（1 インスタンス参加）**:
   - `android:resizeableActivity` は API 24 以降デフォルト `true`。Android 12L（API 32）以降の大画面端末ではほぼ全アプリがマルチウィンドウ対象となり、さらに **Android 16（API 36）をターゲットとするアプリでは最小幅 `sw600dp` 以上の画面（タブレット・折りたたみ内画面・Desktop ウィンドウイング）で `resizeableActivity="false"`、`screenOrientation`、`minAspectRatio`/`maxAspectRatio` がシステムにより無視**される（一時的なオプトアウト `PROPERTY_COMPAT_ALLOW_RESTRICTED_RESIZABILITY` は暫定措置）。
   - 本アプリは既に `screenOrientation` 固定をしておらず、`configChanges` に `screenSize|smallestScreenSize|screenLayout|orientation|density` を含んでいるため、**リサイズ時に Flutter Engine / Activity が再生成されず PDF の閲覧位置や開いているタブが維持される**利点がある。
   - **注意点 1（Multi-Resume と自動保存）**: Android 10+ のマルチレジューム環境では、画面上に表示されている非フォーカスウィンドウも `RESUMED` 状態を保つ（アプリ切替しても即 `paused` にならない）。[app/lib/ui/app.dart](../../app/lib/ui/app.dart)（L183-208）の `WorkspaceAutosave` は 1 秒デバウンス保存＋`paused`/`detached` 時の即時 `flush()` を実装しており、非フォーカス表示中でも 1 秒後に保存されるため整合性は高い。ただし「操作直後にフォーカスを別アプリへ移し、そのままタスク終了される」ケースに備え、`inactive` / `hidden` 遷移時にも `flush()` する改善余地がある。
   - **注意点 2（全画面モードと Desktop ウィンドウイング）**: [MainActivity.kt](../../app/android/app/src/main/kotlin/jp/pdfnoapp/app/MainActivity.kt)（L28-41）は API 35+ で `WindowInsetsController.hide(statusBars | navigationBars)` を呼ぶ。分割画面やフリーフォーム／Desktop モードでは OS がシステムバー非表示を無視または制限する場合があり、また Desktop モードのキャプションバーとの干渉挙動は **実機 UNVERIFIED**。本アプリの [workspace_view.dart](../../app/lib/ui/workspace_view.dart)（L532-545）は全画面中に `fullscreen_exit` ボタンを `SafeArea` 内に常時出す設計なので閉じられなくなるリスクは低いが、実機確認が必要。
   - **注意点 3（Samsung DeX / 外部ディスプレイ）**: マウスホイール・右クリック・キーボードショートカット・DPI 変更（外部モニター接続時の `density` 変化）が絡む。`configChanges` に `density` があるためクラッシュしにくいが、DeX 実機での挙動は **UNVERIFIED**（RD-11）。

2. **多重インスタンス（本アプリのウィンドウを 2 つ以上同時起動）**:
   - **OS UI からの新規ウィンドウ起動（Android 15 / API 35+）**: マニフェストの `<application>` または `<activity>` に `<property android:name="android.window.PROPERTY_SUPPORTS_MULTI_INSTANCE_SYSTEM_UI" android:value="true" />` を宣言すると、Desktop ウィンドウイングのヘッダーやタスクバーに「新しいウィンドウ」メニューが表示される。
   - **LaunchMode と Intent フラグ**:
     - 多重インスタンスを許可する標準パターンは、`android:launchMode="singleInstancePerTask"`（API 32+）または `standard` に加え、`Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_MULTIPLE_TASK`（分割並置なら `| Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT`）を用いる方式、または文書ごとにタスクを分ける `android:documentLaunchMode="intoExisting"` / `"always"`。
     - 現行の `android:launchMode="singleTop"` + `android:taskAffinity=""` は単一インスタンス運用向けの Flutter テンプレート既定値であり、多重インスタンス化するには `launchMode` / `documentLaunchMode` の再設計と、複数 `MainActivity` 間で `FlutterEngineGroup` を共有するネイティブコード（`Application` サブクラスでの保持等）が必要になる。
   - **同一プロセス内の多重 `FlutterActivity` の制約**:
     - 別プロセス（`android:process` 分離）にしない限り、複数 `MainActivity` は同一 Linux プロセス内で複数 `FlutterEngine`（複数 Dart Isolate）を動かすことになる。結果として iOS の `FlutterEngineGroup` とまったく同じ **`pdfrx`/PDFium 競合（`pdfrx#722`）・Rust `STORE` シングルトン・`workspace.json` 競合** が発生する。
     - なお [FileAccessChannel.kt](../../app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt)（L41）は `io = Executors.newSingleThreadExecutor()` を `companion object`（プロセス共通）で直列化しており I/O 層は安全寄りだが、`descriptors` マップと `pendingPicker` は Activity インスタンス単位になっている。

---

## 4. (3) 同一 PDF を 2 ウィンドウで開くときの状態共有と保存競合

### 4.1 現行の「アプリ内マルチビュー（1 OS ウィンドウ内）」の仕組み

本アプリの現行実装は、**1 つの Dart Isolate（1 OS ウィンドウ）内**で次のように整合性を保っている:
- **セッション共有**: [app/lib/documents/workspace_documents.dart](../../app/lib/documents/workspace_documents.dart) と [app/lib/documents/document_opener.dart](../../app/lib/documents/document_opener.dart) が `documentKey` ごとにネイティブ読み取りハンドル（Android `/proc/self/fd/<fd>`、iOS security-scoped URL）を参照カウント共有する。
- **変更反映**: 上書き保存完了後、[workspace_view.dart](../../app/lib/ui/workspace_view.dart)（L343-374）の `_reloadAfterEdit` が `services.opener.refresh(key)` で新ハンドルへ差し替え、`_revisions[key] = Object()` を更新することで、同一 PDF を開いている全タブ・分割ペイン・フローティングが `ValueKey((active.id, revision))` で一斉に再読込される。
- **編集排他**: `WorkspacePage` 内の `_fileAction` フラグ（L101, L224）により、同一ウィンドウ内でページ整理・注釈・フォーム編集が同時に起動しない。
- **原本保護と SHA-256 照合**:
  - ページ整理（[page_edit_flow.dart](../../app/lib/editor/page_edit_flow.dart) L56-62, L150-157）、注釈（[annotation_flow.dart](../../app/lib/annotations/annotation_flow.dart) L66-72, L209-216）、フォーム（[form_flow.dart](../../app/lib/forms/form_flow.dart) L47-53, L137-144）のいずれも、編集開始時に原本を作業コピー `original.pdf` へ複製する。
  - 上書き保存時は `writeBackVerifiedPdf(..., expectedOriginal: source.path)` を呼び、ネイティブ層（Android [FileAccessChannel.kt](../../app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt) L338-382、iOS [AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift) L426-495）で **「書き戻し直前の原本の SHA-256 とサイズ」が「編集開始時の `expectedOriginal` の SHA-256 とサイズ」と一致するか照合**する。不一致なら `original_changed` エラーで中止する。

### 4.2 将来「2 つの OS ウィンドウ（別 Isolate / 別エンジン）」で同一 PDF を開くときの課題

Phase 3 で 2 つの OS ウィンドウ（Window A / Window B）を同時起動し、同じ PDF を開いた場合、以下の 5 つの競合ポイントが発生する。

| 対象 | 競合シナリオ | 現行コードでの挙動 | 必要な対策（Phase 3 前提） |
|---|---|---|---|
| **1. 原本への同時上書き保存（SHA-256 照合）** | Window A と Window B の両方が同じ原本を編集開始 → A が先に上書き保存 → 続いて B が上書き保存。 | **データ破壊は防げる**。A の保存で原本の SHA-256 が変わるため、B の書き戻しは `expectedOriginal` 不一致で **`original_changed` エラーとなり安全に中止**される（ロストアップデート防止）。 | B 側で `original_changed` を受けた際に「他ウィンドウまたは外部で原本が更新されました」と明示し、**「別名保存して退避」** へスムーズに誘導する UX。さらに編集開始前にプロセス横断ロック（[core/crates/pdfapp_core/src/session.rs](../../core/crates/pdfapp_core/src/session.rs) の `WriteGuard` 相当を FRB 経由で接続）を取れば、後発ウィンドウを閲覧専用にするか事前警告できる。 |
| **2. 保存後の他ウィンドウ再読込** | Window A が上書き保存に成功しても、Window B は別 Isolate で古い `DocumentOpener` ハンドルを掴んだまま。 | **Window B の表示が古いまま残る**。Android では古い `/proc/self/fd/<fd>` が旧 inode（または置換前データ）を参照し続ける恐れがあり、次に B が編集を始めると古い内容ベースになる。 | 書き戻し成功時にプロセス共通のイベントバス（ネイティブ Broadcast / Rust チャンネル / EventChannel）で `documentKey` の `revision` 更新を全ウィンドウへ通知し、各ウィンドウが `_reloadAfterEdit` 相当を実行する。 |
| **3. 書き戻しジャーナル・バックアップ領域の競合** | 2 ウィンドウがほぼ同時に同一 `documentKey` の `writeBack` / `recoverWriteBack` を実行。 | **同一プロセス内**なら Android `FileAccessChannel.io`（単一スレッド Executor）と iOS `FileAccessChannel.io`（直列 DispatchQueue）で直列化されるため同時衝突は避けられる。ただし**別プロセス構成**にした場合、`writeback-<sha256(key)>` の作成・削除が衝突し `needs_review` 誤判定が起き得る。 | 別プロセス化する場合は OS ファイルロック（`flock` / `NSFileCoordinator`）をジャーナル単位で必須化。同一プロセス＋単一エンジン（将来 Flutter Multi-View）なら直列化が自然に維持される。 |
| **4. iOS の `documentKey` 同一性** | Window A と Window B で、利用者が OS ピッカーから同じ外部 PDF を別々に選択。 | [AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift)（L251-255）はピッカー選択のたびに新しい `UUID()` で `ios-bookmark:<uuid>` を採番するため、**実体が同じファイルでも `documentKey` が一致しない**。その結果、`DocumentSession` 共有や `backupDirectory(key)` の同一性判定が効かなくなる（ただし原本の SHA-256 照合自体は実ファイルに対して効くため上書き破壊は防げる）。 | `NSURLFileResourceIdentifierKey`（inode 相当）や正規化パスで同一ファイル検出する補助キー設計を検討（iCloud Drive 等プロバイダごとの挙動は実機 **UNVERIFIED**）。 |
| **5. 共有永続ファイル・SQLite の競合** | Window A と B が `workspace.json`・`home_layout.json`・`*.directions.json`・`history.sqlite3` を同時に読み書き。 | - [workspace_store.dart](../../app/lib/workspace/workspace_store.dart)（L77）は単一ファイル `workspace.json` と固定一時名 `workspace.json.tmp` を使うため、2 ウィンドウが互いに上書きしタブ構成が消失・`rename` 競合する。<br>- [settings_store.dart](../../app/lib/home/settings_store.dart)（L193）も固定 `.tmp` 名で `rename` 競合リスクがある。<br>- [history_api.rs](../../app/rust/src/api/history_api.rs)（L23-27）は `history_open` ごとにグローバル `STORE` を差し替える。 | - ウィンドウ（シーン/タスク）ID ごとの `workspace-<windowId>.json` 分離（復元設計も複数ウィンドウ前提へ拡張）。<br>- 一時ファイル名に UUID/PID を付与（`.tmp-<uuid>`）。<br>- `history_open` を冪等化（既に同一パスで開いていれば再利用）。 |

**注目すべき既存資産**:
[core/crates/pdfapp_core/src/session.rs](../../core/crates/pdfapp_core/src/session.rs) には既に `SessionRegistry`・`DocumentSession`・`WriteGuard`（同時書き込み防止 `SessionError::WriteBusy` と `revision` 管理）が実装済みで単体テストも通っている（現状は Dart 側 UI と未接続）。将来 Phase 3 で複数ウィンドウを導入する際は、この Rust レジストリをプロセス共通の排他・世代管理の中枢として FRB 経由で接続する設計が自然である。

---

## 5. (4) 狭いウィンドウサイズ（Slide Over 320pt 等）での既存レスポンシブ UI の注意

iPadOS の Slide Over（幅 **320pt**）、Split View 1/3 分割（端末により **320〜375pt**）、Android の分割画面（横幅 **320〜360dp**、横向き上下分割では高さ **300〜400dp**）を想定し、本リポジトリの全主要画面をコード監査した結果は以下のとおり。

### 5.1 要修正・高リスク箇所（Phase 1 で対処すべき項目）

| 画面・ファイル | 該当箇所 | 320pt / 狭高ウィンドウでの問題点 | 推奨対処 |
|---|---|---|---|
| **PDF 結合順ダイアログ**<br>[page_edit_flow.dart](../../app/lib/editor/page_edit_flow.dart) | L284-286 | `SizedBox(width: 420, height: 280)` がハードコードされている。320pt 幅では `AlertDialog` の水平余白（既定 80pt）を引いた残り 240pt を超過し、クリップやレイアウト警告のリスクが高い。 | `width: math.min(420, MediaQuery.sizeOf(context).width * 0.8)`、`height: math.min(280, MediaQuery.sizeOf(context).height * 0.45)` のように動的クランプ（[library_page.dart](../../app/lib/library/library_page.dart) L588 と統一）。 |
| **トリミングダイアログ**<br>[page_edit_dialogs.dart](../../app/lib/editor/page_edit_dialogs.dart) | L232-234, L268-271 | `SizedBox(width: 460, height: MediaQuery.sizeOf(context).height * 0.48)` がハードコード。320pt 幅を超過するうえ、四隅ハンドルが `-18` オフセット・`Clip.none` 配置のためダイアログ枠外にはみ出しやすい。 | `width` を `MediaQuery.sizeOf(context).width * 0.8` 等でクランプし、ハンドル分（18px）の内側パディングを確保。 |
| **ホーム画面 AppBar**<br>[app.dart](../../app/lib/ui/app.dart) | L507-538 | `title: const Text('PDFのアプリ')` に `overflow` 指定がなく、`actions` に `IconButton` が 4 個（48×4 = 192pt）並ぶ。320pt 幅ではタイトル残り幅が約 110pt となり、文字拡大設定時に窮屈・切れやすい。 | タイトルに `overflow: TextOverflow.ellipsis` を付与し、狭幅（`< 360` 等）では結合/ライセンス等を `PopupMenuButton` に退避することを検討。 |
| **アプリ内フローティングウィンドウ**<br>[workspace_view.dart](../../app/lib/ui/workspace_view.dart) | L883-892（及び [workspace.dart](../../app/lib/workspace/workspace.dart) L432-433） | 既定サイズが `width: 360, height: 480`。`_floating` は `math.min(f.width, area.width)` でクリップするためオーバーフロー自体は起きないが、320pt 幅では画面幅いっぱいを占有し `maxX = 0` となってドラッグ移動できない。またリサイズハンドルがないため縮小もできない。 | 狭幅（例: `area.width < 420`）ではフローティング既定幅を `area.width * 0.85` 程度に収めるか、タイトルバーに「通常タブへ戻す」操作を用意し、最小化／復元しやすくする。 |

### 5.2 注意・改善推奨箇所（オーバーフローはしにくいが狭幅・狭高・文字拡大で要注意）

| 画面・ファイル | 該当箇所 | 現状評価と注意点 |
|---|---|---|
| **閲覧ツールバー**<br>[reader_toolbar.dart](../../app/lib/ui/reader_toolbar.dart) | L393-402, L546-586 | **良好**: 横スクロール `ListView` + `constraints.maxWidth < 400` でしおり 2 ボタンをメニュー格納済み。**注意**: 検索欄オープン時に縦約 96px を消費するため、Android 横向き上下分割＋ソフトキーボード時に PDF 表示域が極小化する（検索バーの 1 行化やキーボード表示中の自動調整を検討）。 |
| **ワークスペース分割**<br>[workspace_view.dart](../../app/lib/ui/workspace_view.dart) | L733-768, L789-826 | **概ね良好**: `_split` は `total < 8` ガードと最小幅 48pt クランプがありクラッシュしない。**注意**: 320pt を左右 2 分割すると 1 ペイン約 156pt になりタブバー（`InputChip` + `PopupMenuButton`）が非常に窮屈。狭幅時は上下分割が実用的（自動切替までは不要だが、最小幅テストでオーバーフロー 0 を確認する）。 |
| **ページ整理**<br>[page_organizer.dart](../../app/lib/editor/page_organizer.dart) | L267-382, L400-437 | **概ね良好**: ツールバーは `Wrap` で横溢れなし、ヘッダタイトルも `Expanded` + `ellipsis`。**注意**: 320pt 幅では `Wrap` が 2 行になり、リスト行は `Checkbox` + `72px` サムネイル + `drag_handle` を除くと本文幅が約 100pt まで縮む。文字拡大時の崩れを Widget テストで確認すべき。 |
| **注釈画面**<br>[annotations_page.dart](../../app/lib/annotations/annotations_page.dart) | L1030-1148 | **注意**: ツールバーの `Wrap` に IconButton 等が 11〜12 個並ぶため、320pt 幅では 2〜3 行に折り返し、狭高の分割画面では描画キャンバスが大きく圧迫される。横スクロール `SingleChildScrollView(scrollDirection: Axis.horizontal)` への変更が狭幅・狭高両面で有効。 |
| **フォーム入力画面**<br>[forms_page.dart](../../app/lib/forms/forms_page.dart) | L724-748, L930-944 | **注意**: `_inputSheet` ヘッダ `Row` に `Expanded(field.name)` + `TextButton` 3 個（「前へ」「次へ」「完了」）。320pt 幅＋左右パディング 32pt で `field.name` の領域が ~90pt 程度になる。文字拡大時にボタンが詰まる場合はアイコン化またはコンパクト余白を検討。 |
| **履歴カレンダー**<br>[history_page.dart](../../app/lib/history/history_page.dart) | L472-538 | **注意**: 7 列均等 `Expanded` で 320pt 時は 1 列約 43pt、セル高さ固定 `48`（L526）。通常フォントでは収まるが、OS 文字サイズ拡大（`textScaler` 1.3x〜1.5x）＋件数 `Badge` 表示時に縦 48px を超過してオーバーフローするリスクがある（`ConstrainedBox(minHeight: 48)` へ変更すると安全）。 |
| **iOS 共有シートのポップオーバー座標**<br>[reader_toolbar.dart](../../app/lib/ui/reader_toolbar.dart) | L182-192 | `localToGlobal(Offset.zero)` を `Printing.sharePdf(bounds: ...)` に渡している。iPad の Slide Over / Stage Manager / Split View でポップオーバーが正しいアンカー位置に出るか（画面外クリップや例外が起きないか）は **実機 UNVERIFIED**（RD-11 / RD-20 で確認）。 |

---

## 6. (5) 段階分け・実装方針・工数感・テスト方法

### 6.1 段階分けと実装方針

#### Phase 1: 最小限の対応（1 ウィンドウの分割・サイズ変更への完全追従）— **推奨・今すぐ着手**
- **ゴール**: iPadOS（Split View / Slide Over 320pt / Stage Manager リサイズ）および Android（分割画面 / フリーフォーム / Desktop モード / 折りたたみ開閉）において、本アプリの 1 ウィンドウが他アプリと並んで任意のサイズ・縦横比でクラッシュやレイアウト崩れなく使えること。
- **実装方針**:
  1. §5.1 の狭幅 UI 問題（結合ダイアログ・トリミングダイアログ・ホーム AppBar・フローティング・カレンダー固定高さ・注釈ツールバー）を修正。
  2. `AndroidManifest.xml` に `android:resizeableActivity="true"` を明示。iOS `Info.plist` は現行の `UIScene`（`UIApplicationSupportsMultipleScenes = false`、`UIRequiresFullScreen` 未設定）を維持。
  3. 狭幅・狭高・動的リサイズの Widget テストを追加して CI で常時回帰検知。
  4. `WorkspaceAutosave` を `AppLifecycleState.hidden` / `inactive` 時にも安全にフラッシュできるよう見直し（Android Multi-Resume / iPad マルチタスク切替時の保護強化）。
- **工数感**: **1〜2 日**（PR 1〜2 本）。アーキテクチャ変更なし、リスク極小。

#### Phase 2: 準マルチウィンドウ／大画面・Desktop モード連携強化 — **M3 後半〜M4**
- **ゴール**: 分割画面で他アプリ（ファイラー・メール・メモ等）と並べて使う際の生産性を高める。
- **実装方針**:
  1. **他アプリからの「共有/開く」受信**（[FEATURES.md](../FEATURES.md) 既存未着手項目）: Android `ACTION_VIEW` / `ACTION_SEND`（`application/pdf`）、iOS `SceneDelegate.scene(_:openURLContexts:)` からの受信を実装し、開いているワークスペースへタブ追加（単一ウィンドウのまま動作）。
  2. **ドラッグ＆ドロップ**（任意・優先度中）: Android `DropHelper` / iOS `UIDropInteraction` で分割画面の他アプリ（Files / Google Drive 等）から PDF をドロップして開く。
  3. **キーボード・ポインタ操作と Android 16 対応**: トラックパッド/マウスでのピンチ・スクロール、Android `targetSdk 36` 引き上げ時の挙動確認、`UISceneSizeRestrictions` による iPadOS 最小ウィンドウ幅設定の検討。
- **工数感**: **3〜5 日**（機能ごとに独立 PR）。

#### Phase 3: 完全対応（同一アプリの複数 OS ウィンドウ同時表示）— **M5 以降／上流対応待ち**
- **ゴール**: iPadOS Stage Manager / Split View や Android Desktop ウィンドウイング・DeX で、本アプリ自身を 2 ウィンドウ以上同時に並べて別々の（または同じ）PDF を閲覧・編集できること。
- **前提条件（解除されるまで着手しない）**:
  1. **PDFium 安全性の解消**: Flutter のモバイル向け単一エンジン Multi-View API が安定提供されるか、あるいは `pdfrx` がプロセス横断の PDFium ゲート（`espresso3389/pdfrx#722`）をモバイル含めて正式サポートし、実機ストレス検証を通過すること（ADR-0003 の改定 ADR が必要）。
  2. **共有状態・保存競合基盤の整備**:
     - `workspace-<windowId>.json` のウィンドウ別永続化と復元 UI。
     - `JsonSettingsStore` の一時ファイル名衝突回避（UUID 化）と設定変更のウィンドウ間同期。
     - `history_api.rs` の `history_open` 冪等化。
     - Rust `pdfapp_core::session::SessionRegistry` / `WriteGuard` の FRB 接続、または「原本更新イベントのウィンドウ間ブロードキャスト＋他ウィンドウ自動再読込＋`original_changed` 時の別名保存誘導 UI」。
     - iOS `FileAccessChannel` のシーン別プレゼンタ対応・`documentKey` 同一性検討、Android `MainActivity` の `singleInstancePerTask` + `PROPERTY_SUPPORTS_MULTI_INSTANCE_SYSTEM_UI` + `FlutterEngineGroup` 統合。
- **工数感**: **2〜4 週間**（ネイティブ両 OS 改修＋状態同期＋排他/再読込設計＋実機集中検証。上流待ち期間を除く）。

---

### 6.2 テスト方法（CI で確認できること vs 実機が必要なこと）

[ADR-0007](../adr/0007-test-environment.md) に従い、ローカル（RAM 8GB）では `dart format` / `dart analyze` / Rust テストまでとし、Flutter テストとエミュレータ/シミュレータは CI で実行する。シミュレータ/エミュレータの結果は「実機検証済み」としない。

| 検証レイヤー | 実行環境 | 確認できること | 制約・確認できないこと |
|---|---|---|---|
| **1. Flutter Widget テスト** | CI `analyze-test`（`ubuntu-latest`） | - `tester.view.physicalSize` / `devicePixelRatio` を `320×568`（Slide Over 320pt）、`360×400`（横向き分割の狭高）、`768×1024`、`1180×820` に設定したレイアウト検証（overflow 0 件）。<br>- 表示中の動的リサイズ（例: `1024×768` → `320×768` → `1024×768`）で状態・選択・フローティング座標が壊れないこと。<br>- `MediaQuery` の `textScaler` 拡大（1.3x 等）と狭幅の組合せ。<br>- 結合・トリミングダイアログ、ツールバー、カレンダーの狭幅描画。 | OS ウィンドウマネージャ（Stage Manager / Split View / Desktop モード）の実際のインセット・キャプションバー・ネイティブピッカー／共有シートのポップオーバー挙動。 |
| **2. Android エミュレータ統合テスト** | CI `android-integration`（API 34 `phone` / `Nexus 7`） | - `adb shell wm size` / `wm density` による実行中の動的解像度・DPI 変更（テスト後に必ず `wm size reset` / `wm density reset`）。<br>- `configChanges` が効いて Activity が再生成されず PDF ページ位置・ワークスペースが維持されること。<br>- `adb shell settings put global enable_freeform_support 1` + `am start --windowingMode 5` によるフリーフォーム起動（※API 34 `google_apis` エミュレータでの安定動作は事前確認が必要・**UNVERIFIED**）。 | Samsung DeX・メーカー独自マルチウィンドウ UI・Android 15/16 Desktop ウィンドウイング実機挙動・物理キーボード/マウス連携・実クラウドプロバイダ（SAF）復帰。 |
| **3. iOS シミュレータ統合テスト** | CI `ios-integration`（`iPhone` / `iPad`） | - iPhone / iPad それぞれの画面サイズ・縦横での起動・閲覧・編集統合テスト。<br>- `UIScene`（`FlutterSceneDelegate` / `FlutterImplicitEngineDelegate`）構成での正常起動と XCTest。 | ヘッドレス CI の `simctl` には Split View / Slide Over / Stage Manager のウィンドウリサイズを直接駆動する CLI がなく、マルチウィンドウ操作の自動テストは困難（XCUITest による SpringBoard 操作は不安定かつ未検証・**UNVERIFIED**）。 |
| **4. 実機テスト（手動）** | iPad 実機 / Android タブレット・折りたたみ実機（RD-11） | - **iPad**: Split View（1/3・1/2・2/3）、Slide Over（320pt）、Stage Manager 自由リサイズ、外部ディスプレイ、iPadOS 26 ウィンドウモード、共有シート・`UIDocumentPickerViewController`・印刷ダイアログのポップオーバー位置、Apple Pencil / 外付けキーボード併用。<br>- **Android**: タブレット分割画面・フリーフォーム・Desktop ウィンドウイング・Samsung DeX、折りたたみ端末の開閉リサイズ、Multi-Resume 時の他アプリ併用、SAF ピッカーからの復帰、全画面トグルとシステムバーの整合。 | 継続的回帰テストには不向きなため、Phase 1 完了時・リリース前（R1 前）に RD-11 として計画実施する。 |

---

## 7. 未検証事項（UNVERIFIED）一覧

1. **`pdfrx 3.5.0` の複数 `FlutterEngine` 同時実行時の安全性（iOS/Android）**: `espresso3389/pdfrx#722` で議論されているプロセス横断 PDFium ゲートが、本アプリ使用バージョン `pdfrx 3.5.0` のモバイル実機で 2 エンジン同時描画・片側破棄に耐えるかは **UNVERIFIED**。
2. **Flutter のモバイル向け単一エンジン Multi-View API の将来提供時期**: 3.50 時点ではデスクトップ向け実験段階であり、iOS/Android（`UIWindowScene` / 複数 `Activity`）対応の正式スケジュールは **UNVERIFIED**。
3. **`printing 5.15.1` の iPadOS マルチタスク／複数シーン挙動**: Slide Over / Stage Manager 狭幅時および複数シーン時の `UIActivityViewController` / `UIPrintInteractionController` のポップオーバーアンカー位置・表示可否は実機 **UNVERIFIED**。
4. **Android 15/16 Desktop ウィンドウイング・Samsung DeX での全画面モード（`WindowInsetsController`）挙動**: `MainActivity.kt` の `setImmersive` がキャプションバーやシステムバーとどう相互作用するかは実機 **UNVERIFIED**。
5. **CI Android API 34 エミュレータでの `adb shell am start --windowingMode 5` および `wm size` 動的変更の安定性**: GitHub Actions の `reactivecircus/android-emulator-runner` 環境でフレークせず通るかは **UNVERIFIED**。
6. **iOS `NSURLFileResourceIdentifierKey` によるクラウドプロバイダ上の同一ファイル判定**: Phase 3 で iOS の `documentKey` 同一性を解決する際に iCloud Drive / OneDrive / Google Drive 間で一貫した識別子が取れるかは実機 **UNVERIFIED**。

---

## 8. 一次情報・出典一覧（確認日: 2026-12-11）

- **Flutter 公式**:
  - UIScene 移行ガイド: https://docs.flutter.dev/to/uiscene-migration （関連: https://docs.flutter.dev/reference/ios-updates ）
  - Multiple Flutters（`FlutterEngineGroup`）: https://docs.flutter.dev/add-to-app/multiple-flutters
  - Issue #30701（Support multiple windows for desktop shells）: https://github.com/flutter/flutter/issues/30701
  - Issue #48838（Support multiple windows on iPad/iPhone Duo）: https://github.com/flutter/flutter/issues/48838
  - Issue #142845（Multi View for Windows/macOS）: https://github.com/flutter/flutter/issues/142845
  - Issue #170178（`[UIScene]` Migrate to scene APIs in flutter/engine）: https://github.com/flutter/flutter/issues/170178
- **Apple 公式**:
  - `UIApplicationSupportsMultipleScenes`: https://developer.apple.com/documentation/bundleresources/information-property-list/uiapplicationscenemanifest/uiapplicationsupportsmultiplescenes
  - TN3192（Migrating your app from the deprecated `UIRequiresFullScreen` key）: https://developer.apple.com/documentation/technotes/tn3192
  - `UISceneSizeRestrictions`: https://developer.apple.com/documentation/uikit/uiscenesizerestrictions
- **Android 公式**:
  - マルチウィンドウモードのサポート（Views）: https://developer.android.com/develop/ui/views/layout/support-multi-window-mode
  - マルチウィンドウモードのサポート（Compose）: https://developer.android.com/develop/ui/compose/layouts/adaptive/multi-window-mode
  - Large screens multi-window & multi-resume: https://developer.android.com/guide/topics/large-screens/multi-window-support
  - Desktop windowing: https://developer.android.com/develop/ui/compose/layouts/adaptive/desktop-windowing
  - Android 16 Behavior Changes（大画面適応要件）: https://developer.android.com/about/versions/16/behavior-changes-16
- **依存 OSS 一次情報**:
  - `pdfrx` Issue #722（Process-wide PDFium gate for multiple Flutter engines）: https://github.com/espresso3389/pdfrx/issues/722
