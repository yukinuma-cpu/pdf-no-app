# プライバシーポリシー草案・ストア開示案の更新（#101）

照合対象はローカルの `develop` 参照（`9bf0757`、作業開始時の HEAD と同一）。PR #150 以降の #159、#166、#167、#168、#170、#171 のマージを履歴で確認した。[Issue #101](https://github.com/yukinuma-cpu/pdf-no-app/issues/101)・[Issue #137](https://github.com/yukinuma-cpu/pdf-no-app/issues/137)

## 根拠を確認して反映した項目（10 件）

| 項目 | 草案に反映した内容と根拠 |
|---|---|
| 1. ATT のタイミングと権限 | UMP の後、最初の広告読み込み前に未決定時のみ一度要求する。アプリが非アクティブな間は要求を見送り、要求済みフラグは端末に保持する。 `docs/DECISIONS.md:32`、`app/lib/ads/google_mobile_ads_gateway.dart:19`、`app/lib/ads/google_mobile_ads_gateway.dart:77`、`app/ios/Runner/AppDelegate.swift:59`、`app/ios/Runner/Info.plist:30`。[Apple User Privacy and Data Use](https://developer.apple.com/app-store/user-privacy-and-data-use/)・[Set up UMP SDK](https://developers.google.com/admob/flutter/privacy) |
| 2. 広告リクエストと広告削除 | iOS は許可時だけ Same App Key を有効化し、パーソナライズは UMP に従う。Android と ATT 未許可時の iOS は非パーソナライズ指定。購入済み起動ではアプリの UMP・ATT・広告 SDK 初期化経路を通らず、購入反映時は読み込みをキャンセルする。 `app/lib/ads/ads_controller.dart:28`、`app/lib/ads/ads_controller.dart:56`、`app/lib/ads/google_mobile_ads_gateway.dart:85`。[Ad serving modes](https://developers.google.com/admob/flutter/privacy/ad-serving-modes) |
| 3. iOS の広告・UMP 開示 | Device ID をトラッキング用途として申告する案。ほかのデータ型のトラッキングと UMP の機能目的は、PR #155 の SDK 同梱マニフェストの既存 CI 記録を反映。 `docs/research/p15-att-decision.md:130`、`app/pubspec.yaml:45`、`app/ios/Runner/Info.plist:32`。[App Store data disclosure](https://developers.google.com/admob/ios/privacy/data-disclosure)・[App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/) |
| 4. iOS の基本スキャン | VisionKit と AVFoundation で撮影し、画像を端末内で PDF 化する。書類・画像の選択は書類ピッカーを使う。 `app/ios/Runner/Info.plist:277`、`app/ios/Runner/AppDelegate.swift:496`、`app/ios/Runner/AppDelegate.swift:628`、`app/ios/Runner/AppDelegate.swift:662`、`app/lib/conversion/image_pdf_page.dart:70`。[VNDocumentCameraViewController](https://developer.apple.com/documentation/visionkit/vndocumentcameraviewcontroller) |
| 5. Android の基本スキャン | Document Scanner 16.0.0。Google Play 開発者サービスのカメラ権限を使用し、同サービスが画面・モデルを配信する。撮影・補正は端末内で、アプリへは JPEG が返る。主マニフェストの明示権限は `ACCESS_NETWORK_STATE`。 `app/android/app/build.gradle.kts:53`、`app/android/app/src/main/AndroidManifest.xml:1`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:336`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:382`。[Document scanner](https://developers.google.com/ml-kit/vision/doc-scanner)・[Document scanner with ML Kit on Android](https://developers.google.com/ml-kit/vision/doc-scanner/android) |
| 6. Android の OCR 依存・モデル取得 | Gradle の実体は `com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2`。モデルは非バンドルで、利用者の操作から `ModuleInstallClient` の取得処理に進む。 `app/android/app/build.gradle.kts:54`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/OcrChannel.kt:222`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/OcrChannel.kt:244`、`docs/changes/ocr.md:9`。[Recognize text in images with ML Kit on Android](https://developers.google.com/ml-kit/vision/text-recognition/v2/android) |
| 7. Android の OCR 利用統計 | 画像・認識結果の端末内処理と、HTTPS で送られるメタデータを明記。非バンドル版の端末識別子とインストール単位の識別子を含む。 `app/android/app/src/main/kotlin/jp/pdfnoapp/app/OcrChannel.kt:312`。[ML Kit Terms & Privacy](https://developers.google.com/ml-kit/terms)・[Prepare for Google Play’s data disclosure requirements](https://developers.google.com/ml-kit/android-data-disclosure) |
| 8. iOS OCR と検索可能 PDF | iOS 16 以降は Apple Vision で日本語・英語を端末内認識。両 OS とも検索可能 PDF を別名保存する。 `app/ios/Runner/AppDelegate.swift:143`、`app/lib/ocr/ocr_save_flow.dart:157`、`app/lib/editor/page_edit_files.dart:74`。[Recognizing Text in Images](https://developer.apple.com/documentation/vision/recognizing-text-in-images) |
| 9. 自動保存の場所と削除 | アプリ専用領域の `edit-drafts` と `pdf-editor` を使用。確定した破棄・復元後の別名保存成功で作業コピーを削除する。Android のバックアップ・端末間移行と iOS バックアップから除外する設定を反映。 `app/lib/editor/edit_autosave.dart:40`、`app/lib/editor/edit_autosave.dart:175`、`app/lib/editor/edit_recovery_panel.dart:69`、`app/lib/main.dart:59`、`app/ios/Runner/AppDelegate.swift:524`、`app/android/app/src/main/res/xml/backup_rules.xml:7`、`app/android/app/src/main/res/xml/data_extraction_rules.xml:8` |
| 10. 原本保護と中断時の保持 | 検証付き一時保存、書き戻し用のバックアップ・記録、正常時の整理と中断時の保持、Android の `noBackupFilesDir` と iOS のバックアップ除外属性を明記。 `app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:794`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:958`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:998`、`app/ios/Runner/AppDelegate.swift:1107`、`app/ios/Runner/AppDelegate.swift:1215`、`docs/changes/crash-recovery.md:5` |

Google Play のアカウント削除要件はアプリ内でアカウント作成を提供する場合に適用される。SDK 収集データに対する削除申請の案内は #137 で確認する。[Play Console データ セーフティ ヘルプ](https://support.google.com/googleplay/android-developer/answer/10787469)・[アカウント削除要件](https://support.google.com/googleplay/android-developer/answer/13327111)

## 配布前に残る技術確認（8 件）

1. **Scanner 固有の通信**。ML Kit の共通規約は利用統計の送信を説明している。Document Scanner と Google Play 開発者サービスのモジュール取得・実行ごとの送信項目、識別子、共有範囲、保持やユーザー選択の条件は公開資料から特定できない。Play 開示の該当欄は【要確認】とした。[Document scanner with ML Kit on Android](https://developers.google.com/ml-kit/vision/doc-scanner/android)・[ML Kit の Android データ開示](https://developers.google.com/ml-kit/android-data-disclosure)
2. **OCR の配布版通信と回答区分**。モデルの初回取得、再取得、取得後のオフライン認識とオンライン復帰を実機で確認する。統計項目の一時的処理・必須／任意は、保持条件と収集の回避可否の根拠が必要。
3. **Android の配布版権限**。release AAB のマージ済みマニフェストで `INTERNET`、`AD_ID`、課金権限、OCR モデルの取得メタデータを照合する（#95）。[Google Play data disclosure](https://developers.google.com/admob/android/privacy/play-data-disclosure)
4. **iOS の配布版 Privacy Manifest**。リポジトリに追跡対象の Podfile、Podfile.lock、Runner の `PrivacyInfo.xcprivacy` はない。Xcode プロジェクトは Flutter の生成 Swift Package を参照し、CI は生成物の Privacy Manifest と解決済み SDK 版を記録する。PR #155 の記録は過去の CI 証跡。配布アーカイブと Xcode Privacy Report でデータ型・関連付け・目的・トラッキング・Required Reason API と Info.plist を照合する。 `app/ios/Runner.xcodeproj/project.pbxproj:632`、`.github/workflows/flutter.yml:144`。[Privacy manifest files](https://developer.apple.com/documentation/bundleresources/privacy_manifest_files)
5. **広告の配布版通信**。iOS の ATT 各状態、購入済み起動、購入直後、地域別 UMP と設定変更、組み込まれた SDK／メディエーションを確認する。Play の広告データ型別の必須／任意・一時的処理・用途は、本番設定と SDK のデータ取り扱いを照合する。
6. **課金と転送時暗号化**。課金取引、復元と返金反映、Android の購入履歴が申告対象となる送信、配布版全体の転送時暗号化を確認する。[Declare your app's data use](https://developer.android.com/privacy-and-security/declare-data-use)・[App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)
7. **保存と削除の実機確認**。OS バックアップ・端末移行での署名、作業コピー、その他データの扱いを確認する。書き戻し用バックアップの中断時保持、出力 PDF の公開版での管理導線も確認する。
8. **アプリ内ポリシー導線**。現行 `app/lib` にはポリシー URL への導線を確認できなかった。#101 の公開前確認に残す。

## 本人が確定する項目（#137、7 件）

1. 提供者の公開名、法人の場合の代表者、所在地の記載要否と表記、アプリ識別子の掲載表記。
2. ポリシーの公開 URL、制定・施行日と最終改定日、重要な改定の通知方法。
3. 問い合わせ窓口名、メールまたはフォーム URL、対応言語・返信目安、問い合わせデータの保持・削除方針と SDK データの削除依頼への対応範囲。
4. 対象年齢、年齢区分、Google Play のファミリー ポリシーと App Store の Kids Category への該当性。
5. 配信地域と、初回配布に含める機能・配布ビルドの承認。
6. AdMob の本番アプリ・広告ユニット、地域別 UMP メッセージの設定。アプリが ATT を要求する構成に合わせ、UMP の IDFA メッセージは未公開とする。
7. ポリシーの最終承認と掲載、両ストアの開示内容の確定。

件数はこの変更記録の論点単位。同じ論点が両草案に出る場合は一度だけ数えた。確認はソース・既存 CI 記録・公式資料の照合まで。配布ビルド、実機検証、通信キャプチャは未実施。

