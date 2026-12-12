# CI の必須チェック集約（#199）

## PROGRESS

`flutter-app` と `rust-core` の `result` ジョブは、matrix を含む既存ジョブの完了を待ち、
`failure` または `cancelled` があれば該当するジョブ ID をエラーに出して失敗する。
ジョブ単位の `skipped` は成功扱いとする。

| ワークフロー | 必須チェックに指定するジョブ名 | PR のチェック表示 |
| --- | --- | --- |
| `flutter-app` | `Flutter CI result` | `flutter-app / Flutter CI result` |
| `rust-core` | `Rust CI result` | `rust-core / Rust CI result` |

チェック名は各 `result` の `name` で明示する。初回の GitHub Actions 実行後に実際の表示と
設定画面の候補を確認する。既存の `paths` フィルターでワークフローが起動しない PR では
集約チェックも報告されず、必須指定すると PR が保留になる。対象外の変更でも必須チェックが
報告される構成を用意したうえで、オーナーの承認後に `develop` と `main` のブランチ保護を設定する。
[GitHub の必須チェックとスキップの仕様](https://docs.github.com/en/enterprise-cloud@latest/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks#handling-skipped-but-required-checks)

新しいジョブを追加する PR では、同じワークフローの `result.needs` にジョブ ID を追加する。
#204 で `core-perf` が入る際も同様に追加する。
