# CI キャッシュの保存方針（#192）

2026-12-12 の調査では、キャッシュ使用量が 13.4 GB に達し、このリポジトリの上限 10 GB を超えていた。PR や検証用ブランチのキャッシュが容量を消費し、develop の Gradle キャッシュが追い出された。依存を Maven Central から繰り返し取得した結果、HTTP 429 が 1 日に 5 回発生した。

- Gradle は `~/.gradle/caches` と `~/.gradle/wrapper` を復元する。OS と Gradle 設定・Wrapper のハッシュで完全一致を探し、見つからなければ同じ OS のキャッシュを探す。保存は、完全一致がなく、ジョブが成功した develop の実行に限る。
- develop を対象とする PR は develop のキャッシュを復元できる。PR が保存したキャッシュは `refs/pull/N/merge` に属する。既定ブランチが main のため、`release-audit/**` と `testlab/**` の push からは develop のキャッシュを参照できない。いずれの検証用ブランチも新規保存を行わず、復元できない依存は取得し直す。
- 通常の Flutter CI は、Flutter SDK・pub の組み込みキャッシュを develop のみで有効にする。Rust・PDFium・FRB 生成ツールは復元を試み、保存は develop に限る。
- release-audit と Firebase Test Lab は、Flutter SDK・pub の組み込みキャッシュを無効にする。release-audit の Rust・PDFium・FRB 生成ツールは復元のみ。Firebase Test Lab は develop から手動実行した場合に Gradle・Rust・FRB 生成ツールを保存できる。release-audit も develop から手動実行した場合は Gradle の保存条件を満たし得る。

適用後は、develop で新しい Gradle キャッシュが保存されることと、develop 宛て PR の復元ログおよび Maven Central の 429 発生頻度を確認する。既存キャッシュは通常の期限切れ・容量超過による削除に従う。

[GitHub Actions の依存関係キャッシュの仕様](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching)
