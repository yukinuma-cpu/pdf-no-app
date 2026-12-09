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

## 注意

- gcloud の出力によると Firebase Test Lab は非推奨で、**2027-09-30 に完全終了**する。後継は Google Cloud の Developer Device Platform。ストア公開（M6）までは Test Lab を使い、移行は終了前に別タスクで行う（移行先の無料枠は未確認）。
