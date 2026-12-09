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
