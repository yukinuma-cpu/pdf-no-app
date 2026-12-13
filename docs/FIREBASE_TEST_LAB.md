# Firebase Test Lab

Android の実機・仮想端末と iPhone の実機を Firebase Test Lab でテストする。通常の変更は `flutter.yml` のエミュレータ・シミュレータで確認し、Test Lab は主要機能の完成時と受入時に使う。iPad は BrowserStack（[DELEGATION.md](DELEGATION.md)）。

## 前提（オーナー設定済み 2026-12-10）

- GCP / Firebase プロジェクト: `pdf-app-testing`（**Spark プラン。課金を有効にしない**）
- 認証: Workload Identity Federation（プール `github-actions`、プロバイダ `github`、リポジトリを CEL で制限）。鍵ファイルは発行しない。
- サービスアカウント: `github-test-lab@pdf-app-testing.iam.gserviceaccount.com`
- これらの ID は秘密情報ではないため workflow に直接書く。Secrets は不要。

## 実行

- GitHub Actions の `firebase-test-lab` で **Run workflow** を選ぶ（既定ブランチ `develop` の定義を使用。D-020）。Android と iOS の実機で結合テストを流す場合は `test_type=instrumentation`、`platform=both`、`form=PHYSICAL` を指定し、`ios_entry` は既定の `integration_test/all_test.dart` を使う。片方だけなら `platform=android` または `platform=ios` を選ぶ。
- Android はアプリ APK とテスト APK を Actions 上でビルドし、`all_test.dart` を instrumentation で実行する。指定の `form`（`PHYSICAL` / `VIRTUAL`）で API 30 以上をサポートするスマホ・タブレットを一覧から各 1 台選ぶ。既定の `test_type=robo` はアプリ APK の自動探索を行う。
- iOS は `ios_entry` を XCTest に組み込み、iPhone 実機 1 台で実行する。`form=VIRTUAL` は Android に適用される。
- `testlab/**` への push でも起動する。push 時は Android が Robo（`testlab/instr-*` は instrumentation）、iOS が `all_test.dart`。`testlab/android-*` は Android のみ、`testlab/ios-*` は iOS のみを実行する。
- 所要時間の目安は、ビルドと端末の待ち時間を含めて数十分（キャッシュ状況と端末の空きにより変動）。端末上のタイムアウトは Android instrumentation が 15 分、Robo が 3 分、iOS XCTest が 10 分。
- 結果はジョブサマリーと artifact（`run.log`・`result.json`・端末一覧）。Android instrumentation が失敗すると Cloud Storage の端末ログを取得し、インストール失敗・runner・クラッシュに関する行をジョブサマリーと `android-diagnostics.txt` に出す。ログが取得できない場合もサマリーに表示する。

### Android instrumentation のビルドと起動

