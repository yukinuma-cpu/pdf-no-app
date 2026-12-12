## PROGRESS

- #195（D-020）に対応し、既定ブランチ `develop` に合わせて CI の起動条件を整理した。
- `firebase-test-lab` と `release-audit` は `workflow_dispatch` でも起動できることをコメントに明記した。
- `testlab/**` と `release-audit/**` の push 起動は、既存の運用との互換性のために残した。
- `clean-build` の週次実行は既定ブランチを検証するため、3 か所の `ref` 指定を削除し、checkout の既定動作に任せた。
