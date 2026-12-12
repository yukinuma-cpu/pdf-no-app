# テスト用PDFコーパスの規約

1. 原則として**スクリプトで自作した PDF** を使う（`lab/corpus/gen/`）
2. 外部PDFは再配布可能なライセンスのもののみコミット可。出典・ライセンスを `SOURCES.md` に記録
3. 再配布不可・ライセンス不明のものはダウンロードスクリプトのみコミットし、ファイルは `.gitignore` 対象の場所に置く
4. 利用者の実PDF・個人情報を含むPDFは絶対にコミットしない

## 壊れた PDF の試験コーパス（#147）

壊れた PDF・悪意のある PDF は `core/crates/robustness` のコードで毎回生成する（ファイルはコミットしない）。手元に書き出すには `core/` で `cargo run -p robustness --example corpus -- dump <出力先>`、各操作の時間を見るには `cargo run --release -p robustness --example corpus -- time [名前の一部]`。
