# 埋め込まれていない CJK フォントの代替（#262）

## ARCHITECTURE

- PDFium は欧文の標準フォントを内蔵しているが、CJK の字形は持たない。PDF に埋め込まれていない日本語・中国語・韓国語フォント（例: ReportLab の `HeiseiKakuGo-W5`、Office の `MS-Mincho`）は、代替フォントを渡さないと文字が描画されない。
- `lib/pdf/font_fallback.dart` がアプリ全体で 1 つの `PdfFontManager` を持つ。不足フォントの名前と文字セットから言語（日・簡・繁・韓）と書体（明朝系・ゴシック系）を判定し、CJK と判定したものだけを代替する。欧文フォントは PDFium の内蔵代替に任せる。
- Android は端末の `/system/fonts` にある Noto CJK（無ければ DroidSansFallback）を使う。コレクションの先頭以外の言語の書体だけは、キャッシュに書き出したファイルを使う（`render-corpus.md` を参照）。
- iOS は `pdfnoapp/system_fonts` チャネルで、日本語はヒラギノ、韓国語は Apple SD Gothic Neo のファイルを CoreText から取得してそのまま登録する。中国語はアプリに同梱した Noto Sans SC / TC を使う（描画コーパスの変更断片 `render-corpus.md` を参照）。
- `PdfViewer` には `fontManager` を渡し、不足フォントの読み込み後に文書を開き直して再描画する。注釈・フォーム・ページ編集のプレビューと OCR が直接開く文書は `openPdfWithFonts` で同じマネージャーに関連付ける。フォントの登録はプロセス全体で共有されるため、それ以降に開く文書にも効く。

## CI

- `analyze-test` の `font_fallback_test.dart` が、フォント名と文字セットからの判定、欧文フォントを横取りしないこと、Android のフォントファイルの選択順と欠落時の扱いを確認する。

## REAL_DEVICE

- Android 実機（OPPO CPH1983 / Android 9）で、`HeiseiKakuGo-W5` を埋め込まずに使う ReportLab 製 PDF を開き、修正前は日本語が消え、修正後は表示されることをスクリーンショットで比較する。
- 日本語・中国語（簡体・繁体）・韓国語の未埋め込みフォントのテスト用 PDF を開き、文字が表示されることを確認する。
- iOS 実機でも同じ PDF を開き、文字が表示されることを確認する。
