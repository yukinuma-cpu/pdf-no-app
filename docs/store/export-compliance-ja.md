> **下書き・未提出（2026-12-12）**
>
> これは暗号化輸出申告の技術資料案で、法的分類・申告結果を確定するものではありません。App Store Connect への回答や資料提出は行っていません。
>
> **本人の判断・操作が必要な項目**
> - 配布国（フランスを含むか）と Apple / Google のアカウント設定
> - 暗号の分類・免除該当性に基づく最終申告、必要資料の提出
>
> D-017 は現ブランチの `docs/DECISIONS.md` に見当たらず、本資料では内容を推定していません。

> **2026-12-15 確定事項**
> - 初回リリースはフランスと中国本土で配信しない（App Store Connect に設定済み）。
> - `ITSAppUsesNonExemptEncryption = false`。業界標準の暗号のみを使い、フランスで配信しないため、提出する書類はない。
> - 米国の年次自己分類報告は不要。15 CFR 740.17(e)(3) の対象は、マスマーケット暗号のコンポーネントなどに限られる。
> - 根拠は [docs/changes/export-compliance-key.md](../changes/export-compliance-key.md)。以下の本文は 2026-12-12 時点の下書き。

# 暗号化の輸出申告 技術資料（下書き）

## 1. 対象と確認済みの暗号機能

| 用途 | 実装・ライブラリ | 暗号の内容 |
|---|---|---|
| パスワード付き PDF の閲覧 | Flutter `pdfrx` 3.5.0 と PDFium 系エンジン。現ブランチの `app/pubspec.lock` で `pdfrx_engine` 0.10.6 を確認 | 入力 PDF の規格・セキュリティ辞書に従い PDFium が復号する。閲覧対象ファイルごとに暗号方式が異なり得る。依存 lock から同梱 PDFium の正確なビルド・暗号実装版は特定できていない。 |
| パスワード付き PDF の保存 | Rust `engine_lopdf`。`lopdf` 0.48.0（`core/Cargo.lock`）の `EncryptionVersion::V5` と `Aes256CryptFilter` を使用 | PDF Standard Security Handler Revision 6（R6）、AES-256 による PDF オブジェクト暗号化。長いパスワード用 R6 資格情報生成には RFC 4013 SASLprep、SHA-256 / SHA-384 / SHA-512 と AES-CBC を使用するコードがある。R6 内部の AES-128-CBC はパスワードハッシュ手順用で、PDF 本文を AES-128 で暗号化する設定ではない。 |
| 広告・ストア通信 | AdMob と各ストア SDK の通信 | OS / SDK が提供する TLS を介する。アプリ独自の暗号通信プロトコル、VPN、暗号化メッセージング、開発者サーバーはない。広告・課金 SDK は予定ブランチの依存であり、最終配布物の確認が必要。 |

Rust 実装は独自の暗号アルゴリズムを導入せず、PDF の標準暗号機能を利用します。保存時の実装は `core/crates/engine_lopdf/src/password_protection.rs` および `password_protection/r6.rs` にあります。Cargo lock で確認できる関連 crate は `lopdf 0.48.0`、`aes 0.9.4`、`cbc 0.2.1`、`sha2 0.11.3` です。依存版は lock 確認日現在の値であり、出荷物の最終構成と照合してください。

## 2. 用途・通信の性質

- 主用途は利用者が選択した PDF をパスワードで保護し、パスワード付き PDF を閲覧することです。利用者のファイル保護が目的です。
- 暗号化 PDF とパスワードは端末内で処理します。利用者のファイルを開発者サーバーへ送信する用途はありません。
- ネットワーク通信は、予定するホーム広告と Apple / Google の購入確認・復元に伴う OS / SDK の TLS 通信です。アプリ独自の暗号通信はありません。
- OCR を R1 に含める場合の Google ML Kit による通信は別途確認が必要です（D-014）。現ブランチに OCR SDK はありません。

## 3. App Store Connect の回答案

### `ITSAppUsesNonExemptEncryption`

現 `app/ios/Runner/Info.plist` にこのキーはありません。コードには Apple OS の外で実行される AES-256 による PDF 暗号化機能があるため、免除該当性の確認前に「暗号化を使用しない」または「免除済み」と断定できません。

**暫定の保守的な案: `YES`（暗号化機能あり・免除判定前）**。これは確定値ではなく、Apple の質問票・EAR 分類で非免除暗号に該当するかをオーナーが判断するまでの作業案です。暗号が免除対象と正式に判断された場合は `NO` が適切となる可能性があるため、キーを追加・変更する前に App Store Connect の最新質問票と Apple の説明を確認してください。

### 米国 EAR の分類候補

**【要確認】候補: 5D992.c（mass-market software）/ License Exception ENC 15 CFR 740.17(b)(1) の自己分類ルート。** 一般利用者向け PDF アプリである点は候補検討の根拠ですが、AES-256 を利用することだけで mass-market 区分・免除・報告要否が決まるわけではありません。BIS の mass-market 要件、アプリの機能・配布方法、暗号の使い方を照合してください。条件を満たさない場合や別の EAR 区分となる場合もあり得ます。BIS が必要とする分類申請・自己分類報告を含む最終対応はオーナーが判断します。

### フランスへの配布

**【要確認】** Apple の輸出コンプライアンス資料は、Apple OS の外で実装された業界標準暗号を使う場合、フランス App Store で配布するならフランス暗号申告書の提出が必要となるケースを示しています。本アプリは Rust の `lopdf` を介した AES-256 PDF 暗号化を含むため、フランスを配布対象にするか、Apple の最新基準に基づき申告が必要かをオーナーが確認してください。フランス向けの最終判断・提出は未実施です。

## 4. 未確認事項と最終責任

- `pdfrx` が解決する PDFium の正確な版および暗号アルゴリズム一覧
- 署名済み配布候補に含まれる全ネイティブ SDK と TLS の実装
- App Store Connect の現行質問票が本アプリの用途を免除対象とするか、および `ITSAppUsesNonExemptEncryption` の最終値
- EAR 区分、5D992.c / ENC の要件充足、BIS への報告・提出要否
- フランスを含む配布国、フランス申告の適用要否

暗号の法的分類、App Store Connect の最終回答、必要資料の提出はオーナー本人が行います。この下書きの記述のみを根拠に申告・公開しないでください。

## 出典・確認日（2026-12-12）

- 実装・依存: `app/pubspec.yaml` / `app/pubspec.lock`、`core/crates/engine_lopdf/src/password_protection.rs`、`core/crates/engine_lopdf/src/password_protection/r6.rs`、`core/Cargo.lock`、`app/ios/Runner/Info.plist`
- Apple — [Overview of export compliance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance)
- Apple — [Export compliance documentation for encryption](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption)
- Apple — [Determine and upload app encryption documentation](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation)
- Apple Developer Documentation — [`ITSAppUsesNonExemptEncryption`](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)
- BIS — [Mass market (EAR 740.17)](https://media.bis.gov/learn-support/encryption-controls/mass-market)、[Encryption controls](https://media.bis.gov/learn-support/encryption-controls)
- eCFR — [15 CFR § 740.17](https://www.ecfr.gov/current/title-15/subtitle-B/chapter-VII/subchapter-C/part-740/section-740.17)
- ANSSI — [Cryptologie / réglementation](https://www.ssi.gouv.fr/administration/reglementation/confiance-numerique/reglementation-cryptologie/)
- 公式資料確認日: 2026-12-12
