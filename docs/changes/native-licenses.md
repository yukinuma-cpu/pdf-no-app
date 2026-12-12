# ネイティブ依存のライセンス表示

Refs #111

## 表示項目と出典

設定のライセンス画面に、`app/android/app/build.gradle.kts` の直接実行時依存 2 件を Maven 座標で追加した。Android 用 SDK と明記した共通の規約案内を `app/assets/licenses/android_ml_kit.txt` に置き、既存の `LicenseRegistry` に登録する。

| 直接依存 | 根拠 |
| --- | --- |
| `com.google.android.gms:play-services-mlkit-document-scanner:16.0.0` | [ML Kit Document Scanner の Android 向けガイド](https://developers.google.com/ml-kit/vision/doc-scanner/android) |
| `com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2` | [ML Kit Text Recognition v2 の Android 向けガイド](https://developers.google.com/ml-kit/vision/text-recognition/v2/android) にある Google Play 開発者サービス版 |

両エントリに [ML Kit Terms of Service](https://developers.google.com/ml-kit/terms) の抜粋と、同規約が参照する [Google APIs Terms of Service](https://developers.google.com/terms) の原文 URL を表示する。

同じ Gradle ファイルの `junit:junit` 4.13.2、`androidx.test:runner` 1.3.0、`androidx.test:rules` 1.2.0、`androidx.test.espresso:espresso-core` 3.3.0 はテスト構成専用のため表示対象外。iOS の Vision、VisionKit などの Apple システムフレームワークも表示対象外。

Noto Sans JP Regular は既存の `rust.txt` に OFL 原文とともに含まれている。Rust クレートでは、最初のターゲットで訪問済みのクレートを後続ターゲットで辿らなかったため、iOS 側の `oslog` など 7 件が漏れていた。ターゲットごとに依存を辿り、全ターゲットの結果を 1 つの一覧にまとめるよう修正した。

## 未確定事項

- TODO: 各 ML Kit 配布物の POM と AAR 同梱通知を照合し、パッケージ固有の再配布用ライセンス本文や追加の通知があるか確認する。確認先は [Google Maven の Document Scanner](https://maven.google.com/web/index.html#com.google.android.gms:play-services-mlkit-document-scanner:16.0.0)、[Google Maven の日本語 OCR](https://maven.google.com/web/index.html#com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2)、[Google の OSS 通知ガイド](https://developers.google.com/android/guides/opensource)。
