## FEATURES
ホーム画面バナー広告を実装（Google Mobile Ads 9.2.0、UMP、Google公式テストID）。広告削除済みの購入状態では同意 SDK を含め初期化せず、購入時は表示中の広告を破棄して保留中リクエストもキャンセルする。本番広告 ID・広告アカウント・収益設定はオーナー作業。

## REAL_DEVICE
- Android / iOS のスマートフォンとタブレットでテスト広告を表示し、AppBar 直下の余白と区切り、画面幅への追従、回転・分割幅での再読込を確認する。
- ホーム以外（閲覧、編集、各ダイアログ）では表示されないこと、オフライン・配信失敗時に枠が残らないこと、広告削除後に即時消えて以降のリクエストがないことを確認する。
- EEA等の同意フォームとプライバシーオプションの再表示を確認する。テスト端末での確認を実機検証済みと記録する。

## PRIVACY
公開前に `docs/store/privacy-policy-ja.md` の以下を実態に合わせて確定・反映する。
- §2.2 の外部 SDK 送信情報（AAID 等の広告識別子、IP、端末・アプリ情報、広告表示・操作、診断情報）、送信先 Google LLC、配信・測定・不正防止の目的。
- §4.3 の Android マージ後権限。プラグインの直接宣言 `INTERNET` に加え、Google Play services 由来の `ACCESS_NETWORK_STATE` と `com.google.android.gms.permission.AD_ID` を release-audit のマージ済み権限結果で照合し、必要な想定権限だけを監査へ反映する。`tool/release_audit.py` はこのブランチにないため変更しない。
- §5.1–5.4 の表示位置、Google Mobile Ads SDK、UMP 同意・撤回導線、非パーソナライズ広告、データ送信一覧とポリシー URL。ATT / `NSUserTrackingUsageDescription` は追加しない（非パーソナライズ広告のみを要求し、IDFA による横断トラッキングをしない）。
- App Store の App Privacy と Google Play の Data safety: 広告 SDK が収集し得るデバイス／広告 ID、利用状況、診断・端末情報、トラッキング該当性を SDK の公開情報と実測で確定し、無料ユーザーに適用される最大範囲で申告する。広告削除済みでも申告対象から除外しない。
- 公開前にポリシーの「要確認」を解消し、ストアのプライバシー URL とデータ開示を更新する。

## OSS
google_mobile_ads 9.2.0（固定、Apache-2.0）を採用。UMP は同プラグインに含まれる Google User Messaging Platform SDK（Apache-2.0）。ライセンス一覧は生成処理で更新する。

## OWNER
- Android/iOS のアプリ ID とバナー ID は Google 公式テスト用 ID。公開前に本番 AdMob アプリ ID・バナー ID へ差し替え、AdMob アカウントおよび配信・同意設定を登録する。
- iOS `SKAdNetworkItems` は Google の公式推奨例（Google および掲載済み購入者 ID）を設定済み。ATT を使う場合は別途方針・説明文・同意順序を決める必要があるが、本実装では使わない。