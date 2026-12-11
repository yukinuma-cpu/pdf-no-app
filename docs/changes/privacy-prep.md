# 公開準備：広告の同意・ATT の調査と暗号化申告の下書き（#96・#101・#102）

## RESEARCH
- `docs/research/p14-ads-consent.md`（agy、Claude レビュー済み）: 非パーソナライズ広告でも EEA・英国・スイスは UMP の同意が必要。米国州のメッセージ、日本の外部送信規律（3 事項の公表）、Android の AD_ID 宣言も必要。「ATT なしはリジェクトのリスクが高い」は根拠不足として【要確認】に変更。
- `docs/research/p15-att-decision.md`（agy、Claude レビュー済み）: Apple の定義・SDK の実際の動作・広告設定の 3 観点。前提（NPA・独自解析なし・IDFA 不使用）では ATT を表示しない方針が適切。CI で記録する SDK の `PrivacyInfo.xcprivacy`（#93）と Google の App Store データ開示ガイドで確定する（#96）。

## STORE
- `docs/store/export-compliance-ja.md`（新規、Copilot 下書き・Claude レビュー済み）: 暗号の用途（パスワード付き PDF の閲覧と AES-256 保存）、`ITSAppUsesNonExemptEncryption` の暫定案（YES、免除判定前の保守的な案）、EAR 区分の候補（【要確認】）、フランス配布（【要確認】）。最終申告は本人（#139）。
- プライバシーポリシー・ストア開示の更新は #101 で別途（既存の節を残して追記する）。

## RELEASE_READINESS
- 「暗号化の輸出申告」の行に技術資料 `docs/store/export-compliance-ja.md` へのリンクを追加する。
