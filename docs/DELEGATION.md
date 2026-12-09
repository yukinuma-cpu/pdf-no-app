# クラウド委譲の台帳

ローカル PC（RAM 8GB）の負荷を避けるため、実装はクラウドのエージェントへ委譲する（オーナー指示 2026-12-09）。
Claude は設計判断・タスク分配・進捗管理・PR レビュー・CI 確認・統合を担当する。

## 委譲先

| 委譲先 | 実行場所 | 主な担当 |
|---|---|---|
| Codex Cloud（chatgpt.com/codex、ChatGPT プラン枠） | OpenAI のクラウド環境 | ファイル入出力・保存安全性・Dart UI の統合 |
| Antigravity Remote Agents（antigravity.google.com、Google AI Pro 枠） | Google のクラウド環境 | Rust コアの構造処理・新機能の追加 |

追加費用が発生する設定（有料プランへの変更、従量課金）は使わない。発生しそうな場合はオーナーに確認する。

## 運用ルール

- 1 タスク = 1 ブランチ = 1 PR。ベースは `develop`。`main` へは Claude が受入判定後にだけマージする。
- 同じファイルを複数のエージェントに同時に割り当てない。下の「所有範囲」に載ったファイルは、PR がマージされるまで他タスクで変更しない。
- 相互レビュー: Codex の PR は Antigravity が、Antigravity の PR は Codex がレビューする。最後に Claude が全 diff をレビューしてからマージする。
- CI（rust-core / flutter-app / frb-codegen）が緑であることがマージ条件。`flutter build`・エミュレータは GitHub Actions に任せる。
- 秘密鍵・API キー・署名証明書・個人情報・実利用者の PDF をコミットしない。テスト用 PDF はコードで生成する。
- 実機でしか確認できない項目は `docs/REAL_DEVICE_CHECKLIST.md` に追記し、シミュレータ成功を実機確認済みと扱わない。

## 進行中のタスク

| ID | 委譲先 | ブランチ | 所有範囲（このタスクだけが変更する） | 状態 |
|---|---|---|---|---|
| C1 | Codex Cloud | `feat/saf-recovery` | `app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt`、`app/ios/Runner/AppDelegate.swift`、`app/lib/platform/`、`app/integration_test/file_access_test.dart` | 実装中 |
| A1 | Antigravity | `feat/print` | `app/lib/print/`（新規）、`app/lib/ui/reader_toolbar.dart`、`app/pubspec.yaml`、`app/test/print_*` | PR #1 レビュー待ち |
| A2 | Antigravity | `feat/preserve-links` | `core/crates/engine_lopdf/` | 実装中 |

## 待機中（前提のマージ待ち）

| ID | 委譲先 | 内容 | 前提 |
|---|---|---|---|
| C2 | Codex Cloud | 公開前の pdfrx 検証、起動時の復旧 UI、署名 PDF の説明表示（`app/lib/editor/`） | C1 の完了（同じ委譲先で逐次） |
| C3 | Codex Cloud | BrowserStack 実機テストの GitHub Actions（`.github/workflows/browserstack.yml`） | 実装中（2026-12-09 依頼） |
| C4 | Claude | Firebase Test Lab（`.github/workflows/firebase-test-lab.yml`、`app/ios/RunnerTests/`） | PR #4。Android 実機 2 台 Passed、iOS 実機は検証中 |
| C5 | Codex Cloud | しおり `feat/bookmarks`（`core/crates/pdfapp_core` の履歴ストア、`app/rust/src/api/history_api.rs`、`app/lib/bookmarks/`、ホーム/履歴からの導線） | 実装中（2026-12-10 依頼） |
| C6 | Codex Cloud | フォルダ管理 `feat/library-folders`（`app/lib/library/`、ホームからの導線） | 実装中（2026-12-10 依頼） |
| A3 | Antigravity | M3 注釈の Rust コア `feat/annotations-core`（新クレート `core/crates/annotations`、`docs/research/p05-annotations.md`） | 実装中（2026-12-10 依頼） |

## テスト環境の方針（オーナー指示 2026-12-10）

- GitHub Actions: 通常のビルド・単体テスト・統合テスト（エミュレータ/シミュレータ）
- Firebase Test Lab: Android・iOS の実機自動テストを優先（Spark・課金なし）
- BrowserStack: Firebase で検証できない項目（手動 UI 確認など）に使う
- 無料枠・既存契約を優先し、ローカル PC で重い処理をしない
- iOS 実機向けのビルド・署名・XCTest の要件を確認して記録する

## 実機テスト（BrowserStack・Firebase Test Lab）

- 通常の変更は既存 CI（エミュレータ・シミュレータ）で確認する。BrowserStack の実機テストは、主要機能の完成時とマイルストーン受入時に手動起動（workflow_dispatch）で実行する。
- 認証情報（ユーザー名・アクセスキー）は GitHub Actions Secrets の `BROWSERSTACK_USERNAME` / `BROWSERSTACK_ACCESS_KEY` にだけ置く。リポジトリ・Notion・ログに出さない。
- BrowserStack の状況（2026-12-09 確認）: 学生特典は Live（Desktop & Mobile）と Automate（Desktop & Mobile、並列 1）の Extended Trial のみ。ネイティブアプリ用はフリープランで、App Automate は合計 100 分、App Live は 1 端末 2 分。受入時の最終確認にだけ使う。
- Firebase Test Lab を併用する（オーナー提案 2026-12-09）。Android の実機・仮想端末テストは主に Test Lab で回し、BrowserStack の 100 分は iPhone・iPad と節目の確認に残す。無料の Spark プランの範囲だけを使い、課金（Blaze）を有効にしない。GitHub Actions からの認証は Workload Identity Federation を優先し、鍵ファイルを使う場合も Secrets にだけ置く。Spark の 1 日あたりの実行回数と、iOS テストに署名が要るかは未検証。
- iOS 実機用のテストパッケージは署名済みビルドが必要な可能性があり、Apple Developer Program（有料）が前提になるかは未検証。
