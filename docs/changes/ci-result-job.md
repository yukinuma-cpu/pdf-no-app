# CI の必須チェック集約（#199）

## PROGRESS

`flutter-app` と `rust-core` の `result` ジョブは、matrix を含む既存ジョブの完了を待ち、
`failure` または `cancelled` があれば該当するジョブ ID をエラーに出して失敗する。
両ワークフローの `pull_request` から `paths` を外し、`changes` ジョブで
PR の base と head の分岐点からの変更ファイルを判定する。判定に使うパターンは
従来の `paths` と同じで、検証を省略する範囲は変更しない。変更ファイルと判定結果は
ログとジョブサマリーに記録する。

docs だけの PR でも両方の `result` が「対象外の変更のため検証なし」と記録して成功を報告する。
`changes` が失敗または取り消しなら、`result` も失敗する。対象内の PR では、
統合テストを含む既存の検証ジョブをすべて実行する。ジョブ単位の `skipped` は成功扱いとする。
main・develop への push は従来の `paths` で起動し、手動起動と同様に全検証を実行する。

| ワークフロー | 必須チェックに指定するジョブ名 | PR のチェック表示 |
| --- | --- | --- |
| `flutter-app` | `Flutter CI result` | `flutter-app / Flutter CI result` |
| `rust-core` | `Rust CI result` | `rust-core / Rust CI result` |

チェック名は各 `result` の `name` で明示する。初回の GitHub Actions 実行後に実際の表示と
設定画面の候補を確認する。対象外の PR でも集約チェックが報告されることを確認し、
オーナーの承認後に `develop` と `main` の必須チェックに指定する。
[GitHub の必須チェックとスキップの仕様](https://docs.github.com/en/enterprise-cloud@latest/pull-requests/how-tos/merge-and-close-pull-requests/troubleshooting-required-status-checks#handling-skipped-but-required-checks)

新しい検証ジョブを追加する PR では、同じワークフローの `result.needs` にジョブ ID を追加し、
`changes` の判定をジョブの依存関係に反映する。
`core-perf`（#204）は追加済み。
