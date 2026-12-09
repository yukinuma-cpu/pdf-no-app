# CONTRIBUTING

## 外部からのコントリビューション（現在）
プロジェクトのライセンス（Source-Available 方向、[調査](docs/research/2026-12-09-project-license.md)）と寄稿契約（CLA）を整備中です。**整備が終わるまで外部からのプルリクエストは取り込めません。** Issue での不具合報告・提案は歓迎します。

## ブランチ
- `main`: 検証済み統合状態 / `develop`: 日常の統合先
- 作業ブランチ: `feat/…`, `fix/…`, `poc/pNN-…`, `docs/…`, `ci/…`（[ADR-0002](docs/adr/0002-branching-and-ai-workflow.md)）

## コミット
- 1 コミット 1 目的。メッセージは「何を・なぜ」。日本語可
- 秘密情報・利用者の実PDF・大きなバイナリをコミットしない（[.gitignore](.gitignore)）
- `Cargo.lock` / `pubspec.lock` / `Podfile.lock` はコミットする

## 完了の定義（DoD）
1. 実装とテストがある（Rust: `cargo test`、Dart: `flutter test`）
2. CI が緑（Android・iOS ビルド、lint、cargo-deny）
3. 実装者と別のレビュアー（人または別 AI）のレビュー済み
4. 対象機能は互換性テスト（他ビューアで開ける等）とセキュリティ観点を確認済み
5. ドキュメント（FEATURES の状態、PROGRESS、必要なら ADR）更新済み
6. **実機未検証のものは「実装済(未検証)」と記録**し、検証済みと書かない

## 依存の追加
[docs/LICENSE_POLICY.md](docs/LICENSE_POLICY.md) に従い、[docs/OSS_RESEARCH.md](docs/OSS_RESEARCH.md) の台帳に記録する。

## コード規約
[AGENTS.md](AGENTS.md) §4 を参照。

## ライセンス
プロジェクトのライセンスが未決定のため、外部からのコード貢献は決定後に受け付けます。
