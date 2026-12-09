# Firebase Test Lab

Android の実機・仮想端末テストを Firebase Test Lab で行う。通常の変更は `flutter.yml` のエミュレータで確認し、Test Lab は主要機能の完成時と受入時に使う。iPhone・iPad は BrowserStack（[DELEGATION.md](DELEGATION.md)）。

## 前提（オーナー設定済み 2026-12-10）

- GCP / Firebase プロジェクト: `pdf-app-testing`（**Spark プラン。課金を有効にしない**）
- 認証: Workload Identity Federation（プール `github-actions`、プロバイダ `github`、リポジトリを CEL で制限）。鍵ファイルは発行しない。
- サービスアカウント: `github-test-lab@pdf-app-testing.iam.gserviceaccount.com`
- これらの ID は秘密情報ではないため workflow に直接書く。Secrets は不要。

## 実行

- `.github/workflows/firebase-test-lab.yml`
  - `workflow_dispatch`（main に入った後に Actions 画面から）、または `testlab/**` ブランチへの push。
  - APK をクラウドで作り、スマホとタブレットの 2 台で Robo テスト（3 分）を行う。
  - 端末はその時点で使える一覧から、指定の形態（PHYSICAL / VIRTUAL）で API 30 以上の最新を自動で選ぶ。
- 結果はジョブサマリーと artifact（`run.log`・`result.json`・端末一覧）。動画・スクリーンショット・logcat は Firebase コンソールの Test Lab に残る。

## 無料枠

- Spark の 1 日あたりの上限（実機・仮想端末それぞれの回数）は Firebase の料金ページに従う。1 回の実行で 2 テストを消費する。
- 上限に達したときは課金を有効にせず、翌日に回す。

## 今後

- Flutter の integration_test を Test Lab の instrumentation テストとして流す（BrowserStack 用 CI のタスク C3 で追加される androidTest ランナーを共用する）。

## 実行記録

- 2026-12-10 初回（run 48345875932, `testlab/first-run`）: WIF 認証成功、Spark のまま実行。Robo テスト 3 分で 2 台とも Passed。
  - スマホ: `yogi`（API 37、実機、ja_JP 縦）
  - タブレット: `tangorpro`（Pixel Tablet、API 36、実機、ja_JP 縦）

- 2026-12-10 iOS（run 48364812243, `testlab/ios-first`）: iPhone SE 3（iOS 26.3、実機）で XCTest（`integration_test/simple_test.dart`: FFI 往復・8MB 転送・安全保存）が Passed。
  - 経緯: 署名なし（`CODE_SIGNING_ALLOWED=NO`）では Test Lab が "Failed to sign the iOS application or test bundle" で失敗。Apple の証明書を使わないアドホック署名（`CODE_SIGN_IDENTITY=-`）で通った。**Apple Developer Program は Test Lab の iOS 実機テストには不要**。
  - `app/ios/RunnerTests/RunnerTests.swift` が `FLTIntegrationTestRunner` で Dart の integration_test を XCTest として実行する。

## iOS の制約

- Test Lab の iOS 端末は 2026-12 時点で iPhone 16 Pro（iOS 18.3）と iPhone SE 3（iOS 18.4 / 26.3）のみ。**iPad はない**ため、iPad の実機確認は BrowserStack で行う。
- ストア配布用の署名は別途オーナーの Apple Developer Program 登録が必要（R1 で判断）。

## 注意

- gcloud の出力によると Firebase Test Lab は非推奨で、**2027-09-30 に完全終了**する。後継は Google Cloud の Developer Device Platform。ストア公開（M6）までは Test Lab を使い、移行は終了前に別タスクで行う（移行先の無料枠は未確認）。
