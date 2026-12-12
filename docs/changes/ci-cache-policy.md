# CI キャッシュの保存方針（#192、D-020）

## 背景

2026-12-12 の調査で、キャッシュの使用量が 13.4 GB に達し、このリポジトリの上限 10 GB を超えていた。その結果、次のことが起きていた。

1. PR や検証用ブランチのキャッシュが容量を使い、develop の Gradle キャッシュが追い出された。
2. 依存を Maven Central から何度も取得し直した。
3. HTTP 429 が 1 日に 5 回起きた。

2026-12-13 に、既定ブランチを develop に変更した（D-020）。これで、どのブランチからも develop のキャッシュを復元できる。保存は develop だけに集約する（Ente の warm-caches と RustDesk の vcpkg-cache-save と同じ型）。

## 方針

- **Gradle**
  - 復元するもの: `~/.gradle/caches` と `~/.gradle/wrapper`
  - 復元の探し方: OS・Gradle の設定・Wrapper のハッシュで完全に一致するものを探し、無ければ同じ OS のものを使う
  - 保存する条件: 完全に一致するものが無く、ジョブが成功した、develop での実行だけ
- **Rust（Swatinem/rust-cache）**
  - 対象: flutter-app、rust-core、annotation-compat、BrowserStack
  - 復元はどのブランチでもする。保存は `save-if: refs/heads/develop` のときだけ
- **PDFium と FRB の生成ツール**
  - 復元はどのブランチでもする。保存は develop のときだけ
  - `frb-generate` の `save-cache` の既定値を `false` にした。呼び出す側が develop のときだけ `true` を渡す
- **release-audit と Firebase Test Lab**
  - Flutter SDK と pub の組み込みキャッシュは使わない
  - release-audit は復元だけ
  - Firebase Test Lab が保存するのは、develop から手動で起動したときだけ
- **BrowserStack**
  - Flutter SDK と pub の組み込みキャッシュは使わない
- **flutter-app の Flutter SDK と pub（subosito/flutter-action の `cache: true`）**
  - この action には「復元だけ」の設定が無い。そのため、PR の実行でも保存されている
  - 復元だけに切り替える作業は、キャッシュの定期準備（#196）で行う。Ente の setup-flutter と同じく、`actions/cache/restore` と develop 限定の `actions/cache/save` に分ける

## 確認すること

適用後に、次の点を確かめる。

- develop で新しい Gradle キャッシュが保存されること
- PR と検証用ブランチの復元ログ（develop のキャッシュが当たるか）
- Maven Central の 429 がどのくらいの頻度で起きるか
- キャッシュの合計が 10 GB 以内に収まるか

既存のキャッシュは、通常の期限切れか、容量超過で削除されるのに任せる。

[GitHub Actions の依存関係キャッシュの仕様](https://docs.github.com/en/actions/reference/workflows-and-actions/dependency-caching)
