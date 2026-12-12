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

## OSS_RESEARCH への反映

| 依存 | 用途 | ライセンス原文 |
| --- | --- | --- |
| `androidx.benchmark:benchmark-macro-junit4:1.4.1` | Macrobenchmark の計測ルール | [AndroidX LICENSE.txt](https://android.googlesource.com/platform/frameworks/support/+/refs/heads/androidx-main/LICENSE.txt)（Apache-2.0） |
| `androidx.test.ext:junit:1.3.0`、`androidx.test:runner:1.7.0` | 計測 APK の JUnit 実行 | [AndroidX Test LICENSE](https://github.com/android/android-test/blob/main/LICENSE)（Apache-2.0） |

これらの直接依存とその推移的依存は `:macrobenchmark` のテスト APK に閉じる。ストア配布物の NOTICE・アプリ内ライセンス表示への追加は不要。外部ソースの取り込みはない。推移的依存の実解決とライセンスの照合は CI を実行できる環境で確認する。
