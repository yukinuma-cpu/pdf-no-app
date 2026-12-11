# ADR-0008: プロジェクトライセンスは Apache-2.0

- 状態: 承認（オーナー決定 2026-12-09）
- 日付: 2026-12-09

## 背景
当初は再配布を禁じる Source-Available の独自ライセンスを検討した（[調査](../research/2026-12-09-project-license.md)：既存ライセンスでは要件を満たせず独自案＋CLA を草案化）。オーナーは、改変・再配布・商用利用が許可されることを理解したうえで、標準の Apache License 2.0 を採用すると決定した。

## 決定
1. リポジトリ直下の `LICENSE` は Apache License 2.0 の標準原文（https://www.apache.org/licenses/LICENSE-2.0.txt 、SHA256 cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30）を改変せずに置く。Cargo の `license = "Apache-2.0"` を設定する。
2. `NOTICE` に本体の著作権表示とサードパーティ表示の所在を書く。既存 OSS のライセンス・著作権表示は変更せず維持する。
3. サードパーティライセンス一覧は `tool/gen_third_party_licenses.py` で生成する（Rust: cargo metadata で Android/iOS ターゲットの通常依存を列挙し原文を連結、PDFium: `third_party/pdfium-licenses/`）。Dart/Flutter パッケージは Flutter の LicenseRegistry が自動収集する。アプリ内「ライセンス」画面（showLicensePage）で全て表示する。CI（flutter-app の analyze-test）で `--check` を実行し、依存更新時の更新漏れを検出する。
4. 名称「PDFのアプリ」・ロゴ・アイコンは Apache-2.0 の対象外（第6条）とし、[TRADEMARKS.md](../../TRADEMARKS.md) で別管理する（D-010）。
5. コントリビューションは Apache-2.0 第5条（inbound = outbound）で受け付ける。独自ライセンス案と CLA は不採用。

## 影響・残課題
- GitHub ではライセンスが Apache-2.0 と表示される見込み（未確認）。
- R1 前: PDFium の Android/iOS 各アーカイブの licenses/ と `third_party/pdfium-licenses/`（Windows 版から取得）の一致確認、広告・課金 SDK 追加時のライセンス確認、ストア掲載情報へのライセンス記載。

## 運用補足（ADR-0011）

同梱一覧は CI とリリースビルドで生成し、`analyze-test` の `--check` は生成済みファイルと依存からの再計算結果を照合する。