- CI では `flutter build apk --debug --config-only` で Gradle 用の設定を生成する。`app/android` で `./gradlew app:assembleAndroidTest`、次に `./gradlew app:assembleDebug -Ptarget="$PWD/../integration_test/all_test.dart"` を実行する。[Flutter integration_test の手順](https://github.com/flutter/flutter/tree/stable/packages/integration_test#firebase-test-lab)
- `AndroidJUnitRunner` が `MainActivityTest` の `FlutterTestRunner` を実行する。AndroidX Test は runner 1.3.0、rules 1.2.0、Espresso 3.3.0 を使用する。切り分けの間は instrumentation の Orchestrator、パフォーマンス計測、動画収録を無効にする。[gcloud のオプション](https://docs.cloud.google.com/sdk/gcloud/reference/firebase/test/android/run)

## 無料枠

- Spark の上限はプロジェクト全体で 1 日に実機 5 回・仮想端末 10 回。`platform=both` の実機実行は Android 2 台と iPhone 1 台で計 3 回分を消費する。Android を `VIRTUAL` にすると仮想端末 2 回分と iPhone 実機 1 回分を消費する。[Firebase Test Lab の使用量と割り当て](https://firebase.google.com/docs/test-lab/usage-quotas-pricing)
- 再実行の前に残り枠を確認する。上限に達したときは Spark プランを維持し、翌日に回す。

## 実行記録

- T1（iPhone SE 3、iOS 26.3、ja_JP）では注釈の保存・再オープンが成功した。app-local ファイルは削除後の再オープンが `permission_lost` になり、ビューアー検索は 0 件のままタイムアウトした。Android instrumentation は報告上 3 回ともインフラエラーで、提供されたジョブログが空のため起動失敗の原因は未特定。修正後の実機再検証は未実施。

- 2026-12-10 初回（run 48345875932, `testlab/first-run`）: WIF 認証成功、Spark のまま実行。Robo テスト 3 分で 2 台とも Passed。
  - スマホ: `yogi`（API 37、実機、ja_JP 縦）
  - タブレット: `tangorpro`（Pixel Tablet、API 36、実機、ja_JP 縦）

- 2026-12-10 iOS（run 48364812243, `testlab/ios-first`）: iPhone SE 3（iOS 26.3、実機）で XCTest（`integration_test/simple_test.dart`: FFI 往復・8MB 転送・安全保存）が Passed。
  - 経緯: 署名なし（`CODE_SIGNING_ALLOWED=NO`）では Test Lab が "Failed to sign the iOS application or test bundle" で失敗。Apple の証明書を使わないアドホック署名（`CODE_SIGN_IDENTITY=-`）で通った。**Apple Developer Program は Test Lab の iOS 実機テストには不要**。
  - `app/ios/RunnerTests/RunnerTests.swift` が `FLTIntegrationTestRunner` で Dart の integration_test を XCTest として実行する。

- 2026-12-11 結合テスト（T1）初回（run 48599077301, `testlab/instr-annotations`）: iOS で 2 件失敗、Android は "Infrastructure error" で未実行。
  - iOS 実機ではアプリのパスが `/private/var/...` になり、削除済みの app-local ファイルを `permission_lost` と誤判定していた（シミュレータでは出ない実バグ）。親ディレクトリまで realpath で解決するよう修正。
  - 検索テストは入力が欄に届いたことを確認してから結果を待つ形に変更。
  - Android は APK の作り方を Flutter 公式手順に揃え、Orchestrator・性能計測・動画を無効化。
- 2026-12-11 再実行（run 48604186789）: **3 台とも Passed**。Android `yogi`（API 37）13 件・`tangorpro`（API 36）13 件、iPhone SE 3（iOS 26.3）の XCTest 1 件（all_test.dart 全体）。注釈 4 種の保存・再読込を実機で確認。

- [PR #79](https://github.com/yukinuma-cpu/pdf-no-app/pull/79) で iPhone 実機のテスト入力が欄に届かない場合の対策を統合した。正しいパスワードと誤ったパスワードの手入力は [RD-29](REAL_DEVICE_CHECKLIST.md#rd-29-iphone-のパスワード手入力) と [#141](https://github.com/yukinuma-cpu/pdf-no-app/issues/141) を参照。

## iOS の制約

- Test Lab の iOS 端末は 2026-12 時点で iPhone 16 Pro（iOS 18.3）と iPhone SE 3（iOS 18.4 / 26.3）のみ。**iPad はない**ため、iPad の実機確認は BrowserStack で行う。
- ストア配布用の署名は別途オーナーの Apple Developer Program 登録が必要（R1 で判断）。

## 注意

- gcloud の出力によると Firebase Test Lab は非推奨で、**2027-09-30 に完全終了**する。後継は Google Cloud の Developer Device Platform。ストア公開（M6）までは Test Lab を使い、移行は終了前に別タスクで行う（移行先の無料枠は未確認）。

## 実機性能計測

対象は [#174](https://github.com/yukinuma-cpu/pdf-no-app/issues/174)。[REQUIREMENTS §4](REQUIREMENTS.md#4-非機能要件初期目標値pocで検証し確定する) の暫定値を参照。

### 計測項目と目標

| 結果のキー | 計測区間・条件 | 暫定目標 | 適用範囲・空欄の理由 |
| --- | --- | --- | --- |
| `startup_to_home_ms` | Dart の製品版 `main()` 呼び出し直前から、ホームの「PDFを開く」ボタンが表示されて有効になるまで | | ホーム単体の目標値は未定。OS のプロセス起動とテストランナーの初期化は計測区間外。 |
| `open_to_first_page_ms` | 共有受信チャネルに合成 PDF の URI を渡してから、ビューアの合成済みレイヤーに 1 ページ目の識別色が現れるまで | | PDF を開いてからの単独目標は未定。要件の 1.0 秒は中位端末での起動から一般的な 100 ページ PDF の初回表示まで。今回の区間・文書とは条件が異なる。 |
| `scroll_avg_ms` / `scroll_p90_ms` / `scroll_p99_ms` / `scroll_jank_fraction` | ビューアで 800 ms の上方向ドラッグを 5 回連続し、最後のドラッグ後の描画も含めて収集 | | 連続スクロールの数値目標は未定。要件の近傍 1 フレーム・未キャッシュ 200 ms はページ送りの目標。 |
| `ten_tabs_rss_bytes` | 異なるファイルとして開いた 10 タブを確認し、アクティブなタブの描画後に 2 秒待った時点でのプロセス RSS | 600 MB 未満 | 低位 Android 3 GB RAM 端末向け。他の端末クラスの数値上限は未定。 |

休眠後の `ten_tabs_dormant_rss_bytes` は、マウント済みビューが 1 個になり、別文書のリスナーが解放された後の RSS。比較手順は [RD-01〜03 の追加手順](REAL_DEVICE_CHECKLIST.md#rd-0103-性能メモリ測定) を参照。

300 ページの PDF を端末内で生成する。全ページにテキストとベクター図形を配置し、1 ページ目から 1 ページおきに合成 RGB 画像を配置する。
タブ計測では同じ内容のファイルを別 URI で開く。生成・複製は起動と初回描画の計時区間外で行う。
共有受信イベントはテストから送信し、ファイルを開く処理、ビューアの描画、タブ管理には実アプリの経路を使う。
初回描画の時刻は、16 ms 待機を挟んだフレーム確認で識別色を検出したサンプルの時刻。サンプル画像の読み戻し完了時間は加算しない。

### 実行手順

1. Firebase Test Lab の Spark 実機枠に空きがあることを確認する。
2. GitHub Actions の `firebase-test-lab` を手動実行し、対象ブランチで `performance` を有効にする。
3. `platform: both` で Android スマホ・タブレットと iPhone の計 3 台を実行する。枠に合わせて `android` または `ios` も選べる。性能計測時の Android は実機の instrumentation、iOS は性能用エントリを使う。

性能計測は既定で無効。Android は profile instrumentation ビルド、iOS は `watchPerformance` に必要な Dart VM サービスを利用できる Profile ビルドで測る。受入テストの iOS は Release ビルドを使う。

`testlab/perf-*` ブランチへの push でも起動できる。既定ブランチ develop では手動起動を利用できる（D-020）。

### 結果の読み方

- Actions の実行サマリーか、`testlab-PHONE-log`、`testlab-TABLET-log`、`testlab-ios-PHONE-log` の各アーティファクト内の `perf.json` を開く。端末モデルと OS は同じジョブのサマリーで確認する。
- Dart 側の集計は `binding.reportData['pdf_perf']` に入り、Flutter のフレーム集計は `scroll_flutter` に入る。Test Lab の端末ログでは `PDF_PERF` で検索すると `pdf_perf` と同じ JSON が見つかる。
- フレーム時間は `FrameTiming.totalSpan`（vsync 開始から raster 完了まで）のミリ秒。p90 と p99 は昇順サンプルの nearest-rank。jank の割合は固定 60 Hz 相当の予算（約 16.67 ms）を超えた件数を `scroll_frames` で割った 0〜1 の値。
- RSS はバイト単位。600 MB の比較には 600,000,000 バイトを使う。端末、OS、`build_mode` が同じ実行同士で比較し、計測条件を PR の結果記録に添える。
- debug ビルドの値は参考値として記録する。

Spark プランでは、実機の 1 日の実行枠に上限がある。2026-12-13 に起動計測を 2 回続けて実行したところ、2 回目の phone が `TEST_QUOTA_EXCEEDED` で検証段階に失敗した。テストの失敗ではない。

- 実機の計測は 1 日 1 回（phone・tablet 各 1 台）を目安にする
- 枠の超過で失敗したときは、翌日に再実行する。課金を有効にして回避はしない（追加費用なし）
