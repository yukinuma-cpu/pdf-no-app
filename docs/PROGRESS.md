# 進捗・再開情報（PROGRESS）

> 新しいセッションはここから読む。完了済み作業を繰り返さない。共有メモリ（重要事項のみ）は Notion「PDFアプリ開発構想」、正本はこのリポジトリ。

最終更新: 2026-12-09（午後）

## 現在のフェーズ
**M0 ほぼ完了 → M1（閲覧コア＋差別化UI）実装中**（[ROADMAP](ROADMAP.md)）。検証はクラウド CI のエミュレータ/シミュレータ中心（[ADR-0007](adr/0007-test-environment.md)）。

## ブランチ
| ブランチ | 内容 | 状態 |
|---|---|---|
| `develop` | 統合先 | P01/P02/P03・履歴ストア・CI 修正 統合済み |
| `feat/file-access` | ネイティブのファイルアクセス（Android SAF / iOS ブックマーク、Codex 実装・Claude レビュー済み） | push 済み、Flutter CI 結果待ち → 緑なら develop へ |
| `main` | 検証済み統合 | Initial commit のまま（M0 完了時に develop をマージ予定） |

worktree: `../pdf-no-app-files`（feat/file-access）。p01/p02/p03/history は統合済みで削除可。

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

## 未検証（完了扱いにしない）
- 実機すべて（[REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md)）
- ファイルアクセスのピッカー経由操作・再起動後の再オープン・書き戻し（統合テストは file:// 経路のみ）
- モバイルでの描画速度・メモリ（P01 はデスクトップ代理値）
- iOS シミュレータ統合テストが 2026-12-09 に 2.5 時間ハング（原因不明、ログ取得前に取消）。再発時は timeout 後のログで調査

## 次に実行する具体的な作業
1. `feat/file-access` の Flutter CI 確認 → 緑なら develop へマージ
2. 識別子を `jp.pdfnoapp.app` に変更（ADR-0006、Android/iOS 統一、1 か所で変更可能に）
3. ライセンス調査（Codex 実行中 → `docs/research/2026-12-09-project-license.md`）をレビューし、独自ライセンス案をオーナー最終確認に回す（LICENSE ファイルは承認まで作らない）
4. 履歴を FRB で公開 → 履歴画面（時系列・カレンダー・検索・削除・記録停止）を実 UI として実装、ファイルアクセスとつないで履歴から再オープン
5. ホームを実 UI 化: 「ファイルを開く（複数選択・一括オープン）」「最近のファイル」、カスタマイズ画面（追加・削除・並べ替え・保存）
6. P04: 非表示タブの休眠、ビュー状態の同期
7. 閲覧機能の残り（M1）: 検索・サムネイル・目次・テキスト選択・ダーク・全画面
8. ライセンス表示画面（PDFium third_party 通知を含む）
9. CI に主要画面のスクリーンショット取得とアーティファクト保存を追加

## 問題・未解決
- プロジェクトライセンス: 方向性は決定（D-006）、正式文面はオーナー最終確認待ち
- 識別子 `jp.pdfnoapp.app`: ストア初回登録前にオーナーが最終確定（App Store Connect / Play Console での登録可否はオーナーのアカウントでのみ確認可能）
- ドメイン `pdfnoapp.jp` は未登録の模様（取得するかはオーナー判断・費用発生）
- APK に `libVkLayer_khronos_validation.so`（15MB, debug 用）。release ビルドでの有無を確認
- 広告位置: Notion では「タイトル横のバナー優先」、P13 調査の暫定案は「AppBar 直下」。R1 前に実装案を比較してオーナーに確認

## 最新コミット
- develop: `72bddce`（方針記録）
- feat/file-access: `2dab043`
