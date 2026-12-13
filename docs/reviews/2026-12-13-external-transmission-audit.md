# #105 外部送信の監査（2026-12-13、Codex）

対象は Android・iOS の作業ツリー（HEAD `c81c931`）。開示案との食い違いは **1 件**。起動時の課金照会が開示案に記載されていなかった（この報告書と同じ PR で、ポリシー案の第 2.2 項と第 6 条に追記し、ストア開示案の購入履歴の「任意」に【要確認】を付けた）。PDF 本体・画像・OCR 認識本文をアプリが自動で外部サービスに送る経路は、確認したソースからは見つからなかった。利用者が選んだ共有・印刷・ファイルプロバイダや、OS のバックアップには文書が渡り得る。

調査は静的確認。アプリ・ビルド・テスト・SDK は実行せず、外部接続も行っていない。この制約により GitHub Issue #105・#101・#96 の本文、ラベル、マイルストーンは未確認。ローカルにある [Issue 対応表](../ISSUES.md#release_readiness初期リリース必須)、[前回棚卸し](2026-12-12-r1-inventory.md)、[ATT の変更断片](https://github.com/yukinuma-cpu/pdf-no-app/blob/132eebfb5940646ba180094396c21dc54ba08b83/docs/changes/att.md)、[プライバシー準備](https://github.com/yukinuma-cpu/pdf-no-app/blob/901fea1511fddf9c9c866e5588a5aea61d771eb1/docs/changes/privacy-prep.md)、[開示案の更新記録](https://github.com/yukinuma-cpu/pdf-no-app/blob/2537213f39315821aae271660b5081b7fd1b3474/docs/changes/privacy-disclosure-update.md) と現行の両開示案を参照した。Issue 原文の確認にはローカル写し、または別途 GitHub 閲覧が必要。

## 1. 外部通信と OS への引き渡し

送信先はコードが呼ぶ事業者・サービス名。実際のホスト、フィールド、送信時刻は通信実測がない限り未確認。以下の行番号はリポジトリルート基準。

