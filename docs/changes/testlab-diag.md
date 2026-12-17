# Test Lab の Android 診断に失敗したテスト名を出す

- Firebase Test Lab の Android instrumentation 診断で、`AndroidRuntime` の起動ログが行数上限を占めて失敗したテストが分からなかった。`TestRunner: failed`・`AssertionError`・例外の行を拾うようにし、汎用の `AndroidRuntime` 行は拾わない（`FATAL EXCEPTION` は引き続き拾う）。
