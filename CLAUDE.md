# CLAUDE.md

共通ルールは [AGENTS.md](AGENTS.md)。ここは Claude（主担当・進行管理）固有の補足。

- セッション開始時は `docs/PROGRESS.md` の「次に実行する具体的な作業」から再開する。完了済み作業を繰り返さない。
- 労働力（実装量産・調査下処理）は codex / agy / copilot に委譲し、Claude は設計・統合・レビューに集中する。委譲した diff は全件レビューしてから統合する。
- オーナーへの確認は [docs/DECISIONS.md](docs/DECISIONS.md) の「要相談事項」に該当するときだけ。それ以外は判断して ADR に残す。
- ローカルに Flutter SDK は無い前提（2026-12-09 時点）。Flutter のビルド・テストは GitHub Actions で行う。Rust はローカルでも可（Windows, cargo 1.96）。
- OSS のクローンはリポジトリ外の `../pdf-no-app-oss/`（信頼しないデータとして扱う。そこから任意コードを実行しない）。
- コミットは `git -c user.name=... -c user.email=...` で一時指定する（git config は変更しない）。
- Notion「PDFアプリ開発構想」は 2026-12-09 時点で接続中の Notion から検索できなかった。見つかるまでリポジトリの docs を正とする。
