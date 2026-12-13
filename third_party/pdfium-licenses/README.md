# PDFium ライセンス原文

出典: bblanchon/pdfium-binaries chromium/8125 の `licenses/`（pdfium-win-x64.tgz、SHA256 9a964261760cff52570aabf038ab346d3a5034dd8b30d0d5fe8861235d356b8b、2026-12-09 取得）。
pdfrx 3.5.0 が Android/iOS で同梱する PDFium と同じ chromium/8125。

2026-12-11 に Android 4 種・iOS 5 種のアーカイブと照合した（[記録](../../docs/research/2026-12-11-pdfium-license-check.md)）。Android 版にだけ含まれる `catapult.txt`・`cpu_features.txt`・`libunwind.txt` を pdfium-android-arm64.tgz から追加した（4 種の Android アーカイブで同一内容）。iOS 版の `pdfium.txt` は行頭の `// ` の有無だけが異なり、条文は同じ。
`tool/gen_third_party_licenses.py` が app/assets/licenses/pdfium.txt にまとめ、アプリ内ライセンス画面で表示する。
