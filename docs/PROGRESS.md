# 進捗・再開情報（PROGRESS）

> 新しいセッションはここから読む。完了済み作業を繰り返さない。共有メモリ（重要事項のみ）は Notion「PDFアプリ開発構想」、正本はこのリポジトリ。
>
> **2026-12-12 から残作業の正本は [GitHub Issues](https://github.com/yukinuma-cpu/pdf-no-app/issues)（[ADR-0012](adr/0012-github-issues-task-management.md)、[運用](ISSUES.md)、[引き継ぎ](HANDOFF.md)）。** 下の「次に実行する具体的な作業」「未検証」「問題・未解決」は移行時点の記録で、対応する Issue は [ISSUES.md の対応表](ISSUES.md#既存のタスク一覧と-issue-の対応表) にある。

最終更新: 2026-12-11

## 現在のフェーズ
**M1（閲覧コア＋差別化UI）完了（2026-12-10、CI 4構成の受入テスト全緑。実機は未検証）→ M2 仕上げ・M3 着手**（[ROADMAP](ROADMAP.md)）。検証はクラウド CI のエミュレータ/シミュレータ中心（[ADR-0007](adr/0007-test-environment.md)）。

## ブランチ
| ブランチ | 内容 | 状態 |
|---|---|---|
| `develop` | 統合先 | PR #1〜#12 を統合済み（2026-12-10）。develop `a57eb90` の flutter-app CI（Android phone/tablet・iPhone・iPad）と rust-core が全緑 |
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

## 未検証（完了扱いにしない）
- ADR-0011 の生成物移行を実装。CI の Linux/macOS で生成、バイナリのキャッシュ、ジョブ時間、artifact を確認する。
- 原点ずれ・回転ページでの注釈配置（RD-17）
- 共有（RD-20）、ページ番号・透かしの外部ビューア表示（RD-21）
- CI 改善前後の比較（`tool/ci_metrics.py`、2026-12-18 頃に ADR-0010 へ）
- BrowserStack App Automate（C3）: iPhone/iPad を指定してホーム画面を確認する手動 XCUITest ワークフローを追加。macOS ビルド・BrowserStack へのアップロード・実機結果は未検証（オーナーによる Secrets 登録待ち）
- FreeText 注釈の外部ビューアでの表示・検索・コピー（RD-18）
- 印刷の実機動作、しおり・ライブラリの実機（RD-16）
- 実機すべて（[REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md)）。C6 は RD-16。
- ファイルアクセスのピッカー経由操作・再起動後の再オープン・書き戻し（統合テストは file:// 経路のみ）
- モバイルでの描画速度・メモリ（P01 はデスクトップ代理値）
- iOS シミュレータ統合テストが「Xcode build done」後にアプリ接続待ちでハングすることがある（2026-12-09 に3回）。CI に起動完了待ち・15分打ち切り・シミュレータ再起動して再試行を入れて回避（再試行で緑）。根本原因は未特定

## 次に実行する具体的な作業
並行作業の担当と状態は [DELEGATION.md](DELEGATION.md)（正本）。D-015（2026-12-11）により M3 までの主要機能を完成させて R1 を行う。残作業の区分は [RELEASE_READINESS.md](RELEASE_READINESS.md)（必須／推奨／公開後／ユーザーの判断・操作）。以下を並行で進める。
1. 機能開発（必須）: ツールバーのカスタマイズ（`feat/toolbar-customize`）、下線・取り消し線の作成 UI（`feat/annot-markup`）、ペン・ハイライトのプリセット（#75）、ホームのライブラリ導線（#80）。
2. 操作性・安定性: iPhone 実機のパスワード入力テスト修正（#79、実機で成功確認済み）、クラッシュ後の原本保護・復旧の確認。
3. 実機検証: Firebase Test Lab（Android タブレットは 2026-12-12 に再実行）、差別化要素（タブ・分割表示・ツールバー・注釈・ホームのカスタマイズ）と必須 RD の確認。
4. 広告・課金（D-016）: テスト用 ID でホームのバナー、広告削除（永久・買い切り 100 円、購入復元）と応援課金（消費型・複数回・特典なし）を `in_app_purchase` で実装（本番 ID・商品登録・価格はオーナー作業）。
5. ストア公開準備: release ビルド点検 CI（`ci/release-audit`）、ライセンス同梱、プライバシーポリシー・ストア開示、掲載文・スクリーンショット。
6. 推奨（間に合えば R1）: 図形・矢印・スタンプの基本形、基本カメラスキャン、基本 OCR（D-014 範囲）。

## 問題・未解決
- 識別子 `jp.pdfnoapp.app`: ストア初回登録前にオーナーが最終確定（App Store Connect / Play Console での登録可否はオーナーのアカウントでのみ確認可能）
- ドメイン `pdfnoapp.jp` は未登録の模様（取得するかはオーナー判断・費用発生）
- APK に `libVkLayer_khronos_validation.so`（15MB, debug 用）。release ビルドでの有無を確認
- 広告位置: Notion では「タイトル横のバナー優先」、P13 調査の暫定案は「AppBar 直下」。R1 前に実装案を比較してオーナーに確認

## テスト環境（2026-12-10）
- GitHub Actions: ビルド・単体・エミュレータ/シミュレータ統合
- Firebase Test Lab（`pdf-app-testing`、Spark、WIF 認証）: Android/iOS 実機の自動テスト。2027-09-30 提供終了予定（[FIREBASE_TEST_LAB](FIREBASE_TEST_LAB.md)）
- BrowserStack: Firebase で検証できない項目。App Automate は無料 100 分、App Live は 1 端末 2 分

## 最新コミット
- develop: PR #46 統合後（2026-12-11）。main: `0ddb975`（M1）
