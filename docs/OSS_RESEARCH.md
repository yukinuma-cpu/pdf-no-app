# OSS 調査・再利用台帳（OSS_RESEARCH）

最終更新: 2026-12-09 / 状態: **調査中**

ルール
- README や過去の AI の調査結果を事実として扱わない。**ソースコード・LICENSE 原文・ビルド結果・テスト結果**で確認したものだけを「確認済」とする。
- 確認できなかったものは `未確認` と明記する。
- 調査用クローンはリポジトリ外（`../pdf-no-app-oss/`）。信頼しないデータとして扱い、そこから任意のビルドスクリプトを実行しない（実行する場合は lab の PoC として隔離環境/CI で行う）。

## 1. 候補の実在・更新状況（2026-12-09、GitHub API と shallow clone で確認）

| リポジトリ | 実在 | ライセンス（LICENSE原文） | 最終push | ★ | 調査時 HEAD |
|---|---|---|---|---|---|
| espresso3389/pdfrx | ○ | MIT | 2026-12-08 | 288 | a3c2ac71511f |
| ajrcarey/pdfium-render | ○ | API表示 NOASSERTION → 原文確認は §3 | 2026-12-06 | 733 | 96a0c474791 |
| LaurenzV/hayro | ○ | Apache-2.0（API） | 2026-12-07 | 912 | bcb55ec0088 |
| pdfium.googlesource.com/pdfium | ○（バイナリ配布 bblanchon/pdfium-binaries を調査） | BSD-3 系＋third_party（§3） | — | — | pdfium-binaries af6beb52e29 |
| J-F-Liu/lopdf | ○ | MIT | 2026-12-08 | 2303 | b3acd079ccf |
| qpdf/qpdf | ○ | Apache-2.0 | 2026-12-05 | 5648 | ef1d5e746ff |
| yfedoseev/pdf_oxide | ○ | MIT/Apache-2.0（ルートに両方） | 2026-12-08 | 1225 | a0dc2545596 |
| bzsanti/oxidizePdf | ○ | MIT（API） | 2026-12-08 | 200 | c6e2ba63583 |
| kent-tokyo/harumi | ○ | MIT/Apache-2.0（ルートに両方） | 2026-12-06 | 11 | 894838d7b0f |
| pdf-rs/pdf | ○ | MIT | 2026-12-02 | 1737 | db167649469 |
| storytold/pdfcraft | ○ | MIT/Apache-2.0 | 2026-12-08 | 22773 | 479fb61577d |
| camwooloo/Aurora-PDF | **×（404）** | — | — | — | 同名の別リポジトリは存在するが指示のものとは別物のため対象外 |
| JuanSoFly/Ferrous | ○ | MIT | 2026-12-08 | 15 | 4f35b717773 |
| rustpdf/rustpdf | **×（404）** | — | — | — | 代替として civilian7/rustpdf（MIT 表示）を調査 f2684e7dcfd |
| LaurenzV/krilla | ○ | Apache-2.0（API） | 2026-12-08 | 511 | 9a6052845fc |
| fschutt/printpdf | ○ | MIT | 2026-12-05 | 1200 | 8b3d5058fd9 |
| robertknight/ocrs | ○ | Apache-2.0（API） | 2026-12-01 | 1932 | c35641bbcd5 |
| kent-tokyo/ocrs-cjk | ○ | Apache-2.0（API） | 2026-06-26 | 3 | 2f72f76ac21 |
| fzyzcjy/flutter_rust_bridge | ○ | MIT | 2026-12-07 | 5506 | 721834210f6 |
| cunarist/rinf | ○ | MIT | 2026-11-22 | 2811 | 39c259b89a2 |
| bblanchon/pdfium-binaries | ○ | MIT（ビルドスクリプト。PDFium 本体は別） | 2026-12-08 | 1534 | af6beb52e29 |

（★・日付は 2026-12-09 時点の API 値。HEAD は shallow clone 時点。）

## 2. ソース調査（進行中）
Codex によるソースコード調査（描画系／構造編集・生成・OCR 系の 2 本）を実施中。結果は Claude がレビューのうえ本節と `docs/reviews/` に反映する。

## 3. 再利用台帳
（ソース確認後に記入。項目: リポジトリURL / バージョン・SHA / 対象ファイル / クレート・モジュール・関数 / 再利用方法 / 依存関係 / ライセンス / モバイル対応 / 採用理由 / 検証結果）
