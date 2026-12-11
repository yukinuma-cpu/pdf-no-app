## FEATURES
ホーム画面最上部のステータスバー直下、AppBar より上に Anchored Adaptive Banner を表示する（Google Mobile Ads 9.2.0、UMP、Google公式テストID）。高さは現在向きの `AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(width)` で取得し、同意により広告リクエスト可能と確定してから読み込み前・読み込み中・失敗・オフライン・更新中も高さを予約する。広告と AppBar の間には 8dp の余白と区切り線を設ける。幅または向きが変わるとサイズを再取得してバナーを読み直し、予約高を新しいサイズへ一度だけ切り替える。予約中にバナーが無い場合は背景色だけを表示する。広告削除状態の読み込み中と広告同意不可では枠を出さず、購入後は枠・余白・区切り線を除去して SDK を以後使わない。本番広告 ID・広告アカウント・収益設定はオーナー作業。

## REAL_DEVICE
- RD-08: Android / iOS のスマートフォン・タブレットを縦・横で確認する。ステータスバー直下の広告枠、AppBar との 8dp 以上の余白・区切り線、幅／向き変更後の再読込を確認する。各サイズで読み込み前・表示後・読み込み失敗／オフライン時に AppBar と操作ボタンの位置が動かないことを確認する。
- ホーム以外（閲覧、編集、各ダイアログ）では表示されないこと、広告削除後に枠が即時消えて以降の SDK / 広告リクエストがないことを確認する。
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
## 同意（P14 の調査を反映）
- 起動ごとに UMP の同意情報を更新し、必要な地域（EEA・英国・スイス、米国州のメッセージを AdMob で設定した場合）だけフォームを表示する。一般向けのため `tagForUnderAgeOfConsent: false`。
- 同意情報の更新に失敗（オフライン等）しても、前回の同意が残っていれば `canRequestAds()` に従う。フォームの失敗は既存の有効な同意を変えない。
- 「広告のプライバシー設定」は UMP が必要と判定したときだけホームに表示する。
- ATT は P15 で判定中。CI の iOS ジョブで、ビルドに含まれる SDK の `PrivacyInfo.xcprivacy`（NSPrivacyTracking・トラッキングドメイン・収集データ）を記録する。
