# 進捗・再開情報（PROGRESS）

> 新しいセッションはここから読む。完了済み作業を繰り返さない。共有メモリ（重要事項のみ）は Notion「PDFアプリ開発構想」、正本はこのリポジトリ。
>
> **2026-12-12 から残作業の正本は [GitHub Issues](https://github.com/yukinuma-cpu/pdf-no-app/issues)（[ADR-0012](adr/0012-github-issues-task-management.md)、[運用](ISSUES.md)、[引き継ぎ](HANDOFF.md)）。**

最終更新: 2026-12-13

## 現在のフェーズ
**M1（閲覧コア＋差別化UI）完了（2026-12-10、CI 4構成の受入テスト全緑。実機は未検証）**。M2・M3 の完了判定は [#109](https://github.com/yukinuma-cpu/pdf-no-app/issues/109)、R1 の実機受入は [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108)（[ROADMAP](ROADMAP.md)）。検証はクラウド CI のエミュレータ/シミュレータ中心（[ADR-0007](adr/0007-test-environment.md)）。

## ブランチ
| ブランチ | 内容 | 状態 |
|---|---|---|
| `develop` | 既定ブランチ・統合先 | D-020、D-021 |
| `main` | 検証済み統合 | M1 完了として develop をマージ（2026-12-10） |

worktree: p01/p02/p03/history/files/histui/viewer/wsrestore と wt-saf-recovery/wt-bookmarks/wt-ci-cache/wt-annot/wt-folders/wt-settle は統合済みで削除可。

## 完了
- [x] リポジトリ・ドキュメント一式・ADR 0001〜0007
- [x] OSS 調査（[OSS_RESEARCH](OSS_RESEARCH.md)、[research/](research/)）
- [x] core/pdfapp_core: 安全保存（故障注入）・DocumentSession 共有・**SQLite 閲覧履歴ストア**（タイムライン・カレンダー・検索・お気に入り・削除・保持期間・読書位置。17 テスト）
- [x] **P01** 描画比較 → 主描画 PDFium（ADR-0003）
- [x] **P02** 構造編集比較 → lopdf（ADR-0004）
- [x] **P03** Flutter + FRB 2.13.0 + pdfrx 3.5.0 + Rust コア。Android APK / iOS シミュレータビルド、エミュレータ（API 34）/ シミュレータ統合テスト緑（CI）
- [x] ワークスペースモデル（タブ・分割・フローティング、保存復元、上限なし）、ホームレイアウトのロジック
- [x] CI 修正（2026-12-09）: rusqlite 0.41（RUSTSEC-2026-0459 / CVE-2026-119375 対応、libsqlite3-sys 0.39.1）、MSRV 1.89、cross-mobile に NDK clang 設定、統合テストに timeout-minutes 45
- [x] オーナー方針の記録（D-006〜D-009）: ライセンス方向性、識別子 `jp.pdfnoapp.app`、Notion 共有メモリ、テスト環境
- [x] **P11 ファイルアクセス**（Android SAF 永続 URI・/proc/self/fd 読み取り・SHA-256 照合付き書き戻しと中断復旧 / iOS ブックマーク・NSFileCoordinator）。CI の file:// 経路統合テスト緑。ピッカー経由は RD-04/05
- [x] 識別子 `jp.pdfnoapp.app`・表示名「PDFのアプリ」（`tool/set_app_id.py` で変更可能）
- [x] **履歴画面**（タイムライン・カレンダー・検索・お気に入り・削除・記録停止・保存期間）と **ホーム実UI**（複数選択→タブ一括オープン、最近のファイル、カスタマイズ画面）。履歴から開くと前回ページ復元。履歴 DB が開けない場合はメモリ履歴で継続。CI（widget/統合テスト）緑
- [x] **ライセンス: Apache-2.0 採用**（オーナー決定、ADR-0008）。LICENSE・NOTICE・TRADEMARKS.md、サードパーティ一覧の自動生成（`tool/gen_third_party_licenses.py`、CI の生成後に照合）、アプリ内「ライセンス」画面。独自ライセンス案・CLA は不採用として記録

- [x] **M1 閲覧ツール**（ページジャンプ・テキスト検索・目次/PDF内リンク・サムネイル・テキスト選択コピー・全画面・テーマ システム/ライト/ダーク・ページ色反転）、閲覧位置の2秒デバウンス保存、**P04 非表示タブの休眠**。CI（widget/エミュレータ/シミュレータ統合テスト）緑
- [x] **ワークスペースの保存・復元**（タブ・分割・フローティング・ページ/倍率・フォーカス。workspace.json に原子的保存、開けない文書は除外して通知、ホームに「続きから」、設定で自動復元。復元文書の履歴記録は実際に開いた時点）。CI 緑
- [x] **M2 ページ編集 Rust 層**: `PdfEditor` trait（pdfapp_core）と `engine_lopdf`（lopdf 0.48.0）。回転・削除・並べ替え・白紙挿入・抽出・結合・原子的保存。削除等で Catalog/Info/AcroForm/しおり/注釈を保持し削除ページへの参照を除去。rust-core CI 緑（3 OS・deny・cross-mobile）
- [x] **M2 ページ整理 UI**（選択・回転・削除・並べ替え・白紙挿入・抽出・Undo/Redo、原本変更検知つき上書き、別名保存、書き出し、PDF 結合）。当時の CI は緑

- [x] **C6 ライブラリのファイル操作と画面**（PR #9）: アプリ専用領域でフォルダ整理、PDF のストリーミングコピー、移動失敗時の逆順ロールバック、確認付き削除。CI 緑
- [x] **印刷**（PR #1 A1）: 閲覧中 PDF を OS の印刷ダイアログへ。CI 緑。実機の印刷は未検証
- [x] **リンク引き継ぎ**（PR #3 A2）: 抽出・結合でリンク・名前付き宛先・アウトラインを保持、PageLabels 調整
- [x] **C1 書き戻しの復旧**（PR #2）: Android の SAF 書き戻しを状態ごとに CLEAR/RESTORE/NEEDS_REVIEW 判定（JUnit）、iOS は置換後の照合と候補一致時だけのロールバック（XCTest 4件、CI のシミュレータで緑）
- [x] **C5 しおり**（PR #5）: 履歴 DB v2 に bookmarks（空キー拒否、文書削除・全消去で連動削除、移行のロールバック試験）。しおり一覧画面。閲覧画面の追加ボタンは未接続
- [x] **A3 注釈の Rust コア**（PR #10）: `core/crates/annotations`。読み取り・追加・更新・削除、/AP /N 生成、読み込み時 SHA-256 による競合検知、署名付き PDF の検出。17 テスト。FRB と UI は未接続（M3）
- [x] **CI 改善**: Gradle キャッシュ（PR #11）、Android JUnit・iOS XCTest のネイティブ単体テスト（PR #2）、iOS 統合テストの settle 不安定を決定的カーソルで解消（PR #12）
- [x] **C4 Firebase Test Lab**（PR #4）・**C3 BrowserStack**（PR #8、手動起動のみ）
- [x] **main へ統合**（PR #14、M1 完了。2026-12-10）
- [x] **C7 閲覧画面のしおり**（PR #15）: ツールバーに「しおりを追加」「しおり一覧」。スマホ幅ではメニューに格納
- [x] **C2 保存安全策**（PR #16）: 中断した書き戻しが要確認なら編集を開始しない、電子署名付き PDF の警告、保存前に pdfrx でページ数を照合して失敗時は原本に触れず中止
- [x] **A4 注釈 API**（PR #17）: `AnnotationSession`（FRB）。平坦な `AnnotationDto` + `AnnotationSubtype`（freezed 不要）。エラーは `code: message`
- [x] iOS 統合テストの検索欄オープン後は settle せず欄の出現を待つ（PR #18）
- [x] **A5 注釈 UI 最小版**（PR #20、M3 着手）: 付箋・手書き（赤/青/黒）・一覧/削除。保存はページ整理と同じ前処理・保存前検証・書き戻し。署名付き PDF は開かない。回転ページは追加不可。RD-17
- [x] **A6 FreeText フォント**（PR #24）: ADR-0009 に沿って Noto Sans JP のサブセットを外観に埋め込み、字幅による折り返しと ToUnicode を追加
- [x] A6 の CI 修正（PR #24 内）: FreeText のフォント解析を subsetter と同じ skrifa 0.42.1 に統一し、テストの固定長チャンクを MSRV 1.89 対応の API に変更。依存・ライセンス一覧を更新。
- [x] **C9 注釈 UI にテキストとハイライト**（PR #25）: ドラッグ枠の FreeText（サイズ・色）、文字選択から行ごとのハイライト。文字のないページはハイライト無効
- [x] **C8 見開き表示**（PR #21）: 1ページ / 見開き / 見開き（表紙単独）。全タブ共通設定、切り替え後に現在ページへ戻す。左綴じのみ

- [x] **C10 注釈座標**: 継承されたページ境界と回転を取得し、付箋・手書き・FreeText・ハイライトの入力とプレビューを変換

- [x] **2026-12-11 統合分**（いずれも CI 全緑。実機は未確認）:
  - #29 C11 右綴じ見開き／#36 C12 綴じ方向の自動判定／#32 C13 注釈画面の拡大・パン／#40 C15 付箋の NoRotate
  - #30 CI の重複実行削減・統合テスト並列化（ADR-0010）／#31 R1a PDFium ライセンス照合／#34 X1 注釈の外部ビューア互換検査／#35 T1 Firebase Test Lab 実機の結合テスト
  - #33 A7 注釈の Undo 履歴／#42 C14 注釈画面の元に戻す・やり直しボタン
  - #37 F1 フォーム（AcroForm）コア／#39 F2 フォーム入力画面（MaxLen は Unicode スカラー数）
  - #38 P1 パスワード付き PDF の閲覧
  - #41 E1 ページの複製・分割・トリミング・サイズ変更
  - #43 X2 フォームの外部ビューア互換検査（pdf.js・Poppler・MuPDF・qpdf を CI で自動確認）
  - #44 並行開発ルール・CI 計測スクリプト
  - #45 S1 OS の共有シートで共有（RD-20）
  - #46 W1 ページ番号・テキスト透かし（新 crate `page_overlays`、RD-21）

- [x] **I1 画像↔PDF 変換**（#55）、**手書き署名**、**圧縮・画質調整**（UI は #68）。

## R1 の残作業

- R1 の実機受入・性能・ファイルアクセスは [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108)・[#174](https://github.com/yukinuma-cpu/pdf-no-app/issues/174)・[#141](https://github.com/yukinuma-cpu/pdf-no-app/issues/141)・[#107](https://github.com/yukinuma-cpu/pdf-no-app/issues/107)。
- CI 生成物、改善効果、iOS シミュレータの接続待ちは [#129](https://github.com/yukinuma-cpu/pdf-no-app/issues/129)・[#98](https://github.com/yukinuma-cpu/pdf-no-app/issues/98)・[#128](https://github.com/yukinuma-cpu/pdf-no-app/issues/128)。
- BrowserStack の Secretsは [#140](https://github.com/yukinuma-cpu/pdf-no-app/issues/140)。
- 識別子と独自ドメインの確定は [#133](https://github.com/yukinuma-cpu/pdf-no-app/issues/133)・[#138](https://github.com/yukinuma-cpu/pdf-no-app/issues/138)。
- 配布ビルドの監査と Android 起動の実機確認は [#95](https://github.com/yukinuma-cpu/pdf-no-app/issues/95)・[#207](https://github.com/yukinuma-cpu/pdf-no-app/issues/207)。

- [R1 必須の Issue](https://github.com/yukinuma-cpu/pdf-no-app/milestone/1) と [公開条件](RELEASE_READINESS.md) を参照。

## 広告の配置

[D-017](DECISIONS.md) により、ホーム画面のステータスバー直下・タイトル上に Anchored Adaptive Banner を配置する。バナーの下に余白と区切り線を設け、表示対象の間は読み込み前や失敗時も領域を予約する。ATT と購入後の扱いは [ホーム広告と購入](ARCHITECTURE.md#10-ホーム広告と購入)、受入は [実機チェックリスト](REAL_DEVICE_CHECKLIST.md) を参照。

## テスト環境（2026-12-10）
- GitHub Actions: ビルド・単体・エミュレータ/シミュレータ統合
- Firebase Test Lab（`pdf-app-testing`、Spark、WIF 認証）: Android/iOS 実機の自動テスト。2027-09-30 提供終了予定（[FIREBASE_TEST_LAB](FIREBASE_TEST_LAB.md)）
- BrowserStack: Firebase で検証できない項目。App Automate は無料 100 分、App Live は 1 端末 2 分

## CI と配布ビルドの変更

### iOS シミュレータの接続待ち

- 調査（2026-12-12）: develop と各 PR の直近 40 回の `flutter.yml` で、ios-integration の失敗は iPad 4 回・iPhone 1 回。いずれも 2 回の試行とも「Xcode build done」の後に最初のテストが始まらず、900 秒の打ち切りで終わっていた（約 36 分）。シミュレータのログでは Runner は起動して描画しており、flutter test がアプリに接続できていない（VM service 未接続）。取り消し 14 件は新しい push による concurrency の取り消しで、ハングではない。
- 初回試行では Xcode の初回ビルドが打ち切り時間 900 秒のうち最大 559 秒を使っていた。
- 対策:
  - 事前ビルドの手順を分け、初回ビルドを打ち切り時間から外した。
  - ビルド完了後 300 秒テストが始まらなければ打ち切って再試行する（従来は 900 秒待っていた）。試行全体の上限は 1200 秒、ジョブは 60 分。
  - テスト自体の失敗はハングと区別し、再試行しない。
  - `flutter test -v` の全ログを artifact（ios-simulator-logs）に残し、ハング時は接続まわりの行とプロセス一覧を表示する。
- 原因の調査は [#128](https://github.com/yukinuma-cpu/pdf-no-app/issues/128)、効果測定は [#98](https://github.com/yukinuma-cpu/pdf-no-app/issues/98)。

### 既定ブランチ変更と CI の起動条件

- #195（D-020）に対応し、既定ブランチ `develop` に合わせて CI の起動条件を整理した。
- `firebase-test-lab` と `release-audit` は `workflow_dispatch` でも起動できることをコメントに明記した。
- `testlab/**` と `release-audit/**` の push 起動は、既存の運用との互換性のために残した。
- `clean-build` の週次実行は既定ブランチを検証するため、3 か所の `ref` 指定を削除し、checkout の既定動作に任せた。

### CI キャッシュの保存

2026-12-12 の調査で、キャッシュの使用量が 13.4 GB に達し、このリポジトリの上限 10 GB を超えていた。その結果、次のことが起きていた。

1. PR や検証用ブランチのキャッシュが容量を使い、develop の Gradle キャッシュが追い出された。
2. 依存を Maven Central から何度も取得し直した。
3. HTTP 429 が 1 日に 5 回起きた。

2026-12-13 に、既定ブランチを develop に変更した（D-020）。これで、どのブランチからも develop のキャッシュを復元できる。保存は develop だけに集約する（Ente の warm-caches と RustDesk の vcpkg-cache-save と同じ型）。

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
  - 復元だけに切り替える作業は、キャッシュの定期準備（[#196](https://github.com/yukinuma-cpu/pdf-no-app/issues/196)）で行う。Ente の setup-flutter と同じく、`actions/cache/restore` と develop 限定の `actions/cache/save` に分ける

復元率・HTTP 429 の頻度・10 GB 枠の確認は [#192](https://github.com/yukinuma-cpu/pdf-no-app/issues/192)・[#98](https://github.com/yukinuma-cpu/pdf-no-app/issues/98)。

### CI のダウンロード再試行

- FRB 生成器 `2.13.0` のインストールに `CARGO_NET_RETRY=10` を設定し、Cargo が一時的と判定したネットワークエラーを最大 10 回再試行する。`--locked` で公開パッケージのロックファイルを使い、新規取得したレジストリの `.crate` は Cargo がインデックスの SHA-256 と照合し、不一致をエラーにする。[Cargo の再試行設定](https://doc.rust-lang.org/cargo/reference/config.html#netretry)、[`cargo install --locked`](https://doc.rust-lang.org/cargo/commands/cargo-install.html#manifest-options)、[レジストリのチェックサム](https://doc.rust-lang.org/cargo/reference/registry-index.html)、[Cargo の検証処理](https://doc.rust-lang.org/nightly/nightly-rustc/src/cargo/sources/registry/download.rs.html)
- `pdfium_dart` 0.4.4 の `hook/build.dart` は `https://github.com/bblanchon/pdfium-binaries/releases/download/chromium%2F8125/pdfium-<platform>-<arch>.tgz` から取得する。一時的な通信エラーや HTTP 408・429・5xx は 1・2・4 秒待って再試行する。取得後はアーカイブごとの固定 SHA-256 を展開前に検証し、期待値の欠落や不一致でビルドを失敗させる。展開先は `outputDirectoryShared/chromium_8125/<platform>-<arch>/<library>`（CI の復元先 `app/.dart_tool/hooks_runner/shared` 配下）。既存のライブラリは再検証なしで再利用する。iOS は `pdfium_flutter` の XCFramework を使う。新規取得の再試行と整合性検証は既にフックにあるため、CI の事前取得は追加しない。[pdfium_dart 0.4.4](https://pub.dev/packages/pdfium_dart/versions/0.4.4)
- Gradle の Maven リポジトリ取得には組み込みの再試行がある。公式ユーザーガイドでは `org.gradle.internal.repository.max.retries`、`org.gradle.internal.repository.initial.backoff`、`org.gradle.internal.http.connectionTimeout`、`org.gradle.internal.http.socketTimeout` を確認できなかったため、設定は追加しない。[Gradle の HTTP 再試行](https://docs.gradle.org/current/userguide/graph_resolution.html)、[システムプロパティ一覧](https://docs.gradle.org/current/userguide/build_environment.html)
- `.github/` の `curl` は BrowserStack の認証付き POST と Firebase Test Lab の認証付き GET に限られるため、再試行追加の対象外とした。[curl の再試行オプション](https://curl.se/docs/manpage.html#--retry-all-errors)

効果の確認は [#197](https://github.com/yukinuma-cpu/pdf-no-app/issues/197)。

### 正しさのテストと性能測定

通常の `cargo test` で、同じ入力を使って PDF の保存・再読み込み結果と履歴クエリの結果を検証する。`rust-core` の `core-perf` ジョブは release ビルドで性能測定を直列実行し、各測定の中央値・最小値・最大値をログに出す。従来の上限がある測定では、5 回の中央値が上限に達するとジョブが失敗する。

| crate | 性能測定に移したテスト | 入力 | 変更前の基準 | 変更後の基準 |
| --- | --- | --- | --- | --- |
| `annotations` | `huge_ink_10000_points_saves_within_one_second` | 1 ページ、10 ストローク、計 10,000 点 | 追加と保存が release で 1 秒未満、debug で 3 秒未満 | 同じ上限（中央値で判定） |
| `engine_lopdf` | `generated_300_page_timing` | 300 ページを逆順に並べ替え、先頭と末尾を 90 度回転 | 上限なし（読み込み、編集、アトミック保存と再読み込みを記録） | 上限なし（同じ 3 工程を記録） |
| `pdfapp_core` | `history_queries_10_000_opens` | 1,000 文書の閲覧履歴 10,000 件 | `timeline(None, 50)` と `calendar_month(2024, 6)` が各 100 ミリ秒未満 | 各 100 ミリ秒未満（クエリごとの中央値で判定） |

### CI の集約チェック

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

必須チェックへの指定と受入は [#199](https://github.com/yukinuma-cpu/pdf-no-app/issues/199)・[#200](https://github.com/yukinuma-cpu/pdf-no-app/issues/200)（D-021）。新しい検証ジョブは同じワークフローの `result.needs` に追加する。

### CI の変更範囲の観測

`flutter-app` の PR 実行で、`changes` が base と head の分岐点からの変更を読み、ログの
`CI_SELECTOR` とジョブサマリーの表に省略候補を記録する。改名は削除と追加として両パスを判定する。
候補は記録だけに使い、既存のジョブの実行条件と集約チェックを維持する。

| 変更範囲 | 省略候補 | 根拠 |
| --- | --- | --- |
| Android の起動画面 drawable XML・ランチャー mipmap PNG のみ | `ios`、`ios-integration`（iPhone・iPad） | iOS シミュレータ向けビルド、RunnerTests の書き戻し復旧 XCTest、iOS 上の FFI・安全保存の統合テストは、iOS の Runner と共通コードを使う。Android の res は使わない。 |
| iOS の AppIcon・LaunchImage の PNG のみ | `android`、`android-integration`（phone・tablet） | Android の debug APK ビルド・JUnit と、エミュレータ上の FFI・安全保存の統合テストは、Android のプロジェクトと共通コードを使う。iOS の asset catalog は使わない。 |
| その他（空の差分を含む） | なし | 保存処理、FRB、共通の Dart、依存、ワークフロー、複数領域や未知のパスを含む変更は全実行と判定する。 |

`analyze-test` は共通の Dart の整形・静的解析・単体テストと生成ライセンスの照合を行い、常に候補から外す。

推奨候補はログの観測に使用する。見逃しの集計と有効化の判断は [#200](https://github.com/yukinuma-cpu/pdf-no-app/issues/200)。集計には `tool/ci/selector_report.sh` を使う。

### Android release の起動確認

- 報告された例外は `androidx.startup.InitializationProvider` による `WorkDatabase` の初期化失敗。Room がリフレクションで呼ぶ `WorkDatabase_Impl` の引数なしコンストラクタを R8 full mode が削除した可能性が高い。最深部の例外と R8 出力が未確認のため、原因は推定。
- `pubspec.lock` の `google_mobile_ads` 9.2.0 は、プラグインの既定設定で `play-services-ads` 25.5.0 を宣言する。静的推定では `play-services-ads-api` 25.5.0 → `work-runtime` 2.7.0 → `room-runtime` 2.2.5 が候補。アプリ側で宣言する ML Kit のドキュメントスキャナ 16.0.0、日本語テキスト認識 16.0.2 も含めた release の依存解決結果は未確認。 [プラグインの build.gradle](https://github.com/googleads/googleads-mobile-flutter/blob/v9.2.0/packages/google_mobile_ads/android/build.gradle) · [Ads API の POM](https://dl.google.com/dl/android/maven2/com/google/android/gms/play-services-ads-api/25.5.0/play-services-ads-api-25.5.0.pom) · [WorkManager の POM](https://dl.google.com/dl/android/maven2/androidx/work/work-runtime/2.7.0/work-runtime-2.7.0.pom)
- AndroidX Room は新しい R8 full mode に対応するため、`RoomDatabase` 派生クラスの引数なしコンストラクタを明示的に保持する consumer rule を追加した。Room 2.7.0-beta01 のリリースノートには、別件として JVM artifact にもこの種のルールを同梱した修正がある。WorkManager と Room の依存関係は維持し、AndroidX の修正と同じ keep ルールを release の `proguard-rules.pro` で適用する。 [AndroidX の修正（b/347890178）](https://android.googlesource.com/platform/frameworks/support/+/e4765e38e27a3f4d86188b996df97a52403dff46%5E!/) · [Room リリースノート](https://developer.android.com/jetpack/androidx/releases/room#2.7.0-beta01) · [WorkManager リリースノート](https://developer.android.com/jetpack/androidx/releases/work)
- `release-audit` の Android ジョブが x86_64 の release split APK をアップロードする。後続ジョブが KVM を有効にした API 34 の x86_64 エミュレータに同じ APK をインストールし、Manifest の `jp.pdfnoapp.app/.MainActivity` を起動する。15 秒後に PID と起動後の crash バッファを確認し、起動失敗、プロセス終了、または `FATAL EXCEPTION` を検出した場合はログをエラー注釈に出して失敗させる。既存の配布物監査と D-019 の 64 bit 限定を維持する。

ARM64 実機での受入は [RD-43](REAL_DEVICE_CHECKLIST.md#rd-43-android-配布相当ビルドのコールドスタート) と [#207](https://github.com/yukinuma-cpu/pdf-no-app/issues/207)。

## 最新コミット

- develop は `b1f09b0`（PR #218）。main は `0ddb975`（PR #14、M1）。2026-12-13 にローカルのリモート追跡参照を確認。
