# ADR-0007: テスト環境（クラウド CI・エミュレータ/シミュレータ中心）

- 状態: 承認
- 日付: 2026-12-09

## 背景
オーナー方針（D-009）: 当面は物理端末でなく Android エミュレータ / iOS シミュレータで開発・検証する。ローカル PC は Windows・Core i7 第11世代・RAM 8GB で、Flutter/Rust ビルドやエミュレータの同時実行は避けたい。実際、ローカルでの `flutter test` が `Could not start thread DartWorker` で、`gh`/`git` がページングファイル不足で失敗している（2026-12-09）。

## 決定
1. **ビルド・UI テストは GitHub Actions を正とする**（公開リポジトリのため標準ランナーは無料枠）。
   - Ubuntu: Rust test・clippy・cargo-deny、Flutter analyze/widget test、Android APK、Android エミュレータ統合テスト（KVM）。
   - macOS: iOS シミュレータビルド・統合テスト、Rust の iOS/Android クロスチェック。
2. **ローカルで実行してよいもの**: 軽量な `cargo test` / `cargo clippy`（core のみ、他の重い処理と同時に走らせない）、`dart format` / `dart analyze`、ドキュメント作業。**ローカルで実行しないもの**: `flutter build`、`flutter test`（統合テスト含む）、エミュレータ。委譲先（codex 等）への指示にも明記する。
3. **テストの層**
   - Rust: ユニット・統合テスト（`core/`）。異常入力・ファズ的入力（壊れた PDF、巨大・深いネスト）を含める。
   - Flutter: Widget テスト（ロジック・画面）、Integration テスト（エミュレータ/シミュレータで FFI・保存・画面操作）。
   - スクリーンショット: 統合テストで主要画面を撮影し、CI アーティファクトとして保存して UI 崩れを確認する。
   - 画面サイズ・OS バージョン: Android は API 34 を常時、API 26/30・タブレット相当は週次/リリース前のマトリクス。iOS は最新シミュレータ（iPhone/iPad）を常時。
4. **CI 時間の節約**: パスフィルタ、`concurrency` による古い実行の取消、重いマトリクスは `workflow_dispatch`/スケジュール実行に分離、ジョブに `timeout-minutes` を必ず付ける。
5. **実機検証が必要な項目は [REAL_DEVICE_CHECKLIST](../REAL_DEVICE_CHECKLIST.md) で別管理**し、シミュレータで成功しても「実機検証済み」と書かない。
6. 有料のクラウド端末サービス（Firebase Test Lab の有料枠、BrowserStack 等）は使用前にオーナー承認を取る。無料枠の範囲で使う場合も事前に記録する。

## 影響
- ローカルでは結果を即時に得にくいため、CI 待ちの間は独立した別作業（ドキュメント、Rust コア）を並行する。
