# Android 実機の起動性能計測

[Issue #174](https://github.com/yukinuma-cpu/pdf-no-app/issues/174) の起動計測。D-019 の条件 (5)(6) に沿って、通常のアプリ入口 `lib/main.dart` を使い、コールドとウォームを各 5 回測る。

| OS | コールド | ウォーム | ビルド条件 |
| --- | --- | --- | --- |
| Android | アプリのプロセスを停止してから起動する（`StartupMode.COLD`）。 | プロセスを保持し、Activity を作り直す（`StartupMode.WARM`）。 | Release の設定を継承した `benchmark`。Dart は release AOT。debug 署名、`debuggable=false`、シェルからプロファイル可能。ABI は `arm64-v8a`、`x86_64`。 |

Android の ART はインストール後の状態を使う。端末の再起動やアプリデータ初期化はサンプルごとには行わない。

## 実行

- GitHub Actions の `firebase-test-lab` で `startup` を有効にするか、`testlab/startup-*` ブランチを push する。既定は無効。起動計測は `platform` にかかわらず Android のスマホとタブレットで実行する。iOS の起動計測は [Issue #191](https://github.com/yukinuma-cpu/pdf-no-app/issues/191) で扱う。
- `pdf-app-testing` の Spark 実機枠を使う。Android のスマホ・タブレットで計 2 枠を使う。実行前に残り枠を確認し、枠が足りなければ翌日に回す。自動再試行は無効。 [Firebase Test Lab の実行手順と無料枠](../FIREBASE_TEST_LAB.md)

## 結果

ジョブサマリーと各端末のログ artifact 内の `startup.json` に、`cold`、`warm` ごとの `runs_ms`（計測順）と `median_ms`（中央値）が入る。5 件未満の計測は集計エラーになる。比較には同じ端末モデル・OS・ビルド条件を使う。

- Android の主指標 `timeToInitialDisplayMs` は起動要求から最初のフレームまで。アプリから完全描画が報告された場合は `timeToFullDisplayMs` も載る。追加のフレーム時間は同じ artifact の `*-benchmarkData.json` に入る。 [Android StartupTimingMetric](https://developer.android.com/topic/performance/benchmarking/macrobenchmark-metrics)

## Test Lab 初回実行の調査と修正

[run 48969064966（testlab/startup-r1）](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48969064966) の Android は `:in_app_purchase_android:lintVitalAnalyzeBenchmark` が JDK 17 でクラッシュした。同種のクラッシュを回避したリリース点検の JDK 21 を、`STARTUP=true` の APK ビルドに適用する。受入・perf は JDK 17 で実行する。 [リリース点検ワークフロー](https://github.com/yukinuma-cpu/pdf-no-app/blob/ci/release-audit-r1/.github/workflows/release-audit.yml)

`debuggable=false` は Android SDK の `apkanalyzer` で確認する。SDK 内に `apkanalyzer` がなければ `aapt2` でマニフェストを検査し、どちらのツールもなければ検証を失敗させる。

## OSS_RESEARCH への反映

| 依存 | 用途 | ライセンス原文 |
| --- | --- | --- |
| `androidx.benchmark:benchmark-macro-junit4:1.4.1` | Macrobenchmark の計測ルール | [AndroidX LICENSE.txt](https://android.googlesource.com/platform/frameworks/support/+/refs/heads/androidx-main/LICENSE.txt)（Apache-2.0） |
| `androidx.test.ext:junit:1.3.0`、`androidx.test:runner:1.7.0` | 計測 APK の JUnit 実行 | [AndroidX Test LICENSE](https://github.com/android/android-test/blob/main/LICENSE)（Apache-2.0） |

これらの直接依存とその推移的依存は `:macrobenchmark` のテスト APK に閉じる。ストア配布物の NOTICE・アプリ内ライセンス表示への追加は不要。外部ソースの取り込みはない。推移的依存の実解決とライセンスの照合は CI を実行できる環境で確認する。
