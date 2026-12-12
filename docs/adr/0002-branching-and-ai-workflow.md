# ADR-0002: ブランチ運用と AI 分担

- 状態: 承認
- 日付: 2026-12-09

## 決定
- `main`: 安定版・リリース用（リリース時に develop から PR で統合）。`develop`: 日常の統合先で、GitHub の既定ブランチ（2026-12-13 変更、D-020）。main と develop は force push・削除を禁止し、変更は PR 経由とする（ruleset、D-021。レビュー承認と署名は必須にしない）。作業は `<種別>/<内容>` ブランチ（例 `poc/p01-render`, `feat/tabs`）で行い、develop に統合。
- 並行作業は git worktree 単位で分け、**同じファイルを 2 つの作業で同時に変更しない**。共通インターフェース（`core/` の公開API、`app/lib/core/` の抽象）を先に固定してから並行実装に出す。
- 実装担当とは別の AI がレビューする（例: Codex 実装 → Claude レビュー、Claude 実装 → Codex/Copilot レビュー）。レビュー結果は `docs/reviews/` に残す。
- 担当範囲は [AGENTS.md](../../AGENTS.md) の「作業割当」に従う。

## 根拠
同一ファイルの並行変更は統合コストと事故の主因。別 AI レビューは同一モデルの盲点を減らす。
