# 暗号化の輸出申告キー

- iOS の `Info.plist` に `ITSAppUsesNonExemptEncryption = false` を追加した。ビルドをアップロードするたびに輸出コンプライアンスの質問に答える必要がなくなる。
- 根拠: アプリ独自の暗号は、パスワード付き PDF 保存で使う業界標準の AES-256（`lopdf`）だけ。Apple の [Export compliance documentation for encryption](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption) では、OS 外で業界標準のアルゴリズムを使う場合に求められる書類はフランス向けの暗号申告書だけ。初回リリースはフランスで配信しない。
- [Complying with Encryption Export Regulations](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations) の説明に従い、書類の提出が不要な暗号の使い方なので `NO` を設定した。同ページによると、米国の年次自己分類報告が別途必要になる場合がある。
- フランスで配信する場合、または独自の暗号方式を追加する場合は、このキーと申告を見直す。
