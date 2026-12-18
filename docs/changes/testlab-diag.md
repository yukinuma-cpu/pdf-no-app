# Test Lab の Android 診断に失敗したテスト名を出す

- Firebase Test Lab の Android instrumentation 診断で、`AndroidRuntime` の起動ログが行数上限を占めて失敗したテストが分からなかった。`TestRunner: failed`・`AssertionError`・`SystemPickerTest` / `EdgeSwipeTest` が失敗時に出す画面のダンプを拾うようにし、汎用の `AndroidRuntime` 行は拾わない（`FATAL EXCEPTION` は引き続き拾う）。
- 2026-12-17 の実機実行（Pixel 系スマホ・タブレット、ja_JP）では 37 件中 35 件が合格。失敗は CI エミュレータ向けの UI 自動操作テスト 2 件で、`SystemPickerTest` はホーム画面に「PDFを開く」が 60 秒以内に見つからず失敗した。原因は次回の実機実行でダンプを見て調べる。
