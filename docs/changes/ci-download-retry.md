# CI の外部ダウンロード再試行（#197）

## PROGRESS

- FRB 生成器 `2.13.0` のインストールに `CARGO_NET_RETRY=10` を設定し、Cargo が一時的と判定したネットワークエラーを最大 10 回再試行する。`--locked` で公開パッケージのロックファイルを使い、新規取得したレジストリの `.crate` は Cargo がインデックスの SHA-256 と照合し、不一致をエラーにする。[Cargo の再試行設定](https://doc.rust-lang.org/cargo/reference/config.html#netretry)、[`cargo install --locked`](https://doc.rust-lang.org/cargo/commands/cargo-install.html#manifest-options)、[レジストリのチェックサム](https://doc.rust-lang.org/cargo/reference/registry-index.html)、[Cargo の検証処理](https://doc.rust-lang.org/nightly/nightly-rustc/src/cargo/sources/registry/download.rs.html)
- `pdfium_dart` 0.4.4 の `hook/build.dart` は `https://github.com/bblanchon/pdfium-binaries/releases/download/chromium%2F8125/pdfium-<platform>-<arch>.tgz` から取得する。一時的な通信エラーや HTTP 408・429・5xx は 1・2・4 秒待って再試行する。取得後はアーカイブごとの固定 SHA-256 を展開前に検証し、期待値の欠落や不一致でビルドを失敗させる。展開先は `outputDirectoryShared/chromium_8125/<platform>-<arch>/<library>`（CI の復元先 `app/.dart_tool/hooks_runner/shared` 配下）。既存のライブラリは再検証なしで再利用する。iOS は `pdfium_flutter` の XCFramework を使う。新規取得の再試行と整合性検証は既にフックにあるため、CI の事前取得は追加しない。[pdfium_dart 0.4.4](https://pub.dev/packages/pdfium_dart/versions/0.4.4)
- Gradle の Maven リポジトリ取得には組み込みの再試行がある。公式ユーザーガイドでは `org.gradle.internal.repository.max.retries`、`org.gradle.internal.repository.initial.backoff`、`org.gradle.internal.http.connectionTimeout`、`org.gradle.internal.http.socketTimeout` を確認できなかったため、設定は追加しない。[Gradle の HTTP 再試行](https://docs.gradle.org/current/userguide/graph_resolution.html)、[システムプロパティ一覧](https://docs.gradle.org/current/userguide/build_environment.html)
- `.github/` の `curl` は BrowserStack の認証付き POST と Firebase Test Lab の認証付き GET に限られるため、再試行追加の対象外とした。[curl の再試行オプション](https://curl.se/docs/manpage.html#--retry-all-errors)
- CI 実行と `infra-flakes` での効果確認は未実施。
