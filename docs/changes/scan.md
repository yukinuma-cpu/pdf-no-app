# 基本カメラスキャン（#111）

## ARCHITECTURE

「M4 画像変換」に追記。ホームの「画像から PDF を作成」で画像選択とスキャンを選べる。スキャンの撮影・枠検出・トリミング・台形補正は iOS の VisionKit と Android の ML Kit Document Scanner に委譲する。補正後の JPEG をページ順に `pdfnoapp/file_access` の `scanImages` から `PickedImage` として返し、既存の並べ替え・回転・用紙設定・PDF 検証とライブラリ保存を使う。Android は基本モード、ギャラリー取り込み無効、JPEG のみ、最大 20 ページ。両 OS でチャネルに返す画像を合計 64 MiB に制限する。

## プライバシー開示（#101）

- **iOS**。利用者がスキャンを選んだときに書類撮影のためカメラを使用する。日本語の用途説明を `NSCameraUsageDescription` に追加した。拒否時は設定への導線を表示する。VisionKit の書類スキャンは端末内で処理し、この機能のアプリ側の処理には撮影画像・生成 PDF の外部送信がない。プライバシーポリシーに用途と処理場所を記載し、App Store の開示はアプリ全体の収集実態と照合する。[Apple VisionKit](https://developer.apple.com/documentation/visionkit/vndocumentcameraviewcontroller)
- **Android**。カメラは Google Play 開発者サービスの権限で動作する。アプリのマニフェストにはカメラ権限を追加しない。モジュール・モデル・UI は Google Play 開発者サービスが取得するため、初回は通信が必要になり得る。Google の仕様では撮影画像とスキャン結果は端末内で処理され、Google サーバーへ送られない。このアプリの PDF 化も端末内で行う。[Document Scanner の概要](https://developers.google.com/ml-kit/vision/doc-scanner)・[Android ガイド](https://developers.google.com/ml-kit/vision/doc-scanner/android)・[ML Kit Terms & Privacy](https://developers.google.com/ml-kit/terms)
- **Google との通信**。ML Kit の規約は、性能・利用状況の指標を Google に送信し、修正・モデル更新・互換性情報の取得でも通信し得ると説明している。プライバシーポリシーに送信先と目的（診断・保守・改善等）を記載する。Play のデータ セーフティでは、ML Kit 共通の開示資料にある端末情報、アプリ情報、端末等の識別子、診断・利用状況について、今回の SDK とアプリ全体における該当性、収集・共有、目的を確認する。共通資料には Document Scanner 個別のデータ一覧がないため、その資料だけで送信項目を確定しない。[ML Kit Terms & Privacy](https://developers.google.com/ml-kit/terms)・[Google Play 向けの開示資料](https://developers.google.com/ml-kit/android-data-disclosure)

## OSS

- Android は Google Maven の `com.google.android.gms:play-services-mlkit-document-scanner:16.0.0` を追加。配布 POM のライセンス欄は **ML Kit Terms of Service** で、Google APIs Terms of Service も適用される。公式 Android ガイドが案内する AAR をアプリから利用し、スキャンモデルや UI のモジュールは Google Play 開発者サービスから取得する。iOS は OS 同梱の VisionKit と AVFoundation を利用する。[Google Maven POM](https://dl.google.com/dl/android/maven2/com/google/android/gms/play-services-mlkit-document-scanner/16.0.0/play-services-mlkit-document-scanner-16.0.0.pom)・[ML Kit 規約](https://developers.google.com/ml-kit/terms)・[Google APIs 規約](https://developers.google.com/terms)
- 公式 POM で AndroidX Activity、Google Data Transport、Play services（base・basement・tasks）、Firebase（components・encoders）、ML Kit common の直接依存を確認した。AAR 内に `third_party_licenses.json` と `third_party_licenses.txt` があり、Apache-2.0 等の同梱表示を確認した。AAR のマニフェストは最小 API 23 でカメラ権限の宣言なし。既存 Flutter SDK の最小 API は 24。
- リリース前に [LICENSE_POLICY](../LICENSE_POLICY.md) に沿って、Gradle の release 依存グラフで実際に解決された推移依存の規約とライセンス原文、APK/AAB に入る表示およびアプリ内ライセンス画面への反映を確認する。現行の Rust・PDFium 用ライセンス生成だけでは、この Android SDK の表示を検証できない。

## REAL_DEVICE

- iPhone/iPad と Android の実機で、斜めから撮影した複数ページの自動枠・手動トリミング・台形補正、ページ順と向き、PDF のページ数、ライブラリ保存と再オープンを確認する。
- 両 OS で撮影中のキャンセルと再実行、バックグラウンド復帰、大きな画像でのメモリ使用量を確認する。iOS では初回の許可・拒否、設定への遷移、許可後の再実行を確認する。
- Android でギャラリーが表示されないこと、20 ページ上限、Play 開発者サービスの非搭載・無効時の案内、モジュール未取得でオフラインの場合の失敗案内とオンラインでの再試行、取得済みでのオフライン撮影を確認する。初回取得と撮影時の通信を切り分け、Google の開示資料と照合する。
