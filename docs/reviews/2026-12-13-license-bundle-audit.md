# 配布物とライセンス画面の照合（#103）

2026-12-13。対象はこの worktree の Android・iOS 配布候補。依存の宣言、固定した pub パッケージの LICENSE・Gradle・Swift Package・podspec、既存の調査記録と上流資料を照合した。依存解決後の全構成と実際の配布物は確認待ち。[Issue #103](https://github.com/yukinuma-cpu/pdf-no-app/issues/103)・[ADR-0008](../adr/0008-project-license.md)

## 両 OS

| 対象 | 画面への表示と根拠 |
| --- | --- |
| 本体 LICENSE・NOTICE | 生成した両ファイルを `registerAppLicenses` から「PDFのアプリ」の項目に表示。 |
| PDFium・Rust・Noto Sans JP | `pdfium.txt` と `rust.txt` を依存単位に分けて表示。Noto Sans JP の OFL は `rust.txt` に含まれる。 |
| `google_mobile_ads` 9.2.0・`in_app_purchase` 3.3.2・Android/StoreKit アダプター 0.5.5/0.4.17・`pdfrx` 3.5.0・`flutter_rust_bridge` 2.13.0 | pub-cache の LICENSE を確認。順に Apache-2.0、BSD-3-Clause（課金プラグインと両アダプター）、MIT（pdfrx と FRB の Dart 側）。Flutter が NOTICES に収集し、`showLicensePage` で表示する。 |

## Android

| 依存 | 扱いと根拠 |
| --- | --- |
| AndroidX | 表示を追加。広告が ConstraintLayout 2.2.2・Lifecycle Process 2.11.0、課金・ブラウザが Annotation 1.10.0、URL launcher が Core 1.17.0・Browser 1.9.0、WebView が WebKit 1.15.0 を宣言。ML Kit Scanner の POM 調査にも Activity がある。AndroidX の上流は Apache-2.0。[AndroidX LICENSE](https://github.com/androidx/androidx/blob/androidx-main/LICENSE.txt) |
| Error Prone Annotations 2.50.0 | 広告プラグインからの依存。Apache-2.0 本文を表示する項目を追加。[Error Prone LICENSE](https://github.com/google/error-prone/blob/master/COPYING) |
| Kotlin 標準ライブラリ・kotlinx.coroutines | Ads の POM に両方の実行時依存がある。Apache-2.0 本文を表示する項目を追加。Ads 内包分は AAR の通知原文にも含まれる。最終的な解決バージョンと独立 JAR 固有の通知は未確認。[Kotlin LICENSE](https://github.com/JetBrains/kotlin/blob/master/license/LICENSE.txt)・[Coroutines LICENSE](https://github.com/Kotlin/kotlinx.coroutines/blob/master/LICENSE.txt) |
| Firebase Components・Encoders、Google Data Transport | ML Kit Scanner の POM 調査で確認した推移依存。Apache-2.0 本文を表示する項目を追加。[既存の POM 調査](../OSS_RESEARCH.md#5-スキャンocr-のネイティブ依存)・[Firebase LICENSE](https://github.com/firebase/firebase-android-sdk/blob/main/LICENSE)・[Firebase のモジュール一覧](https://github.com/firebase/firebase-android-sdk/blob/main/subprojects.cfg) |
| ML Kit Scanner 16.0.0・日本語 Text Recognition 16.0.2 | 両 POM に ML Kit 規約が記載され、既存の `android_ml_kit.txt` が規約を案内。SDK 本体に対する OSS ライセンス表示は対象外。両 AAR の第三者通知原文は今回追加した表示に含まれる。[ML Kit 規約](https://developers.google.com/ml-kit/terms)・[既存調査](../OSS_RESEARCH.md#5-スキャンocr-のネイティブ依存) |
| Google Mobile Ads 25.5.0 | POM は Android SDK ライセンスを記載し、SDK の利用には Google 製品の利用規約が適用される。SDK 本体は OSS ライセンス表示の対象外。AAR の第三者通知原文は表示対象。[Mobile Ads SDK 利用規約](https://developers.google.com/ad-manager/mobile-ads-sdk/android/terms)・[Google Maven POM](https://dl.google.com/dl/android/maven2/com/google/android/gms/play-services-ads/25.5.0/play-services-ads-25.5.0.pom) |
| User Messaging Platform 4.0.0 | POM は Android SDK ライセンスを記載。SDK 本体は OSS ライセンス表示の対象外。AAR の第三者通知原文は表示対象。[Google Maven POM](https://dl.google.com/dl/android/maven2/com/google/android/ump/user-messaging-platform/4.0.0/user-messaging-platform-4.0.0.pom)・[Android SDK ライセンス](https://developer.android.com/studio/terms) |
| Google Play Billing 9.1.0 | POM は Android SDK ライセンスを記載。SDK 本体は OSS ライセンス表示の対象外。AAR の第三者通知原文は表示対象。[Google Maven POM](https://dl.google.com/dl/android/maven2/com/android/billingclient/billing/9.1.0/billing-9.1.0.pom)・[Android SDK ライセンス](https://developer.android.com/studio/terms) |
| Play services（base・basement・tasks 等）と ML Kit common | Scanner の POM 調査で依存を確認。SDK バイナリ単位の配布条件、内包する OSS の通知、画面への反映は未確認。[Google の OSS 通知ガイド](https://developers.google.com/android/guides/opensource) |
| JUnit、AndroidX Test | テスト構成専用のため release の表示対象外。 |

上記の Google Maven AAR 5 件は、従来のライセンス画面で各 AAR の第三者通知を参照できなかった。生成処理で `third_party_licenses.txt` 原文を SHA-256 で照合し、`android_sdk_notices.json` に座標ごとに収録する。各座標から原文を画面に表示する。通常の生成は Gradle キャッシュに AAR がなければ Google Maven にアクセスする。バージョン更新時は固定座標と通知のハッシュを更新する。

## iOS

| 依存 | 扱いと根拠 |
| --- | --- |
| GoogleMobileAds | Runner は Flutter の生成 Swift Package を参照。広告プラグインは SwiftPM で 13.11.0 以上の同一メジャー、podspec で `~> 13.11` を指定。SDK 本体は Google の配布条件が適用されるため OSS ライセンス表示の対象外。SwiftPM リポジトリの Apache-2.0 はパッケージ定義のソースに適用される。解決版バイナリ固有の第三者通知は未確認。[Google SDK 配布ページ](https://developers.google.com/ad-manager/mobile-ads-sdk/ios/download)・[Google の Package.swift](https://github.com/googleads/swift-package-manager-google-mobile-ads/blob/main/Package.swift) |
| UserMessagingPlatform | GoogleMobileAds の SwiftPM 定義にある推移依存。Google のバイナリ配布ページに規約への参照がある。解決版のバイナリに含まれる第三者通知は未確認。[Google UMP 配布ページ](https://developers.google.com/admob/ios/privacy/download) |
| StoreKit・Vision・VisionKit・AVFoundation・AppTrackingTransparency | OS のフレームワークを利用するため、第三者 OSS の同梱表示の対象外。StoreKit の Flutter アダプターは pub の通知に含まれる。[Apple StoreKit](https://developer.apple.com/documentation/storekit)・[ネイティブ実装](../../app/ios/Runner/AppDelegate.swift) |
| WebView・印刷プラグイン、PDFium・Rust | WebView と印刷の Flutter プラグインは pub の表示経路を使用。PDFium と Rust は両 OS 共通の生成ファイルを使用。SwiftPM/Pod の最終解決結果に追加 SDK があるかは未確認。 |

## CI に追加した検査

- Android は release AAB、arm64-v8a と x86_64 の release APK を検査する。
- iOS はアーカイブ内の Runner.app またはフォールバックの端末向け Runner.app を検査する。IPA が出力された場合は IPA も検査する。
- パッケージから Flutter 資産を読み出し、`LICENSE.txt`、`NOTICE.txt`、`pdfium.txt`、`rust.txt`、`android_ml_kit.txt`、`android_sdk_notices.json` が空でないことを確認する。`NOTICES.Z` は gzip を展開し、非圧縮の `NOTICES` にも対応する。通知の本文を持つ Flutter パッケージの見出しを完全一致で照合し、欠落を成果物名付きの `::error::` で報告する。
- 既存の `clean-build` は生成物の再計算・ビルドを検査する。画面の統合テストは PDFium と rusqlite の行を確認する。今回追加した Android OSS 項目は既存の LicenseRegistry テストの期待値にも追加した。

ローカルでは公式 AAR 5 件からの通知生成とハッシュ照合を実行した。サンプルの APK・AAB・IPA・Runner.app で検査の成功を確認し、ファイル欠落、空の NOTICE、類似する別パッケージ名、破損 gzip が失敗することを確認した。

## 残る確認事項

1. `release-audit`、キャッシュなしの `clean-build`、両 OS のホーム統合テストを CI で実行する。配布候補を起動し、NOTICE、Flutter プラグインと各 SDK の表示を画面で照合する。
2. Android の `:app:dependencies --configuration releaseRuntimeClasspath` と解決した POM・AAR・JAR を照合する。Google AAR 5 件以外の推移依存と、AndroidX・Kotlin 等の個別 NOTICE や著作権表示を確認し、不足分を原文で登録する。
3. iOS の `Package.resolved` または `Podfile.lock` で解決バージョンを確定し、広告と UMP の XCFramework および Runner.app に含まれる通知を照合する。
