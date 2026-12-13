# CONTRIBUTING

## 外部からのコントリビューション
Issue・プルリクエストを歓迎します。提出されたコントリビューションは、Apache License 2.0 第5条に従い本プロジェクトと同じ Apache-2.0 で提供されたものとして扱います（別途の合意がない限り）。第三者のコードを含める場合は出典とライセンスを明記してください（[LICENSE_POLICY](docs/LICENSE_POLICY.md)）。「PDFのアプリ」の名称・ロゴ・アイコンの扱いは [TRADEMARKS.md](TRADEMARKS.md)。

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
5. 共有 docs への反映内容は [変更断片](docs/changes/README.md) に記録済み。実機項目は RD 番号なしで記録する。
   FRB バインディングと同梱ライセンス一覧は [CI・リリースの準備](app/README.md#ciリリースビルドの準備) で生成する。
6. **実機未検証のものは「実装済(未検証)」と記録**し、検証済みと書かない

## 依存の追加
[docs/LICENSE_POLICY.md](docs/LICENSE_POLICY.md) に従い、[変更断片](docs/changes/README.md) の `## OSS` に記録する。

## コード規約
[AGENTS.md](AGENTS.md) §4 を参照。

## ライセンス
[Apache License 2.0](LICENSE)。サードパーティの表示は [NOTICE](NOTICE)。
