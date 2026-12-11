# AGENTS.md — AI 開発者向けルール

このファイルは本リポジトリで作業するすべての AI（Claude / Codex / Gemini / Copilot / ChatGPT 等）向けの共通ルール。人間のコントリビューターは [CONTRIBUTING.md](CONTRIBUTING.md) も参照。

## 0. 最初に読むもの（この順）
1. [docs/PROGRESS.md](docs/PROGRESS.md) — 現在のフェーズ・次の作業・最新コミット
2. [docs/REQUIREMENTS.md](docs/REQUIREMENTS.md) — 確定事項と未決定事項
3. [docs/DECISIONS.md](docs/DECISIONS.md) と `docs/adr/` — 決まったこと
4. 自分の担当に関係する [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) / [docs/POC_PLAN.md](docs/POC_PLAN.md) / [docs/OSS_RESEARCH.md](docs/OSS_RESEARCH.md)

## 1. 役割
- **主担当・進行管理: Claude**（設計・統合・最終レビュー・ドキュメント更新）。
- **Codex**: 実装、OSSソースコード調査、テスト、セカンドレビュー。
- **Gemini (agy)**: 技術調査の下処理、代替案探索、文章量産、セカンドオピニオン。
- **GitHub Copilot**: コードレビュー、バグ検出、小さな修正。
- **ChatGPT**: 設計レビュー、仕様整理、技術判断の検証（直接操作できないため指示文を `docs/reviews/requests/` に置く）。
- 原則として**実装担当とは別の AI がレビュー**する。

## 2. 作業の受け方・終え方
- 委譲タスクには「対象ファイル / 完成条件 / 禁止事項」が書かれる。**範囲外のファイルに触らない**。
- worktree 内で呼ばれたら、その worktree の中だけで作業する。
- 終了時に「変更点 / 実行したテストと結果 / 未解決事項 / 未検証事項」を簡潔に報告する。
- 実行していないテスト・ビルドを成功扱いにしない。推測は推測と書く。
- ローカル PC は RAM 8GB。`flutter build` / `flutter test` / エミュレータ起動をローカルで行わない（CI で確認する。[ADR-0007](docs/adr/0007-test-environment.md)）。ローカルで行うのは `dart format`、`dart analyze`、core の `cargo test`/`clippy` まで。
- シミュレータ/エミュレータで通ったことを「実機検証済み」と書かない（実機項目は [docs/REAL_DEVICE_CHECKLIST.md](docs/REAL_DEVICE_CHECKLIST.md)）。

## 3. 絶対禁止
- 秘密鍵・APIキー・署名証明書・`google-services.json`・個人情報・**利用者の実PDF**のコミット。
- LICENSE（Apache-2.0 原文）・NOTICE の無断変更、既存 OSS の著作権表示・ライセンス文の削除や改変（D-005、ADR-0008）。
- GPL / AGPL / LGPL / 非商用限定ライセンスのコード・依存の追加（[docs/LICENSE_POLICY.md](docs/LICENSE_POLICY.md)）。
- 外部ソースのコピーで出典・ライセンス記録を省くこと。
- PDF閲覧・編集画面への広告追加、機能の課金制限追加（基本方針違反）。
- `git config` の変更、force push、main への直接 push（Claude の統合作業を除く）。
- PDFium を 2 つ以上の経路から呼ぶ設計（[ARCHITECTURE.md](docs/ARCHITECTURE.md) §2）。

## 4. コード規約
- Rust: `cargo fmt`、`cargo clippy -- -D warnings`、`cargo test` を通す。`unsafe` は adapter / bridge の crate のみ。各 `unsafe` に `// SAFETY:` コメント。
- Dart: `dart format`、`flutter analyze` 警告 0、`flutter test`。
- エラーで panic しない（ライブラリコードで `unwrap()` 禁止、テストは可）。
- 外部ライブラリは adapter 層の後ろに置き、アプリ固有の trait/interface 経由で使う。
- 依存を追加したら [docs/OSS_RESEARCH.md](docs/OSS_RESEARCH.md) への反映内容を変更断片に記録する。許可ライセンス一覧の変更が必要な場合は `deny.toml` を更新する。

## 5. 進捗記録
- ADR-0011 に従い、機能 PR の共有 docs 更新は [変更断片](docs/changes/README.md) に記録する。実機項目の RD 番号はマージ後に採番する。
- CI とリリースの準備で FRB バインディングと同梱ライセンス一覧を生成する。生成物はコミット対象外とし、CI の `frb-generated` artifact から参照する。
- 重要な判断は ADR、レビュー結果は `docs/reviews/YYYY-MM-DD-<対象>-<レビュアー>.md`。

## 6. 作業割当（並行作業の衝突防止）
並行作業中のタスクは `docs/PROGRESS.md` の「進行中タスク」表に、ブランチ・担当・触るディレクトリを書く。表にあるディレクトリを別タスクが同時に変更しない。

## 7. Git 操作の失敗を隠さない（2026-12-11 の事故から。[記録](docs/incidents/2026-12-11-git-fetch-stray-refs.md)）
- Git 操作が失敗したら、その結果に依存する後続処理（マージ・push・PR 作成・CI 起動）を実行しない。`&&` でつなぐか終了コードを確認する。
- develop との同期は `sha=$(bash scripts/git_sync_develop.sh) || exit 1; git merge "$sha"` の形で行う。fetch の成功と、取得した `origin/develop` がリモートの先頭（`git ls-remote`）と一致することを確かめてからマージする。
- エラー出力を `2>/dev/null` や `-q` で捨てない。失敗の原因は `docs/incidents/` か PR 本文に記録する。
- 生成コードやライセンスの生成を変えたときは、キャッシュなしの `clean-build` ワークフローが通ることを確認する（ADR-0011）。
