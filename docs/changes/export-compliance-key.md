# 暗号化の輸出申告キー

- iOS の `Info.plist` に `ITSAppUsesNonExemptEncryption = false` を追加した。ビルドをアップロードするたびに輸出コンプライアンスの質問に答える必要がなくなる。
- 根拠: アプリ独自の暗号は、パスワード付き PDF 保存で使う業界標準の AES-256（`lopdf`）だけ。Apple の [Export compliance documentation for encryption](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption) では、OS 外で業界標準のアルゴリズムを使う場合に求められる書類はフランス向けの暗号申告書だけ。初回リリースはフランスで配信しない。
- [Complying with Encryption Export Regulations](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations) の説明に従い、書類の提出が不要な暗号の使い方なので `NO` を設定した。同ページによると、米国の年次自己分類報告が別途必要になる場合がある。
- フランスで配信する場合、または独自の暗号方式を追加する場合は、このキーと申告を見直す。
- 年次自己分類報告（2026-12-15 確認）: [15 CFR 740.17(e)(3)](https://www.ecfr.gov/current/title-15/subtitle-B/chapter-VII/subchapter-C/part-740/section-740.17) の報告義務は、次の 3 つに限られる。マスマーケット暗号の「コンポーネント」、ハードウェアのコンポーネントから取り出した実行形式の 'executable software'（エンド製品で動くソフトウェアの完全なバイナリは除く）、非マスマーケットの 5A002/5B002/5D002。本アプリは一般消費者向けに販売される完成品のソフトウェア（Cryptography Note を満たす 5D992.c）で、どれにも当たらないため報告は不要と判断した。暗号の種類や配布形態を変えるときは再確認する。
