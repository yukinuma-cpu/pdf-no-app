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
| C1 | Codex Cloud | `feat/saf-recovery` | `app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt`、`app/ios/Runner/AppDelegate.swift`、`app/lib/platform/`、`app/integration_test/file_access_test.dart` | 委譲予定 |
| A1 | Antigravity | `feat/print` | `app/lib/print/`（新規）、`app/lib/ui/reader_toolbar.dart`、`app/pubspec.yaml`、`app/test/print_*` | 委譲予定 |

## 待機中（前提のマージ待ち）

| ID | 委譲先 | 内容 | 前提 |
|---|---|---|---|
| C2 | Codex Cloud | 公開前の pdfrx 検証、起動時の復旧 UI、署名 PDF の説明表示（`app/lib/editor/`） | `feat/m2-safety` の develop マージ |
| A2 | Antigravity | 抽出・結合での内部リンク／名前付き宛先の再マップ、ページラベルの再計算（`core/crates/engine_lopdf/`） | `feat/m2-safety` の develop マージ |
