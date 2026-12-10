# 進捗・再開情報（PROGRESS）

> 新しいセッションはここから読む。完了済み作業を繰り返さない。共有メモリ（重要事項のみ）は Notion「PDFアプリ開発構想」、正本はこのリポジトリ。

最終更新: 2026-12-10

## 現在のフェーズ
**M0 ほぼ完了 → M1（閲覧コア＋差別化UI）実装中**（[ROADMAP](ROADMAP.md)）。検証はクラウド CI のエミュレータ/シミュレータ中心（[ADR-0007](adr/0007-test-environment.md)）。

## ブランチ
| ブランチ | 内容 | 状態 |
|---|---|---|
| `develop` | 統合先 | 閲覧ツール・ライセンス・ワークスペース復元まで統合済み（CI 全ジョブ緑） |
| `main` | 検証済み統合 | Initial commit のまま（M1 完了時に develop をマージ予定） |

worktree: p01/p02/p03/history/files/histui/viewer/wsrestore は統合済みで削除可。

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
- [x] **ライセンス: Apache-2.0 採用**（オーナー決定、ADR-0008）。LICENSE・NOTICE・TRADEMARKS.md、サードパーティ一覧の自動生成（`tool/gen_third_party_licenses.py`、CI で最新性検査）、アプリ内「ライセンス」画面。独自ライセンス案・CLA は不採用として記録

- [x] **M1 閲覧ツール**（ページジャンプ・テキスト検索・目次/PDF内リンク・サムネイル・テキスト選択コピー・全画面・テーマ システム/ライト/ダーク・ページ色反転）、閲覧位置の2秒デバウンス保存、**P04 非表示タブの休眠**。CI（widget/エミュレータ/シミュレータ統合テスト）緑
- [x] **ワークスペースの保存・復元**（タブ・分割・フローティング・ページ/倍率・フォーカス。workspace.json に原子的保存、開けない文書は除外して通知、ホームに「続きから」、設定で自動復元。復元文書の履歴記録は実際に開いた時点）。CI 緑
- [x] **M2 ページ編集 Rust 層**: `PdfEditor` trait（pdfapp_core）と `engine_lopdf`（lopdf 0.48.0）。回転・削除・並べ替え・白紙挿入・抽出・結合・原子的保存。削除等で Catalog/Info/AcroForm/しおり/注釈を保持し削除ページへの参照を除去。rust-core CI 緑（3 OS・deny・cross-mobile）
- [x] **M2 ページ整理 UI**（選択・回転・削除・並べ替え・白紙挿入・抽出・Undo/Redo、原本変更検知つき上書き、別名保存、書き出し、PDF 結合）。FRB コード生成はクラウド（`.github/workflows/frb-codegen.yml`、作業ブランチで app/rust/src/api を変えて push すると生成物をコミット）。CI 緑

- [x] **C6 ライブラリのファイル操作と画面**: アプリ専用領域でフォルダ整理、PDF のコピー、確認付き削除を実装。ホーム本体への接続は変更範囲確認待ち。

## 未検証（完了扱いにしない）
- BrowserStack App Automate（C3）: iPhone/iPad を指定してホーム画面を確認する手動 XCUITest ワークフローを追加。macOS ビルド・BrowserStack へのアップロード・実機結果は未検証。
- 実機すべて（[REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md)）。C6 は RD-16。
- ファイルアクセスのピッカー経由操作・再起動後の再オープン・書き戻し（統合テストは file:// 経路のみ）
- モバイルでの描画速度・メモリ（P01 はデスクトップ代理値）
- iOS シミュレータ統合テストが「Xcode build done」後にアプリ接続待ちでハングすることがある（2026-12-09 に3回）。CI に起動完了待ち・15分打ち切り・シミュレータ再起動して再試行を入れて回避（再試行で緑）。根本原因は未特定

## 次に実行する具体的な作業
並行作業の担当と状態は [DELEGATION.md](DELEGATION.md)（正本）。
1. M1 受入: `feat/m1-acceptance` の CI（Android スマホ/タブレット緑、iOS 再実行中）が全緑になったら develop へマージ → M1 完了判定 → develop を main へマージ（force push なし）
2. PR レビューと統合: #1 印刷（Antigravity 修正中）、#2 書き戻し安全性（Codex が Android ビルド修正中）、#3 リンク引き継ぎ（Antigravity 修正中）、#4 Firebase Test Lab（iOS 実機の初回確認中）。C3 BrowserStack・C5 しおり・C6 フォルダ管理は Codex Cloud で実装中
3. #1 統合後: 見開き表示（`app/lib/ui/` を触るため印刷 PR の後）、閲覧画面へのしおり追加ボタンの組み込み
4. C1 統合後: C2（保存前の pdfrx 検証、起動時の復元確認 UI、署名付き PDF の警告）
5. 結合テストを Firebase Test Lab の実機（Android/iOS）で流す（C3 の androidTest ランナー統合後）
6. （R1 前）PDFium の Android/iOS アーカイブの licenses/ と third_party/pdfium-licenses/ の照合、主要画面のスクリーンショット取得
7. M3（注釈・手書き）の設計と PoC P05/P06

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
- develop: `f9d2f48`（閲覧ツール統合）
