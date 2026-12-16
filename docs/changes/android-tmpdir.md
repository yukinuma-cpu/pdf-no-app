## ARCHITECTURE
「ネイティブ編集（Rust）」に追記。Android では Rust の `std::env::temp_dir()` が `/data/local/tmp`（アプリから書き込めない）を返すため、`MainActivity` の起動時に `TMPDIR` をアプリのキャッシュディレクトリに設定する。作業ディレクトリを指定せずに開く注釈・編集セッションと `tempfile::tempdir()` を使う処理（圧縮・面付け・OCR など）はこの設定に依存する。

## REAL_DEVICE
- Android 実機で、外部アプリから開いた PDF の「注釈」を開き、編集画面が表示されることを確認する（修正前は「注釈を保存できませんでした。」で失敗）。
- Android 実機で、ファイルサイズ圧縮・OCR の保存・フォーム入力を開き、失敗しないことを確認する。