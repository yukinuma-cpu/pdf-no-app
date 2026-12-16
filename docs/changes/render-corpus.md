## ARCHITECTURE
「テスト」に追記。描画コーパス（`tool/fixtures/render_corpus/`）は日中韓・英の CID 非埋め込み、サブセット埋め込み、全埋め込み、Word/Excel（LibreOffice）、LaTeX（upLaTeX）、Chromium、縦書きの PDF を CI（`render-corpus.yml`、Ubuntu 24.04）で生成する。Poppler と MuPDF の基準描画を相互に照合し、タイル・領域・文字単位のインク量をマニフェストに記録する。
アプリの描画との比較では、文字単位の存在判定で文字欠落を検出する。基準生成時に `mutool draw -F stext` から各文字の枠を取り、各枠に基準の 20% 以上のインクがあれば「文字あり」とする。代替フォントの太さや字形の差はこの判定に影響しない。タイル・領域の閾値は欠落検出のために緩めない。

## REAL_DEVICE
- 実機（ADB）で文字単位の判定（`glyph_check.py`）を使い、修正前の APK で日本語・中国語・韓国語の文字欠落が検出され、修正後は全文字が「あり」と判定されることを確認する。代替フォントの太さの差は、フォント別のインク比として別に記録する。
- 結合テスト（Android / iOS の両方）に `render_corpus_test` を追加。Poppler・MuPDF の参照画像と比べ、アプリの PDFium と OS のフォントによる描画を文字単位で照合する。参照データ `app/integration_test/render_corpus_data.g.dart` は render-corpus ワークフローの成果物から作る（PDF と参照値は同じ実行の出力。1 MiB を超えるフィクスチャは含めない）。

- iOS 18 以降、中国語のシステムフォント（PingFang）は FreeType では読めない独自形式（`hvgl`）になり、未埋め込みの中国語の PDF の文字が表示されなかった（簡体字は全て、繁体字は一部）。そのような書体は、CoreText が描く字形の輪郭から標準の TrueType を組み立て、キャッシュに保存して PDFium に渡す（フォントを同梱・ダウンロードしないため、アプリの容量は増えない）。
