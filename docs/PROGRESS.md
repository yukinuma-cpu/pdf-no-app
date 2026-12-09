# 進捗・再開情報（PROGRESS）

> 新しいセッションはここから読む。完了済み作業を繰り返さない。共有メモリ（重要事項のみ）は Notion「PDFアプリ開発構想」、正本はこのリポジトリ。

最終更新: 2026-12-09（夕方）

## 現在のフェーズ
**M0 ほぼ完了 → M1（閲覧コア＋差別化UI）実装中**（[ROADMAP](ROADMAP.md)）。検証はクラウド CI のエミュレータ/シミュレータ中心（[ADR-0007](adr/0007-test-environment.md)）。

## ブランチ
| ブランチ | 内容 | 状態 |
|---|---|---|
| `develop` | 統合先 | ファイルアクセス・識別子変更・履歴画面/ホーム実UI まで統合済み（CI 全ジョブ緑） |
| `feat/viewer` | M1 閲覧機能（検索・目次・サムネ・テキスト選択・全画面・ダーク/反転）＋P04 非表示タブ休眠・位置の定期保存（Codex 実行中） | 実装中 |
| `main` | 検証済み統合 | Initial commit のまま（M1 完了時に develop をマージ予定） |

worktree: `../pdf-no-app-viewer`（feat/viewer）。p01/p02/p03/history/files/histui は統合済みで削除可。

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
- [x] ライセンス調査（[research/2026-12-09-project-license.md](research/2026-12-09-project-license.md)）: 既存ライセンスでは要件を満たせず、独自 Source-Available 案＋CLA を DRAFT 作成。外部 PR は CLA 整備まで取り込まない

## 未検証（完了扱いにしない）
- 実機すべて（[REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md)）
- ファイルアクセスのピッカー経由操作・再起動後の再オープン・書き戻し（統合テストは file:// 経路のみ）
- モバイルでの描画速度・メモリ（P01 はデスクトップ代理値）
- iOS シミュレータ統合テストが「Xcode build done」後にアプリ接続待ちでハングすることがある（2026-12-09 に3回）。CI に起動完了待ち・15分打ち切り・シミュレータ再起動して再試行を入れて回避（再試行で緑）。根本原因は未特定

## 次に実行する具体的な作業
1. `feat/viewer`（Codex 実行中）のレビュー → CI → develop へ統合
2. ライセンス独自案をオーナー最終確認に回す（LICENSE ファイルは承認まで作らない）
3. ライセンス表示画面（PDFium third_party 通知を含む）と NOTICE 生成工程
4. CI に主要画面のスクリーンショット取得とアーティファクト保存、画面サイズ・OS バージョンのマトリクス（週次）
5. ワークスペース（開いているタブ・分割）の保存と次回起動時の復元
6. M1 受入テスト項目の整理（エミュレータ/シミュレータ）→ M1 完了判定 → main へマージ
7. M2（ページ編集）: lopdf アダプター crate（engine_lopdf）と PdfEditor trait、FRB 公開、ページ操作 UI

## 問題・未解決
- プロジェクトライセンス: 方向性は決定（D-006）、正式文面はオーナー最終確認待ち
- 識別子 `jp.pdfnoapp.app`: ストア初回登録前にオーナーが最終確定（App Store Connect / Play Console での登録可否はオーナーのアカウントでのみ確認可能）
- ドメイン `pdfnoapp.jp` は未登録の模様（取得するかはオーナー判断・費用発生）
- APK に `libVkLayer_khronos_validation.so`（15MB, debug 用）。release ビルドでの有無を確認
- 広告位置: Notion では「タイトル横のバナー優先」、P13 調査の暫定案は「AppBar 直下」。R1 前に実装案を比較してオーナーに確認

## 最新コミット
- develop: `4a7a56e`（履歴画面統合）以降
