# ライセンス方針（LICENSE_POLICY）

最終更新: 2026-12-09

前提: 広告・課金を伴う商用利用、App Store / Google Play での配布。プロジェクト自体のライセンスは **Apache-2.0**（D-005、[ADR-0008](adr/0008-project-license.md)）。既存 OSS のライセンスと著作権表示は変更せず維持し、NOTICE とアプリ内ライセンス画面（CI とリリースビルドで `tool/gen_third_party_licenses.py` を実行して生成）で表示する。

## 1. 採用区分

| 区分 | ライセンス | 扱い |
|---|---|---|
| 許可 | MIT, Apache-2.0, BSD-2/3-Clause, ISC, Zlib, BSL-1.0, Unicode-3.0 / Unicode-DFS-2016, CC0-1.0, Unlicense, MIT-0, OFL-1.1（フォントのみ） | 通常採用。NOTICE・著作権表示を同梱 |
| 要確認 | MPL-2.0 | ファイル単位コピーレフト。改変しない依存としての利用は可。改変する場合は相談 |
| 要相談 | LGPL-2.1/3.0 | iOS での静的リンク時の再リンク要件が実質困難。**原則不採用**、採用するなら相談 |
| 不採用 | GPL-2.0/3.0, AGPL-3.0, SSPL, 商用ライセンス（無償配布不可のもの）, 非商用限定（CC BY-NC 等） | 採用しない |
| 個別 | フォント, OCRモデル, テストPDF, 辞書データ | 個別に出典・ライセンスを記録（下記） |

## 2. 確認項目（各依存ごと）
1. 本体ライセンス（LICENSE ファイル原文で確認。GitHub API の表示を鵜呑みにしない）
2. 推移的依存（`cargo deny check licenses`、Dart は `flutter pub deps` + 各パッケージ LICENSE）
3. 同梱・vendored コード、生成コード、C/C++ 依存（PDFium の third_party 等）
4. 静的/動的リンク（iOS は実質静的または埋め込み framework）
5. フォント・OCRモデル・テストデータの出典
6. ストア配布条件（GPL系がストア規約と両立しない問題）
7. NOTICE・ライセンス文書のアプリ内表示（設定 > ライセンス）

## 3. 自動検査（CI）
- `cargo-deny`: licenses / bans / advisories / sources（設定 `deny.toml`）
- `cargo-about`: 第三者ライセンス一覧生成（アプリ内表示用）— M0 で導入検討
- `cargo-audit`（RustSec）: cargo-deny の advisories で代替可
- Dart: `flutter pub outdated` / OSV スキャナ（`osv-scanner`）を検討

## 4. コードの取り込み
ソースを部分的に取り込む場合は以下を必須とする。
- 取り込み元 URL・コミットSHA・ファイルパス・ライセンスを `third_party/<name>/SOURCE.md` に記録
- 元の著作権表示とライセンス文を保持
- [OSS_RESEARCH.md](OSS_RESEARCH.md) の再利用台帳に記載

## 5. テスト用PDF
- 自作（スクリプト生成）PDF を基本とする
- 外部コーパスは再配布可能なライセンスのもののみリポジトリに入れる。そうでないものは CI でダウンロードし、コミットしない
- 実在の利用者のPDF・個人情報を含むPDFは絶対にコミットしない
