# 進捗・再開情報（PROGRESS）

> 新しいセッションはここから読む。完了済み作業を繰り返さない。

最終更新: 2026-12-09

## 現在のフェーズ
**M0: 基盤・技術検証**（[ROADMAP](ROADMAP.md)）

## 完了
- [x] リポジトリ確認（2026-12-09: Initial commit のみ、README 空、Flutter 本体リポジトリ用の .gitignore が置かれていた）
- [x] .gitignore を再構成（Flutter/Rust/C++/Android/iOS/認証情報/テスト生成物。lock ファイルはコミット対象に）
- [x] 初期ドキュメント一式（README, AGENTS, CLAUDE, SECURITY, CONTRIBUTING, docs/*, adr 0001-0002, reviews/, lab/）
- [x] OSS 候補の実在・ライセンス表示・更新状況の確認（[OSS_RESEARCH §1](OSS_RESEARCH.md)）。Aurora-PDF と rustpdf/rustpdf は 404
- [x] Rust コア `core/crates/pdfapp_core`: 安全保存（アトミック置換・故障注入テスト・復元）と DocumentSession 共有・単一書き込み。ローカル Windows で 10 テスト緑、clippy 警告 0
- [x] Rust CI（fmt/clippy/test 3OS、iOS/Android ターゲットの cargo check、cargo-deny）を追加 — **CI 結果は未確認**

## 進行中タスク
| タスク | ブランチ/場所 | 担当 | 触る範囲 | 状態 |
|---|---|---|---|---|
| OSS ソース調査（描画・連携） | リポジトリ外（読み取りのみ） | Codex | なし | 実行中 |
| OSS ソース調査（構造編集・生成・OCR） | リポジトリ外（読み取りのみ） | Codex | なし | 実行中 |
| Flutter SDK のローカル導入（雛形生成用） | ../tools/flutter | Claude | なし | 実行中 |

## 次に実行する具体的な作業
1. Codex 調査結果をレビューし OSS_RESEARCH §2-3 に反映（未確認事項を明記）
2. P03: Flutter アプリ雛形（app/）＋ flutter_rust_bridge 候補で FFI 往復、GitHub Actions で Android/iOS ビルド
3. P02: lopdf 等でページ操作ベンチ（lab/p02-*）
4. P01: 描画エンジン比較（lab/p01-*）
5. ADR-0003〜0005 を起票

## 問題・未解決
- Notion「PDFアプリ開発構想」は接続中の Notion ワークスペースで検索ヒットなし（2026-12-09）。オーナーに所在確認が必要
- プロジェクトライセンス未決定（オーナー判断）
- ローカルに Flutter SDK が無かった（導入中）。iOS ビルドは CI(macOS) のみ

## 最新コミット
（コミット後に更新）
