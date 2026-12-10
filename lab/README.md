# lab/ — 技術検証（PoC）・ベンチマーク

- 本番コード（`app/`, `core/`）は `lab/` に依存しない
- PoC ごとに `lab/pNN-<名前>/` を作り、`README.md`（目的・手順）と `RESULT.md`（結果・実行環境・コミットSHA・未検証事項）を置く
- 生成物は `out/` に出す（.gitignore 済み）
- テストPDFは `lab/corpus/` の規約に従う