| 経路と起点 | 送信先・内容 | 時期と利用者の選択 |
|---|---|---|
| UMP 同意情報更新・フォーム。 `app/lib/ui/app.dart:1071`、`app/lib/ads/ads_controller.dart:30–36,42–55`、`app/lib/ads/google_mobile_ads_gateway.dart:19–55,59–74` | Google UMP。アプリからは同意年齢未満タグを false で指定。地域に応じた同意フォームと選択を SDK が処理する。個別の送信項目は未確認。 | 広告削除の保存状態を読んだ後のホーム準備時。設定フォームは必要時に利用者が開く。同意選択で制御できる広告の範囲は地域・設定に依存。選択前に同意情報更新を呼ぶ。購入済み起動ではアプリから更新を呼ばない。 |
| ATT、Same App Key、バナー。 `app/lib/ads/google_mobile_ads_gateway.dart:77–103,131–168`、`app/lib/ads/ads_controller.dart:58–76`、`app/ios/Runner/AppDelegate.swift:59–92` | ATT は iOS の権限 API。広告取得・計測・診断は Google AdMob。アプリは広告ユニット ID、サイズ、非パーソナライズ指定を SDK に渡す。IP、識別子、広告の操作、クラッシュ等の診断は開示案が引用する SDK 資料上の項目。広告のタップ先・計測先、SKAdNetwork のポストバックや実際のデータは広告・端末設定に依存し未確認。 | UMP が広告を要求可能と判定したホームで読み込む。iOS は最初の読み込み前に ATT を確認し、許可時だけ Same App Key を有効化。Android と ATT 未許可の iOS は非パーソナライズ指定。購入反映で新規読み込みを止め、保留バナーを破棄する。ATT や広告 ID の制限で広告通信全体が止まるとは確認できない。 |
| 課金の初期接続・商品照会と購入状態確認。 `app/lib/main.dart:45–50`、`app/lib/purchase/purchase_controller.dart:49–72,115–126`、`app/lib/purchase/purchase_gateway.dart:187–204,227–235`、`app/ios/Runner/AppDelegate.swift:193–215`、`app/lib/ui/app.dart:258–259` | Google Play Billing／Apple StoreKit。商品 ID を使って価格等を照会。Android は保有購入を照会。iOS は StoreKit 2 の検証済み取引等から権利状態を判定。OS 内キャッシュの利用や実際のネットワーク往復、API が送る識別子は未確認。 | 起動時に自動。iOS 権利確認は復帰時にも呼ぶ。課金画面を開かず、広告削除済みでも起点を通る。アプリ内に起動時照会を停止する設定は見当たらない。 |
| 購入・明示復元・完了／消費。 `app/lib/purchase/purchase_page.dart:101`、`app/lib/purchase/purchase_controller.dart:155–201,255–295`、`app/lib/purchase/purchase_gateway.dart:211–265` | Google Play／App Store。商品 ID と購入に必要なストア処理。Android は処理対象の購入トークンを消費 API に渡す。iOS の既定 StoreKit 2 復元はプラグインが `Transaction.currentEntitlements` を列挙。開発者サーバーへの購入トークンやレシートの送信は確認されない。 | 購入・明示復元は利用者が開始。保留取引の完了・消費は取引更新や Android の起動時照会の結果でも行い得る。 |
| Android スキャン。 `app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:336–396` | Google Play 開発者サービスがスキャン画面・モデルを供給し、アプリに JPEG の URI を返す。スキャン固有のモジュール取得・統計の送信フィールド、宛先ホストは未確認。 | 利用者のスキャン操作で起動。スキャンを使わなければアプリからの起動を避けられる。Play 開発者サービスの先行配信・更新は未確認。 |
| Android OCR モデル配信と認識統計。 `app/lib/ocr/ocr_page.dart:145,296–307`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/OcrChannel.kt:117–158,214–246,274–295,312–318` | Google Play 開発者サービスへ日本語モジュールの照会・インストールを要求。Google の開示として草案に記載される統計は端末・アプリ情報、端末／インストール識別子、所要時間、形式・解像度、入出力サイズ、バージョン・イベント。更新・互換性確認、統計の実フィールドや送信時期は未確認。 | アプリによる明示のインストール要求はダウンロード操作時。キャンセル機構はあるが、配信済みデータや SDK バックグラウンド処理を取り消せるかは未確認。認識統計だけを停止する設定は見当たらない。 |
| PDF の共有・印刷。 `app/lib/share/pdf_sharer.dart:121–138,229–234`、`app/lib/print/pdf_printer.dart:253–271` | OS 共有先・印刷サービス／プリンターへ PDF バイト列、共有ファイル名等を渡す。ローカル処理か外部送信かは選択先による。 | 利用者が起動し、共有先・プリンターを選ぶ。選択せず閉じられる。 |
| ファイルプロバイダで開く・書き出す・原本へ書き戻す。 `app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:278–320,1041–1064`、`app/ios/Runner/AppDelegate.swift:510–518,628–632,963–971,1089–1107`、`app/lib/ui/app.dart:175–190` | 選択した OS プロバイダ。読み取りに伴うクラウド取得や再アクセス、書き込み後のクラウド同期があり得る。データは PDF・画像と名前等。 | 選択・書き出し・保存時。前回ワークスペースを復元すると起動時にも既存の参照を再度開き得る。ローカルの保存先を選べる。プロバイダ側通信はその設定に従う。 |
| OS のバックアップ・端末移行。 `app/android/app/src/main/AndroidManifest.xml:7–8`、`app/android/app/src/main/res/xml/backup_rules.xml:3–8`、`app/android/app/src/main/res/xml/data_extraction_rules.xml:3–17`、`app/ios/Runner/AppDelegate.swift:524–532,1117–1121` | Google／Apple のバックアップまたは移行先。除外外の設定、履歴、ライブラリや出力 PDF 等が OS 管理の対象になり得る。配布版の実対象は未確認。 | OS のバックアップ・移行時。利用者は OS 側の設定で制御。署名庫・編集用の一時データ・原本復旧用データには除外措置がある。 |
| コピー。 `app/lib/ocr/ocr_page.dart:223`、`app/lib/ui/workspace_view.dart:1383–1398,1547–1571` | OS クリップボードへ OCR 本文、選択テキスト、または外部リンク URL。OS の端末間クリップボードや貼り付け先による外部移動は未確認。 | 利用者がコピーを選んだ時。PDF 内の外部リンクは表示してコピーできる。リンク先を開く処理は呼ばない。iOS の `UIApplication.shared.open` は OS のアプリ設定用（`AppDelegate.swift:500–508`）。 |
| OS・ストアの診断。出荷アプリの構成は `app/pubspec.yaml:30–46`、`app/android/app/build.gradle.kts:52–57`、両 Cargo.lock、iOS プロジェクト参照を照合。 | OS・ストア基盤が扱うクラッシュ・診断の可能性。実際の送信、ログのフィールド、ユーザー設定とストア集計の関係は未確認。専用クラッシュ収集 SDK や開発者独自の送信起点は見当たらない。広告 SDK の診断は上記 AdMob 経路。 | クラッシュ等の際の OS・ストア側処理。アプリの `debugPrint` や Android `Log.w` はローカルログ呼び出し。OS の診断設定による制御範囲は未確認。 |

### 依存・権限の裏付け

- **広告・課金・ML Kit**。Dart 解決版は Google Mobile Ads 9.2.0、in_app_purchase 3.3.2、Android 0.5.5、StoreKit 0.4.17（`app/pubspec.lock:194–201,234–265`）。Pub キャッシュの `google_mobile_ads-9.2.0/android/build.gradle:71–73` は Ads 25.5.0・UMP 4.0.0、`in_app_purchase_android-0.5.5/android/build.gradle.kts:89` は Billing 9.1.0 を指定。Billing の `MethodCallHandlerImpl.java:268,401,446` は商品、購入、保有購入の各 API を呼ぶ。ML Kit は Gradle で Document Scanner 16.0.0・日本語 Text Recognition 16.0.2 を指定（`app/android/app/build.gradle.kts:52–54`）。
- **iOS の解決範囲**。追跡対象の Podfile／Podfile.lock／Package.resolved は見つからなかった。Runner は生成 Swift Package を参照（`app/ios/Runner.xcodeproj/project.pbxproj:55,207,637–640`）。キャッシュ内の広告プラグイン `Package.swift:16` は GMA 13.11.0 からの版指定、`ios/google_mobile_ads.podspec:18` は ~> 13.11。配布物における GMA・UMP 等の解決版は未確認。キャッシュの StoreKit プラグイン `lib/src/in_app_purchase_storekit_platform.dart:34,237–239` と `StoreKit2/InAppPurchasePlugin+StoreKit2.swift:24,308–331,470–476` を確認。既定の復元は currentEntitlements を使い、別に定義された AppStore.sync の呼び出しを復元本体では確認していない。
- **ネットワーク機能を持つ推移依存**。ロックには http、url_launcher、webview_flutter がある（`app/pubspec.lock:210–217,691–754,787–818`）。キャッシュの pdfrx_engine には URL からの PDF 取得（`lib/src/native/pdf_file_cache.dart:614–615`）、pdfrx には既定エラーバナーの外部リンク（`lib/src/widgets/internals/pdf_error_widget.dart:44–49`）、printing には HTTP フォント等の取得 API（`lib/src/cache.dart:47–67`）、広告プラグインには WebView 登録 API（`lib/src/mobile_ads.dart:136–140`）がある。アプリはローカル PDF ローダー、独自エラーバナーとリンクハンドラ、印刷と共有 API を使用しており、これらの取得・登録 API への呼び出しは確認されない。ネイティブ広告・UMP 内の Web コンテンツは別途確認が必要。pdfium_dart の取得処理はビルドフック（キャッシュの `hook/build.dart:35,52–70`）。
- **リポジトリ内の通信実装**。対象の Dart・Kotlin・Swift・Rust を HTTP、socket、URL、WebView、OS インテントとチャネルの起点から検索。独自 HTTP クライアント、socket 接続、PDF の URL 読み込み、アプリ独自 WebView の使用は確認されなかった。Rust の `core/Cargo.lock`・`app/rust/Cargo.lock` と各 Cargo.toml から独自通信クライアントの採用は確認されず、bridge 側ロックの tokio（1411 行）は名前だけで通信経路と判断していない。GitHub、パッケージ配布元、CI の接続はビルド・開発環境側。
- **Android**。主マニフェストで明示される権限は `ACCESS_NETWORK_STATE`（2 行）。debug/profile のみ同名ファイルの 6 行で明示的に `INTERNET` を付ける。主マニフェストには AdMob アプリ ID（11 行）とバックアップ規則の参照（7–8 行）がある。配布版では SDK 結合後の `INTERNET`、`AD_ID`、`BILLING`、SDK コンポーネント・メタデータを確認する必要がある。
- **iOS**。 `app/ios/Runner/Info.plist:28–35,277–278` に AdMob ID、ATT 説明、SKAdNetwork 登録、カメラ説明。Runner の `PrivacyInfo.xcprivacy:5–35` は Tracking=false、トラッキングドメインと収集データ型が空、Required Reason API は UserDefaults・ファイル時刻・空き容量。Runner の宣言だけで SDK の収集・追跡は判定できない。過去の CI 記録は [P15 §4.4](../research/p15-att-decision.md#44-ci-で確認した結果2026-12-12pr-155-の-ios-ジョブgoogle_mobile_ads-920) にある。

## 2. 開示案との照合

### 食い違い（1 件）

**課金照会の起動時実行が未記載（同じ PR で反映済み。以下は監査時点の記述）。** ポリシー案 `docs/store/privacy-policy-ja.md:55,163–167` は決済・購入完了と再インストール／機種変更時の復元を記載するが、起動時の商品照会、Android の自動保有購入照会（未完了取引の処理を含み得る）、iOS の起動・復帰時の権利確認まで説明していない。ストア案 `docs/store/privacy-data-safety-ja.md:103` の「任意」も、購入そのものの任意性だけでは確定できない。根拠は `app/lib/main.dart:45–50`、`app/lib/purchase/purchase_controller.dart:51–72,115–126,255–295`、`app/lib/purchase/purchase_gateway.dart:187–230`、`app/lib/ui/app.dart:258–259`。アプリからの呼び出しは確定。起動ごとの外部送信やストア申告上の「収集」「任意」の回答は未確認。

### 一致・ソースで解消できた確認

- **広告・同意**。ポリシー案 126、148–156 行、ストア案 15 行の UMP → ATT → 広告要求、許可別の Same App Key／非パーソナライズ、購入状態に基づくスキップはアプリの呼び出し順と一致。広告削除でアプリの明示的な広告初期化がスキップされることは確認できた。SDK 自動起動や、既に初期化した SDK が以後送るデータは配布版で未確認。
- **認識と保存**。ポリシー案 115–117、175–178、188 行と、ストア案 84–95 行の基本経路は一致。Android は明示操作から非バンドル OCR モデルを要求し、スキャンは Play 開発者サービス経由。iOS スキャンは VisionKit、OCR は Vision。検索可能 PDF は端末内に別ファイルで保存。SDK の実送信は下表の確認が残る。
- **OS バックアップ**。ポリシー案 84–87 行の除外設定は、Android の両 XML と `noBackupFilesDir`（`FileAccessChannel.kt:1003`）、iOS の除外属性（`AppDelegate.swift:524–532,1117–1121`）で確認。購入状態・取引 ID の保存が端末内という記載はアプリ自身の保存先について一致。OS バックアップ経由の転送可能性は同案 87 行に記載済み。
- **診断とポリシー導線**。ポリシー案 48、137 行にある独自収集の不在と広告 SDK 診断の区別は実装と一致。OS・ストア診断のデータや設定は別途未確認。アプリ内のポリシーへの URL 導線は今回も見当たらず、ストア案 206 行の現状と一致。掲載 URL と導線の追加は公開準備に残る。

### 残る【要確認】と確認方法

| 項目 | 確認に必要なもの |
|---|---|
| Android 配布権限、iOS Manifest と広告追跡の申告（ポリシー案 110 行、ストア案 73、117、138–148 行） | 配布候補の AAB のマージ済み Manifest と Gradle 解決結果、iOS アーカイブの解決版・全 SDK Manifest・Xcode Privacy Report。目的、関連付け、トラッキング、Required Reason API を照合。 |
| 本番広告の地域・ID・メディエーション、データ種別別の一時的処理・必須／任意、広告削除と ATT（ポリシー案 126、149–153 行、ストア案 53–65、139、203 行） | 本番 AdMob 設定と同梱アダプターを確認。新規・購入済み・購入直後、地域別 UMP の初回と変更、ATT 4 状態、バナー表示とクリックを通信観測。広告削除済みではプロセス起動直後も確認。保持・必須性は SDK 提供者の仕様と照合。 |
| Scanner 固有の項目、OCR 統計・暗号化・申告区分（ポリシー案 117、177–178、203 行、ストア案 32、84–95 行） | モジュール未取得／取得済みで起動、スキャンとダウンロード、取消・再試行、オフライン認識とオンライン復帰を比較。Play 開発者サービス側の通信も観測し、送信項目・共有・保持・回避可否を提供者資料と照合。TLS の宛先や通信量だけでは本文や保持を判定できない。 |
| 課金の転送暗号化、購入履歴の扱い、iOS 返金・復元（ポリシー案 167、203 行、ストア案 32、103、196 行） | ストアテスト環境で起動・購入なし・購入済み・保留・明示復元・返金・オフラインを比較し、実際のストア通信とローカル API を確認。申告区分は購入履歴と決済情報を分け、データ取り扱い条件と照合。 |
| 署名の移行、その他の OS バックアップ、出力 PDF の個別管理（ポリシー案 73、86–87 行） | RD-23 とあわせて配布候補でバックアップ／復元・端末移行を確認し、ライブラリ、出力 PDF、課金設定、共有キャッシュそれぞれの実対象を記録。出力 PDF の管理・削除は公開 UI を確認。 |
| OS 診断、同期待ちのファイルプロバイダ、クリップボード | 診断共有と同期の OS 設定を切り替え、合成資料だけで、アプリプロセスと OS／プロバイダの挙動を切り分ける。 |
| 公開情報・提出運用 | #137 の本人確認として、制定日・改定日、事業者表記等、掲載 URL・改定通知、対象年齢・地域・初回配布機能、問い合わせ先・保持期間、SDK データ削除依頼の対応範囲を確定。独立審査の有無と提出時の設問は現行の提出画面・記録で照合。 |

## 3. PDF・画像・OCR 本文を追跡した結果

1. **閲覧・編集**。ファイル選択・共有受信を OS のローカルファイル参照／プロバイダ参照として受け、ファイルパスから PDFium を開く（`app/lib/ui/workspace_view.dart:1265–1273`、`app/lib/ui/pdf_password.dart:14–21`）。編集・保存は Rust のファイル処理とネイティブの明示的な書き戻し（`app/lib/editor/page_edit_files.dart:44–53,67–83`）。画像書き出しは描画した PNG をファイルへ書く（`app/lib/conversion/image_export_dialog.dart:115–124`）。広告リクエスト組み立て（`google_mobile_ads_gateway.dart:85–98,145–149`）、UMP パラメータ（同 30–35 行）、課金商品照会（`purchase_gateway.dart:187–204`）に PDF、ファイル名、認識テキストを渡す引数はない。
2. **OCR**。PDF ページから PNG を生成し、Flutter の MethodChannel に渡す（`app/lib/ocr/ocr_page.dart:11–39`、`app/lib/ocr/ocr_adapter.dart:229–235`）。Android は認識用 Bitmap を ML Kit の `InputImage` に変換して SDK を呼ぶ。モデル配信要求には API を指定し、画像や結果は渡さない（`OcrChannel.kt:244–245,312–318`）。iOS は PNG を Vision の認識リクエストに渡し、結果を呼び出し元に返す（`AppDelegate.swift:144–167`）。Android SDK に渡した画像・本文の非送信は開示案が引用する ML Kit の資料とアプリ側データフローで支持されるが、閉じた SDK と Play 開発者サービスの内部は未確認。
3. **OCR の出力**。認識結果は Dart 側で表示し、コピー時だけクリップボードへ渡す。検索可能 PDF では認識本文を Rust に渡して透明テキストとして別ファイルに書き込む（`app/lib/ocr/ocr_save_flow.dart:157–175`、`app/rust/src/api/ocr_api.rs:24–59`）。入力 PDF の置換やアップロードをするコードはこのフローに見当たらない。出力 PDF を共有・印刷・クラウド保存・バックアップした際は、その PDF に含まれる OCR テキストも外部に移り得る。

非送信の実機確認には、識別可能な合成 PDF・画像・認識文字列を使い、操作なし、閲覧、編集、スキャン、OCR、広告あり／なし、再接続を比較する。アプリの引き渡し箇所と、アプリ・Google Play 開発者サービス・OS の通信を照合する。暗号化された通信で内容を検査できない場合はその範囲を未確認とし、バイト量の差だけで非送信と結論づけない。
