# CI の変更ファイル判定を観測する（#200）

## PROGRESS

`flutter-app` の PR 実行で、`changes` が base と head の分岐点からの変更を読み、ログの
`CI_SELECTOR` とジョブサマリーの表に省略候補を記録する。改名は削除と追加として両パスを判定する。
候補は記録だけに使い、既存のジョブの実行条件と集約チェックを維持する。

| 変更範囲 | 省略候補 | 根拠 |
| --- | --- | --- |
| Android の起動画面 drawable XML・ランチャー mipmap PNG のみ | `ios`、`ios-integration`（iPhone・iPad） | iOS シミュレータ向けビルド、RunnerTests の書き戻し復旧 XCTest、iOS 上の FFI・安全保存の統合テストは、iOS の Runner と共通コードを使う。Android の res は使わない。 |
| iOS の AppIcon・LaunchImage の PNG のみ | `android`、`android-integration`（phone・tablet） | Android の debug APK ビルド・JUnit と、エミュレータ上の FFI・安全保存の統合テストは、Android のプロジェクトと共通コードを使う。iOS の asset catalog は使わない。 |
| その他（空の差分を含む） | なし | 保存処理、FRB、共通の Dart、依存、ワークフロー、複数領域や未知のパスを含む変更は全実行と判定する。 |

`analyze-test` は共通の Dart の整形・静的解析・単体テストと生成ライセンスの照合を行い、常に候補から外す。

導入から 2 週間後、オーナーが開始日と終了日（UTC、両端を含む）を指定して
`bash tool/ci/selector_report.sh YYYY-MM-DD YYYY-MM-DD` を実行する。GitHub に認証済みの
`gh` と `jq` が必要。対象は期間内に作成された PR 実行で、再実行も試行ごとに照合する。
見逃しは候補のジョブ実体ごとに数える（matrix の各端末を含み、`failure`、`timed_out`、
`startup_failure` が対象）。ログ欠損、未完了、取り消しなどは未確認として表に残す。
候補の実測と未確認行を確認し、見逃しが 0 件であることを確かめてから、
[ADR-0010](../adr/0010-ci-and-parallel-development.md) の扱いと有効化をオーナーと判断する。
