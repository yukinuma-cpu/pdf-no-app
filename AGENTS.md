# AGENTS.md — AI 開発者向けルール

このファイルは本リポジトリで作業するすべての AI（Claude / Codex / Gemini / Copilot / ChatGPT 等）向けの共通ルール。人間のコントリビューターは [CONTRIBUTING.md](CONTRIBUTING.md) も参照。

## 0. 最初に読むもの（この順）
1. [GitHub Issues](https://github.com/yukinuma-cpu/pdf-no-app/issues) と [docs/ISSUES.md](docs/ISSUES.md) — **残作業の正本**（ADR-0012）。自分の担当・状態・優先度はラベルとマイルストーンで確認する
1. [docs/PROGRESS.md](docs/PROGRESS.md) — 現在のフェーズ・最新コミット・経緯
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
- **実装を始める前に Issue を作る（または既存の Issue を使う）。** 委譲タスクの指示にも Issue 番号を書き、PR 本文に `Closes #番号`（一部なら `Refs #番号`）を書く。進め方は [docs/ISSUES.md](docs/ISSUES.md)。
- 委譲タスクには「対象ファイル / 完成条件 / 禁止事項」が書かれる。**範囲外のファイルに触らない**。
- worktree 内で呼ばれたら、その worktree の中だけで作業する。
- 終了時に「変更点 / 実行したテストと結果 / 未解決事項 / 未検証事項」を簡潔に報告する。
- 実行していないテスト・ビルドを成功扱いにしない。推測は推測と書く。
- ローカル PC は RAM 8GB。`flutter build` / `flutter test` / エミュレータ起動をローカルで行わない（CI で確認する。[ADR-0007](docs/adr/0007-test-environment.md)）。ローカルで行うのは `dart format`、`dart analyze`、core の `cargo test`/`clippy` まで。
- シミュレータ/エミュレータで通ったことを「実機検証済み」と書かない（実機項目は [docs/REAL_DEVICE_CHECKLIST.md](docs/REAL_DEVICE_CHECKLIST.md)）。

## 3. 絶対禁止
- 秘密鍵・APIキー・署名証明書・`google-services.json`・個人情報・**利用者の実PDF**のコミット。
- 公開に適さない情報の記載（コード・docs・Issue・PR・コメント・コミットメッセージのすべて）。AI サービスの契約状況や利用上限、個人的な事情や予定、ストアアカウントの契約・申請状況、ローカル PC のユーザー名や個人フォルダのパス、非公開の運営情報は書かない。これらは非公開の運営メモで管理し、認証情報はどこにも保存しない。
- LICENSE（Apache-2.0 原文）・NOTICE の無断変更、既存 OSS の著作権表示・ライセンス文の削除や改変（D-005、ADR-0008）。
- GPL / AGPL / LGPL / 非商用限定ライセンスのコード・依存の追加（[docs/LICENSE_POLICY.md](docs/LICENSE_POLICY.md)）。
- 外部ソースのコピーで出典・ライセンス記録を省くこと。
- PDF閲覧・編集画面への広告追加、機能の課金制限追加（基本方針違反）。
- `git config` の変更、force push、main・develop への直接 push（ruleset で禁止。変更は PR 経由、D-021）。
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
並行作業中のタスクは、その Issue に「状態: 実装中」ラベル・担当ラベル・ブランチ・触るディレクトリ（本文の「実装範囲」）を書く。実装中の Issue が触るディレクトリを別タスクが同時に変更しない。

## 7. Git 操作の失敗を隠さない（2026-12-11 の事故から。[記録](docs/incidents/2026-12-11-git-fetch-stray-refs.md)）
- Git 操作が失敗したら、その結果に依存する後続処理（マージ・push・PR 作成・CI 起動）を実行しない。`&&` でつなぐか終了コードを確認する。
- develop との同期は `sha=$(bash scripts/git_sync_develop.sh) || exit 1; git merge "$sha"` の形で行う。fetch の成功と、取得した `origin/develop` がリモートの先頭（`git ls-remote`）と一致することを確かめてからマージする。
- エラー出力を `2>/dev/null` や `-q` で捨てない。失敗の原因は `docs/incidents/` か PR 本文に記録する。
- 生成コードやライセンスの生成を変えたときは、キャッシュなしの `clean-build` ワークフローが通ることを確認する（ADR-0011）。

## 8. タスク管理（GitHub Issues、[ADR-0012](docs/adr/0012-github-issues-task-management.md)）
- 残作業の正本は GitHub Issues。状態・優先度・担当・時期はラベルとマイルストーンで表し、docs の表で状態を二重管理しない。
- 新しく見つけた不具合・技術的負債・調査事項は、その場で Issue にする。
- オーナー本人の対応が必要なものは「担当: 本人」ラベルとアサインで区別する。AI はアカウント操作・承認・申請・提出を代行しない。
- 推測で確定できない点は「確認事項」ラベルと本文の「確認事項」節に書き、決まるまで実装しない。確定済みの仕様・決定（D-xxx・ADR）を Issue の中で変えない。
- 相互レビュー（§1）と CI の同時実行制限（[DELEGATION](docs/DELEGATION.md)）は Issue 運用でも変わらない。
