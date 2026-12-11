# 公開準備：広告の同意・ATT の調査と暗号化申告の下書き（#96・#101・#102）

## RESEARCH
- `docs/research/p14-ads-consent.md`（agy、Claude レビュー済み）: 非パーソナライズ広告でも EEA・英国・スイスは UMP の同意が必要。米国州のメッセージ、日本の外部送信規律（3 事項の公表）、Android の AD_ID 宣言も必要。「ATT なしはリジェクトのリスクが高い」は根拠不足として【要確認】に変更。
- `docs/research/p15-att-decision.md`（agy、Claude レビュー済み）: Apple の定義・SDK の実際の動作・広告設定の 3 観点。前提（NPA・独自解析なし・IDFA 不使用）では ATT を表示しない方針が適切。CI で記録する SDK の `PrivacyInfo.xcprivacy`（#93）と Google の App Store データ開示ガイドで確定する（#96）。

## STORE
- `docs/store/export-compliance-ja.md`（新規、Copilot 下書き・Claude レビュー済み）: 暗号の用途（パスワード付き PDF の閲覧と AES-256 保存）、`ITSAppUsesNonExemptEncryption` の暫定案（YES、免除判定前の保守的な案）、EAR 区分の候補（【要確認】）、フランス配布（【要確認】）。最終申告は本人（#139）。
- プライバシーポリシー・ストア開示の更新は #101 で別途（既存の節を残して追記する）。

## RELEASE_READINESS
- 「暗号化の輸出申告」の行に技術資料 `docs/store/export-compliance-ja.md` へのリンクを追加する。

## STORE（#101）

- プライバシーポリシーの既存の節・表を保ち、AdMob の非パーソナライズ広告、地域別 UMP とホームからの変更、広告削除後の初期化停止、外部送信の送信先・項目・目的を記載。
- 課金のストア決済と端末内保存、StoreKit 2 の返金・取り消し、Android の支払い待ち、共有で受け取る PDF の端末内処理と一時コピーの削除を反映。署名データの OS バックアップ除外はコードで確認。
- Google Play データ セーフティ、広告 ID の宣言、App Store App Privacy の回答案を公式資料（2026-12-12 確認）と実装に合わせ、既存表・提出前チェックリストに追記。事業者名・連絡先・掲載 URL・対象年齢等は【オーナー記入】（#137）。

### 残りの【要確認】

- iOS の ATT は非表示方針。配布物の SDK Privacy Manifest、Xcode Privacy Report、申告上の関連付け・トラッキング（#93・#96）と、Android のマージ済み権限・広告 ID の宣言（#95）を照合する。
- SDK データの一時的処理・必須／任意、配布版通信と転送中の暗号化、Google Play 購入履歴の収集申告、StoreKit テスト／Sandbox の返金反映を確認する。
- OCR・カメラスキャンの R1 搭載、OCR の通信・メタデータ（P08）、署名の端末移行（RD-23）とその他の OS バックアップ範囲を確認する。
- 出力 PDF の個別管理・削除導線、アプリ内のポリシー URL 導線、提出時の削除リクエストの設問と独立したセキュリティ審査の回答を確認する。
