## ARCHITECTURE
「ネイティブ編集（Rust）」に追記。作業ディレクトリを指定せずに開く注釈・編集セッションは、Rust の `std::env::temp_dir()` 配下を作業場所にする。Android ではこれが `/data/local/tmp`（アプリから書き込めない）になるため、`MainActivity` の起動時に `TMPDIR` をアプリのキャッシュディレクトリに設定する。

## REAL_DEVICE
- Android 実機で、外部アプリから開いた PDF の「注釈」を開き、編集画面が表示されることを確認する（修正前は「注釈を保存できませんでした。」で失敗）。
- Android 実機で、フォーム入力と OCR の保存が失敗しないことを確認する。