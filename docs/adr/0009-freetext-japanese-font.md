# ADR-0009: FreeText 注釈の日本語は同梱 OFL フォントをサブセット埋め込みする

- 状態: 承認（Claude 判断、2026-12-10）
- 日付: 2026-12-10

## 背景
M3 の FreeText 注釈（テキストボックス）で日本語を書き込み、他の PDF ビューア（Acrobat、iOS プレビュー、Chrome/PDFium）でも同じように表示させたい。注釈コア（`core/crates/annotations`、PR #10）は現在、日本語 FreeText の外観を埋め込みなしの Adobe-Japan1 CID フォントで作っている（[p05-annotations](../research/p05-annotations.md) §4.3、下表の案 A）。これを UI に出す前に方針を確定する。

比較した案（下調べ: Antigravity、2026-12-10）:

| 案 | 内容 | 判断 |
|---|---|---|
| A | 非埋め込みの標準 CJK フォント参照（`HeiseiKakuGo-W5` 等 + `UniJIS-UCS2-H`） | 不採用。Acrobat 以外（PDFium・iOS プレビュー）で欠落の恐れ。PDF/A 非準拠 |
| B | OFL フォント（Noto Sans JP）を同梱し、保存時に使用文字だけサブセット埋め込み | **採用** |
| C | 端末のシステムフォント（ヒラギノ等）を抽出して埋め込み | 不採用。iOS はファイル直接読込不可、OS バンドルフォントの再埋め込みの権利が不明確 |

## 決定
1. Noto Sans JP の静的 CFF OpenType（Sans2.004、SubsetOTF/JP） を 1 ウェイト（Regular）アプリに同梱する。OFL-1.1 の原文（OFL.txt）と著作権表示をアプリ内ライセンス画面と `tool/gen_third_party_licenses.py` の一覧に含める。フォントは改変せず同梱する（サブセットは生成 PDF 内でのみ作る）。
2. 保存時に FreeText で使った文字だけをサブセット化し、`Type0` / `CIDFontType0`（`Identity-H`、`FontFile3 /Subtype /CIDFontType0C`。サブセットの CFF charset で CID と GID を対応付ける）として埋め込む。`/W`（字幅）と `/ToUnicode` CMap を必ず付け、検索・コピーに使えるようにする。フォントにない文字は外観で全角の「？」に置換し、注釈の `/Contents` には原文を残す。
3. `/DA`・`/DR` だけに頼らず、`/AP /N` の外観ストリームを必ず生成する。行の折り返しは `/Rect` の幅で計算する。縦書きは対象外。
4. サブセット化には MIT/Apache-2.0 の Rust クレートを使う。第一候補は `subsetter`（Typst）、代替は `allsorts`。採用時に crates.io で最新版・ライセンス・保守状況・`cargo deny` の結果を確認し、OSS 台帳に記録する（下調べの版数は未確認）。
5. 英数字のみの FreeText も同じ経路で扱い、フォントの使い分けはしない（実装を 1 系統に保つ）。

## 影響・残課題
- 注釈コアの §4.3 の実装（案 A）を案 B に置き換える（タスク A6）。既存 PDF に入っている FreeText の読み取り・削除には影響しない。
- アプリサイズが数 MB 増える（Noto Sans JP の Regular を 1 ウェイト同梱）。広告・課金の方針には影響しない。
- 実機確認: 生成 PDF を Acrobat・iOS プレビュー・Chrome で開き、日本語が表示され検索・コピーできること（RD 項目を追加する）。
- 将来: 縦書き、太字・他書体、既存 FreeText の `/DA` に指定されたフォントの再利用。
