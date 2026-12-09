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
| C3 | Codex Cloud | BrowserStack 実機テストの GitHub Actions（`.github/workflows/browserstack.yml`） | BrowserStack の利用枠の確認 |

## 実機テスト（BrowserStack）

- 通常の変更は既存 CI（エミュレータ・シミュレータ）で確認する。BrowserStack の実機テストは、主要機能の完成時とマイルストーン受入時に手動起動（workflow_dispatch）で実行する。
- 認証情報（ユーザー名・アクセスキー）は GitHub Actions Secrets の `BROWSERSTACK_USERNAME` / `BROWSERSTACK_ACCESS_KEY` にだけ置く。リポジトリ・Notion・ログに出さない。
- 状況（2026-12-09 確認）: アカウントは有効。有料プランの契約はなく、App Automate は未有効化（開始画面のみ）。無料枠の有効化はオーナー確認待ち。
- iOS 実機用のテストパッケージは署名済みビルドが必要な可能性があり、Apple Developer Program（有料）が前提になるかは未検証。
