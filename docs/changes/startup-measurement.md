# 実機の起動性能計測

[Issue #174](https://github.com/yukinuma-cpu/pdf-no-app/issues/174) の起動計測。D-019 の条件 (5)(6) に沿って、通常のアプリ入口 `lib/main.dart` を使い、コールドとウォームを各 5 回測る。

| OS | コールド | ウォーム | ビルド条件 |
| --- | --- | --- | --- |
| Android | アプリのプロセスを停止してから起動する（`StartupMode.COLD`）。 | プロセスを保持し、Activity を作り直す（`StartupMode.WARM`）。 | Release の設定を継承した `benchmark`。Dart は release AOT。debug 署名、`debuggable=false`、シェルからプロファイル可能。ABI は `arm64-v8a`、`x86_64`。 |
| iOS | アプリを終了してから起動し、初回フレームと応答可能になるまでを `XCTApplicationLaunchMetric(waitUntilResponsive: true)` で測る。 | ホームボタンでバックグラウンドへ移し、`activate()` による前面復帰を `XCTClockMetric` で測る。 | `RunnerStartup` スキームの Profile。Dart は AOT。Test Lab で再署名できるようアドホック署名でパッケージ化する。 |

Android の ART はインストール後の状態を使う。iOS のウォームは XCUITest の前面化操作の所要時間を含む。端末の再起動やアプリデータ初期化はサンプルごとには行わない。

## 実行

- GitHub Actions の `firebase-test-lab` で `startup` を有効にするか、`testlab/startup-*` ブランチを push する。既定は無効。手動実行では `platform` で対象 OS を選べる。`startup` が有効な実行は起動計測を優先する。
- `pdf-app-testing` の Spark 実機枠を使う。両 OS での実行には Android スマホ・タブレットと iPhone の計 3 枠が必要。実行前に残り枠を確認し、枠が足りなければ対象 OS を絞るか翌日に回す。自動再試行は無効。 [Firebase Test Lab の実行手順と無料枠](../FIREBASE_TEST_LAB.md)

## 結果

ジョブサマリーと各端末のログ artifact 内の `startup.json` に、`cold`、`warm` ごとの `runs_ms`（計測順）と `median_ms`（中央値）が入る。5 件未満の計測は集計エラーになる。比較には同じ端末モデル・OS・ビルド条件を使う。

- Android の主指標 `timeToInitialDisplayMs` は起動要求から最初のフレームまで。アプリから完全描画が報告された場合は `timeToFullDisplayMs` も載る。追加のフレーム時間は同じ artifact の `*-benchmarkData.json` に入る。 [Android StartupTimingMetric](https://developer.android.com/topic/performance/benchmarking/macrobenchmark-metrics)
- iOS は Test Lab の `.xcresult` に記録された秒単位の XCTest 計測値をミリ秒に換算する。Android と iOS では計測区間が異なる。 [XCTApplicationLaunchMetric](https://developer.apple.com/documentation/xctest/xctapplicationlaunchmetric)

## Test Lab 初回実行の調査と修正

[run 48969064966（testlab/startup-r1）](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48969064966) の Android は `:in_app_purchase_android:lintVitalAnalyzeBenchmark` が JDK 17 でクラッシュした。同種のクラッシュを回避したリリース点検の JDK 21 を、`STARTUP=true` の APK ビルドに適用する。受入・perf は JDK 17 で実行する。 [リリース点検ワークフロー](https://github.com/yukinuma-cpu/pdf-no-app/blob/ci/release-audit-r1/.github/workflows/release-audit.yml)

### iOS の要件と失敗時の実データ

- Firebase は XCUITest をサポートする。Generic iOS Device 向けに `build-for-testing` し、`Build/Products` を基準に単一の `.xctestrun` と参照先のビルド成果物を ZIP に入れる。対象アプリと UI テストランナーの両方を署名・検証する。Test Lab はアップロードされたアプリを再署名する。 [Firebase Run an XCTest、Step 2〜4](https://firebase.google.com/docs/test-lab/ios/run-xctest) · [Testing API の IosXcTest](https://firebase.google.com/docs/test-lab/reference/testing/rest/v1/projects.testMatrices#IosXcTest)
- Apple の `man xcodebuild.xctestrun` では、UI テストの `UITargetAppPath` はテスト対象、`TestHostPath` は UI テストランナーを指す。`__TESTROOT__` は plist のあるディレクトリ、`__TESTHOST__` は展開後の `TestHostPath`。テストプランなしのスキームは FormatVersion 1 を生成する。 [Apple の XCTest 資料](https://devstreaming-cdn.apple.com/videos/wwdc/2019/413kpguqjv5fqp9/413/413_testing_in_xcode.pdf#page=116) · [Apple のマニュアルのミラー](https://man.freebsd.org/cgi/man.cgi?manpath=macOS+26.7&query=xcodebuild.xctestrun&sektion=5) · [Xcode 11 Release Notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-11-release-notes)
- 失敗時の [testlab-ios-tests artifact](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48969064966/artifacts/16615545090) を展開し、ルートの `RunnerStartup_iphoneos26.5-arm64.xctestrun` を確認した。FormatVersion は 1、`RunnerUITests.IsUITestBundle` と `IsXCTRunnerHostedTestBundle` は true、`UseDestinationArtifacts` は未指定。下記の 3 つを `DependentProductPaths` も参照しており、ZIP 内に各バンドルの `Info.plist` と実行ファイルがあった。

| キー | 実ファイルの値 |
| --- | --- |
| `UITargetAppPath` | `__TESTROOT__/Profile-iphoneos/Runner.app` |
| `TestHostPath` | `__TESTROOT__/Profile-iphoneos/RunnerUITests-Runner.app` |
| `TestBundlePath` | `__TESTHOST__/PlugIns/RunnerUITests.xctest` |

- 失敗時に `codesign --verify --deep` が成功したのは UI テストランナー。対象の `Runner.app` にも署名データが入っていた。対象アプリの署名検証結果は当時のログにない。Test Lab は iPhone SE 3／iOS 26.3 でインフラエラーを 3 回報告し、`assetIssue` の詳細は汎用メッセージのみだった。`invalidMatrixDetails` と `toolLogs` は null で、どのアセットを拒否したかは特定できていない。
- 失敗した ZIP の `Runner.app` と UI テストランナーはともに `DTXcode=2660`。対象アプリの `DTSDKName` は `iphoneos26.5`、生成済み UI テストランナーは `iphoneos26.4.internal` だった。[成功した受入実行](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48604186789) でも iPhone SE 3／iOS 26.3 と iPhoneOS 26.5 SDK を使っていたため、SDK 名と端末 OS だけでは失敗を説明できない。Firebase はビルド用 Xcode と Test Lab の既定 Xcode の不一致で失敗しうると明記している。 [Firebase CLI 手順](https://firebase.google.com/docs/test-lab/ios/command-line) · [gcloud の --xcode-version](https://docs.cloud.google.com/sdk/gcloud/reference/firebase/test/ios/run)

### 起動計測で適用する変更

起動計測のビルドと Test Lab を、双方の公式資料で提供を確認した Xcode 26.2 にそろえる。Test Lab の端末選択時に `ios versions list` の `supportedXcodeVersionIds` を使い、その Xcode で実行可能な iOS の組み合わせを選ぶ。これで UI テストランナーを生成した Xcode と実行側の版が違う可能性を排除する。 [Firebase の Xcode 26.2 提供告知](https://firebase.google.com/support/releases#june_10_2026) · [GitHub macOS 26 arm64 runner の Xcode 一覧](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md#xcode) · [Testing API の iOS カタログ](https://firebase.google.com/docs/test-lab/reference/testing/rest/v1/testEnvironmentCatalog#IosVersion)

起動計測の ZIP は、実機向け `.xctestrun` の参照を検査してから、参照されたアプリとテストランナーを元の相対パスで収録する。アプリとテストランナーそれぞれに `codesign --verify --deep` を適用する。失敗時の実物の plist とパスを使い、両アプリが収録対象になること、対象アプリを外すとパッケージ処理が失敗することを確認した。Windows 上の検証では `codesign` と `zip` の呼び出しをモックした。実際の署名検証、修正後の Test Lab での起動、コールド・ウォーム各 5 件の取得は CI で確認する。

## OSS_RESEARCH への反映

| 依存 | 用途 | ライセンス原文 |
| --- | --- | --- |
| `androidx.benchmark:benchmark-macro-junit4:1.4.1` | Macrobenchmark の計測ルール | [AndroidX LICENSE.txt](https://android.googlesource.com/platform/frameworks/support/+/refs/heads/androidx-main/LICENSE.txt)（Apache-2.0） |
| `androidx.test.ext:junit:1.3.0`、`androidx.test:runner:1.7.0` | 計測 APK の JUnit 実行 | [AndroidX Test LICENSE](https://github.com/android/android-test/blob/main/LICENSE)（Apache-2.0） |

これらの直接依存とその推移的依存は `:macrobenchmark` のテスト APK に閉じる。ストア配布物の NOTICE・アプリ内ライセンス表示への追加は不要。外部ソースの取り込みはない。推移的依存の実解決とライセンスの照合は CI を実行できる環境で確認する。
