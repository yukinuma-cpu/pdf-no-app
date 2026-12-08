# 進捗・再開情報（PROGRESS）

> 新しいセッションはここから読む。完了済み作業を繰り返さない。

最終更新: 2026-12-09

## 現在のフェーズ
**M0: 基盤・技術検証**（[ROADMAP](ROADMAP.md)）。P01・P03 は主要部分完了、P02・履歴ストアは実施中。

## ブランチ
| ブランチ | 内容 | 状態 |
|---|---|---|
| `develop` | 統合先 | docs・core・P01 統合済み |
| `poc/p03-build` | Flutter アプリ雛形・FRB・pdfrx・Flutter CI | CI ビルド緑。統合テストジョブ追加済み（結果待ち）→ 緑なら develop へ |
| `poc/p02-edit` | 構造編集ライブラリ比較（Codex） | 実行中 |
| `feat/history` | 閲覧履歴ストア（Rust/SQLite、Codex） | 実行中 |
| `main` | 検証済み統合 | Initial commit のまま（M0 完了時に develop をマージ予定） |

worktree: `../pdf-no-app-p01`（統合済み・削除可）, `../pdf-no-app-p02`, `../pdf-no-app-p03`, `../pdf-no-app-history`。

## 完了
- [x] リポジトリ確認・.gitignore 再構成・初期ドキュメント一式・ADR 0001/0002
- [x] OSS 候補の実在・ライセンス・更新状況確認、ソース調査第1回（[OSS_RESEARCH](OSS_RESEARCH.md)、[research/](research/)）
- [x] core/pdfapp_core: 安全保存（故障注入テスト）・DocumentSession 共有。Rust CI（3OS test、iOS/Android target check、cargo-deny）緑
- [x] **P01** 描画比較（lab/p01-render、Windows 代理測定）: 一般PDFで hayro/PDFium 一致率 92% → 主描画は PDFium（[RESULT](../lab/p01-render/RESULT.md)）
- [x] **P03（ビルド部分）**: Flutter + FRB 2.13.0 + pdfrx 3.5.0 + Rust コアで Android debug APK（3 ABI）と iOS シミュレータビルドが GitHub Actions で成功（2026-12-09）
- [x] ワークスペースモデル（タブ・分割・フローティング・保存復元、上限なし）＋ 単体テスト 9 件（ローカル flutter test 緑）
- [x] ADR-0003（PDFium / pdfrx 所有・A案、暫定）、ADR-0005（FRB 2.13.0）

## 未検証（完了扱いにしない）
- 実機での起動・描画・FFI（エミュレータ/シミュレータ統合テストは CI に追加済み、結果待ち）
- モバイルでの描画速度・メモリ（P01 はデスクトップ代理値のみ）
- 低 SSIM ページの目視確認（PDFium と hayro のどちらが正しいか）

## 次に実行する具体的な作業
1. P03 統合テスト（Android エミュレータ / iOS シミュレータ）の結果確認 → 緑なら `poc/p03-build` を develop へマージ
2. P02 の結果レビュー → ADR-0004（構造編集ライブラリ）
3. 履歴ストアのレビュー → develop へ統合 → FRB で公開し履歴画面（時系列・カレンダー）を実装
4. P11: Android SAF 永続 URI 権限 / iOS security-scoped bookmark（file_picker はキャッシュコピーのパスを返すため、履歴からの再オープンには不十分の可能性 → 調査）
5. P04: ビューごとのページ・倍率を pdfrx の PdfViewerController と同期、非表示タブの休眠
6. ホーム画面カスタマイズ（項目の追加・削除・並べ替え）
7. ライセンス: pdfrx の hook は PDFium の licenses/ を同梱しない → アプリ内ライセンス表示に PDFium third_party 通知（agg23, freetype, harfbuzz, icu, lcms, libjpeg_turbo, libopenjpeg, libpng, abseil, dragonbox, fast_float, highway, llvm-libc 等）を含める工程を作る

## 問題・未解決
- Notion「PDFアプリ開発構想」は接続中の Notion で検索ヒットなし（2026-12-09）。オーナーに所在確認が必要
- プロジェクトライセンス未決定（オーナー判断）
- bundle id / applicationId は暫定 `io.github.yukinumacpu.pdf_no_app`（ストア登録前にオーナー確認）
- APK に `libVkLayer_khronos_validation.so`（15MB, debug 用）が入っている。release ビルドでの有無を確認する

## 最新コミット
- develop: `39a5525`（P01 統合）
- poc/p03-build: CI 統合テスト追加コミット
