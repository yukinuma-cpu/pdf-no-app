> 作成: agy（Gemini 4 Hydrogen Medium）2026-12-09、P13 の下調べ。レビュー: Claude。
> **注意**: 出典URL・規約の記述は agy の調査結果で、Claude は未検証。P13 の判断前に公式ページで原文確認すること。
>
> Claude の暫定判断: 案1（ホーム上部、AppBar 直下に余白と区切り線を置いたアンカー型アダプティブバナー）を第一候補とする。ホームの項目は利用者が並べ替えられるため、広告は項目に含めず固定スロットにする（app/lib/home/home_layout.dart の方針と一致）。

Flutter製無料PDFアプリ（Android/iOS・タブレット対応、ホーム画面のみバナー表示、PDF閲覧・編集画面は非表示、買い切り課金で広告削除）に向けたモバイル広告の規約・実装調査報告です。

> 本報告では、公式ドキュメント等で事実を確認できた事項を **【確認済み】**、確認済み事項から導かれる設計上の判断・考察を **【推測・設計考察】**、今回の調査で確証を得られなかった事項を **【未確認】** として区別しています。

---

## 1. Google AdMob バナー広告の配置ポリシー

### 【確認済み】主な禁止事項・推奨事項
Google AdMob のガイドラインでは、「無効なトラフィック（誤クリック）」を防ぐため、以下のルールが定められています。

* **誤タップ誘発・操作要素との近接の禁止**
  * 「次へ」ボタン、カスタムメニューバー、ナビゲーションバー、タブ、チャット入力欄、画像ギャラリーなど、ユーザーが頻繁にタップするインタラクティブ要素の**すぐ近く**にバナー広告を配置することは非推奨（禁止）とされています。
  * コンテンツと操作ボタンの間にバナーを挟み込み、通常操作中に指が広告を横切るようなレイアウトも避ける必要があります。
* **予期せぬ位置への配置・重なりの禁止**
  * スクロールに追従して移動する配置や、メニュー・コンテンツの上に浮かぶ（オーバーラップする）配置はポリシー違反となります。
  * 広告の遅延読み込みによってコンテンツが押し動かされる（レイアウトシフト）ことで意図しない位置に広告が出現し、誤タップを招く実装もNGです。
* **推奨される実装**
  * **アダプティブバナー**を使用し、画面サイズに応じた固定スペースを**事前に確保
**してレイアウト崩れやシフトを防ぐこと。
  * 操作要素から十分な余白を空けるか、**境界線（ボーダー）**を設けて広告とコンテンツを視覚的・物理的に分離すること。
* **違反時のペナルティ**
  * 誤クリックが多いと自動検知された場合、収益の無効化・配信制限・停止のほか、広告タップ時に「サイトにアクセス」等の2段階確認を求める**「確認クリック（Confirmed Click）」**が自動適用されることがあります。

### 出典URL（公式ヘルプ）
* バナー広告に関するガイドライン: https://support.google.com/admob/answer/6135651
* バナー導入の際の禁止事項: https://support.google.com/admob/answer/7397998
* バナー広告の導入における推奨事項: https://support.google.com/admob/answer/9944111
* 確認クリックについて: https://support.google.com/admob/answer/9829986 （関連ページ: https://support.google.com/admob/answer/2998352 ）

---

## 2. `google_mobile_ads` プラグインとタブレット対応

### 【確認済み】基本情報
* **最新版（調査時点）**: `9.2.0`
* **ライセンス**: `Apache License Version 2.0`
* **出典URL**:
  * pub.dev: https://pub.dev/packages/google_mobile_ads
  * 公式Flutterバナー実装ガイド: https://developers.google.com/admob/flutter/banner

### 【確認済み】アンカー型アダプティブバナーの実装要点
1. **サイズ取得**: `didChangeDependencies()` 等で `MediaQuery.sizeOf(context).width.truncate()`（dp単位）を取得し、`AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(width)`（またはより背の高いフォーマット向けの `AdSize.getLargeAnchoredAdaptiveBannerAdSize(width)`）を非同期で呼び出します。
2. **コンテナの厳密なサイズ指定**: ロード完了後、返却された `BannerAd.size.width` / `size.height` を指定した `Container` や `SizedBox` で `AdWidget` をラップします。
3. **タブレット特有の注意点**:
   * **ペイン幅の指定**: タブレットでサイドバーや2ペイン分割（またはiPadOS/Androidのマルチウィンドウ）を用いる場合、デバイス全体の画面幅ではなく**「実際にバナーを配置するコンテンツ領域（ペイン）の幅」**を渡す必要があります。
   * **画面回転対応**: 縦横の回転やウィンドウサイズ変更時に幅が変わるため、ハードコード（例: 360dp固定）は避け、動的に幅を再取得する設計が推奨されます。

### 【確認済み】タブレットでのサイズ仕様
* **標準アンカー型（`getCurrentOrientationAnchoredAdaptiveBannerAdSize`）**:
  * 高さは**最小 50 dp**、最大で**現在の向きの画面高さの 15%** を超えないよう自動計算されます。
  * タブレットの広い横幅（768dp〜1024dp等）では、従来の `728x90` リーダーボードに近い **約 90 dp 〜 110 dp** 程度になるのが一般的です。
* **ラージアンカー型（`getLargeAnchoredAdaptiveBannerAdSize`）**:
  * 非スクロール領域向けで、高さは **50 dp 〜 150 dp**（最大で**画面高さの 20%**）まで拡大されます。

---

## 3. 同意取得・法規制への対応（UMP / iOS ATT / 日本 外部送信規律）

### 3-1. Google UMP SDK（EEA・英国・スイス）
* **【確認済み】要件**: EUユーザー同意ポリシーに基づき、EEA・英国・スイス向けの配信では Google 認定 CMP（`google_mobile_ads` 同梱の UMP SDK）による同意取得が必須です。
* **【確認済み】実装要点**:
  1. アプリ起動ごとに `ConsentInformation.instance.requestConsentInfoUpdate()`を実行し、`ConsentForm.loadAndShowConsentFormIfRequired()` で必要な場合のみ同意ダイアログを表示します。
  2. **Fail-Closed 原則**: `ConsentInformation.instance.canRequestAds()` が `true` になるまで、`MobileAds.instance.initialize()` や広告ロードを実行してはいけません。
  3. **同意撤回導線**: アプリ内の設定画面等に、ユーザーが後から同意内容を変更・撤回できる「プライバシーオプション」の導線を設ける必要があります。
* **出典URL**:
  * Set up UMP SDK (Flutter): https://developers.google.com/admob/flutter/privacy/ump/set-up-ump
  * Ad serving modes (Flutter): https://developers.google.com/admob/flutter/privacy/ump/ad-serving-modes

### 3-2. iOS ATT（App Tracking Transparency）
* **【確認済み】要件**: 他社アプリ・Webサイトを横断するトラッキングや IDFA の取得・利用を行う場合、ガイドライン 5.1.1 等に基づき事前に ATT の許可ダイアログを表示する必要があります。
* **【確認済み】UMP との実行順序**: EEA等では **先に UMP（GDPR）の同意フローを完了させ、その後に iOS の ATT プロンプトを表示**する順序が推奨されます（同時表示や逆順は競合や App Review リジェクトの原因になり得ます）。
* **出典URL**:
  * AdMob Flutter iOS IDFA / ATT ガイド: https://developers.google.com/admob/flutter/privacy/ios/idfa
  * App Store Review Guidelines: https://developer.apple.com/app-store/review/guidelines/

### 3-3. 日本の電気通信事業法「外部送信規律」
* **【確認済み】概要**: 2023年6月施行の改正電気通信事業法により、アプリに組み込まれた広告SDK等が利用者の端末から広告IDや利用履歴等を外部サーバーへ自動送信する場合、対象事業者には利用者への「確認の機会の付与」が義務付けられています。
* **【確認済み】対応方法（実務上最も一般的な「通知又は公表」）**: プライバシーポリシー、設定画面、または専用の外部送信表記ページ等において、以下の3点を分かりやすく掲示します。
  1. **送信される利用者に関する情報の内容**（広告ID、端末情報、アプリ利用履歴 等）
  2. **送信先の者の氏名又は名称**（Google LLC 等）
  3. **利用者の情報の利用目的**（ターゲティング広告の配信、広告効果測定 等）
* **【推測・設計考察】PDFアプリにおける該当性**: 外部送信規律は原則として「電気通信事業」に該当するサービス（SNS、オンライン共有・情報配信等）が対象であり、完全ローカル完結型ツールの法的該当性は機能仕様（クラウド連携や共有機能の有無など）に依存します（個別アプリが法的義務対象に該当するかの確定判断は**【未確認】**）。ただし、総務省は対象外事業者にも同様の配慮（透明性確保）が望ましいとしており、広告SDKを搭載する場合は上記3点をプライバシーポリシー等に明記しておくのが実務上安全です。
* **出典URL（総務省）**:
  * 外部送信規律 メインページ: https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu.html
  * 法令・ガイドライン・手引き等: https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu_00001.html
  * 外部送信規律 FAQ: https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu_00002.html

---

## 4. 買い切り課金（`in_app_purchase`）による広告SDK初期化停止の注意点

### 【確認済み】基本仕様
* **プラグイン**: `in_app_purchase`（https://pub.dev/packages/in_app_purchase ）

* **商品タイプ**: 買い切り型の広告削除は **非消費型（Non-consumable）** として登録します。
* **購入復元の必須要件**: App Store 等の審査要件上、非消費型課金には UI 上に「購入を復元（Restore Purchases）」ボタンを実装し、`InAppPurchase.instance.restorePurchases()` を呼べるようにする必要があります。
* **ストリーム処理**: `restorePurchases()` は戻り値ではなくグローバルな `purchaseStream` に `PurchaseStatus.restored` / `purchased` を非同期で流します。処理完了後は必ず `completePurchase()` を呼び出してキューから完了させる必要があります。

### 【確認済み】オフライン時の制約と対応策
* **オフライン復元不可**: App Store / Google Play ともに購入履歴の照会にはストアサーバーとの通信が必須であるため、**完全オフライン環境では `restorePurchases()`は機能しません**（失敗または空リストになります）。
* **推奨設計（オフラインファースト）**:
  1. 購入または復元が成功した時点で、端末内のローカルストレージ（`SharedPreferences` や `flutter_secure_storage` 等）にエンタイトルメントフラグ（例: `isAdsRemoved = true`）を保存します。
  2. アプリ起動時は**まずローカルフラグを確認**し、`true` の場合は **UMP同意確認・ATTプロンプト・`MobileAds.instance.initialize()` のいずれも実行しない**ようにします。
  3. 起動時に毎回 `restorePurchases()` の完了を待って広告初期化を判定すると、オフライン起動時に誤って広告SDKが初期化される原因になります。

### 【推測・設計考察】課金済みユーザーへの境界ケース
* **再インストール直後など**: ローカルフラグが未設定の状態で起動すると無料ユーザーとして広告初期化が走りますが、オンライン時にユーザーが「購入を復元」を実行して `restored` を受け取った時点で即座にフラグを `true` に更新し、表示中の `BannerAd` を `dispose()` してUIから非表示にします。
* **初期化済みSDKの停止**: 一度 `MobileAds.instance.initialize()` を実行した後に同一セッション内でSDKプロセス自体を完全にアンロード・終了できる公式APIが存在するかは**【未確認】**です（実務上はウィジェットの `dispose()` と以降のリクエスト停止で対応します）。

---

## 5. AdMob 以外の広告ネットワーク候補

* **AppLovin MAX (`applovin_max`)**: 複数ネットワークのリアルタイム入札（ヘッダービディング）とメディエーションにより高eCPMを狙える公式プラグイン。大規模トラフィックやゲーム等で強みを発揮する一方、単体バナーのみの軽量アプリには構成が大掛かりになりやすい。
  * URL: https://pub.dev/packages/applovin_max
* **Unity Ads (`unity_ads_plugin`) / Unity LevelPlay**: 動画リワードやゲーム系広告在庫に強みがありバナーにも対応（`unity_ads_plugin` はコミュニティ製）。ただしゲーム向けクリエイティブが多く、ビジネス・ユーティリティ系PDFアプリとは広告商材の親和性に注意が必要。
  * URL: https://pub.dev/packages/unity_ads_plugin
* **Yandex Mobile Ads (`yandex_mobileads`)**: 東欧・CIS地域や一部アジア圏で高いフィルレートとアダプティブバナー対応を持つネットワーク。日本・欧米中心のアプリでは主要候補というより地域補完向け。

---

## 6. ストア審査（App Store / Google Play）での注意点

### 6-1. 子供向け指定（Kids Category / ファミリーポリシー）
* **【確認済み】**:
  * **App Store（ガイドライン 1.3）**: 「キッズカテゴリ」または子供向けアプリでは、行動ターゲティング広告の禁止、**人間によって事前審査（Human-reviewed）されたコンテキスト広告のみ許可**、課金や外部リンクへのペアレンタルゲート必須、IDFA/ATT利用の実質的制限が課されます。
  * **Google Play（ファミリーポリシー）**: ターゲット層に子供を含む場合、**Google 認定の「ファミリー向け自己認定広告 SDK」**の使用が義務付けられ、パーソナライズ広告および広告ID（AD_ID）の収集・送信が厳しく制限されます。
* **【推測・設計考察】PDFアプリでの方針**: PDF閲覧・編集アプリを一般・ビジネス向けとして配信する場合、**両ストアの対象年齢設定で「子供向け（Kids Category / 13歳未満対象）」に含めない**よう明確に設定し、ストア画像や説明文も子供向けと誤認されない表現に統一することが重要です。

### 6-2. プライバシーラベル（App Store）/ データセーフティ（Google Play）
* **【確認済み】**:
  * **App Store（App Privacy / ガイドライン 5.1.1）**: アプリ内および App StoreConnect 双方にプライバシーポリシーURLの記載が必須です。App Privacy ラベルでは、AdMob SDK が収集するデータ（広告データ、デバイスID/IDFA、診断データ等）を「トラッキングに使用されるデータ」等として正確に申告する必要があります。
  * **Google Play（データ セーフティ）**: AdMob 等のサードパーティSDKが送信するデータ（デバイスまたはその他のID＝広告ID、アプリ操作履歴、診断情報等）を含めて申告する必要があります。
* **【推測・設計考察】**: 広告削除課金後はSDK初期化を止める設計であっても、無料版ユーザーが利用する範囲でSDKが収集し得る最大範囲を基準に両ストアへ申告しておく必要があります。
* **出典URL**:
  * App Store Review Guidelines: https://developer.apple.com/app-store/review/guidelines/
  * App Store App Privacy Details: https://developer.apple.com/app-store/app-privacy-details/
  * Google Play データ セーフティ: https://support.google.com/googleplay/android
-developer/answer/10787469
  * Google Play ファミリー ポリシー: https://support.google.com/googleplay/android-developer/answer/9893335
  * Google Play 広告ポリシー: https://support.google.com/googleplay/android-developer/answer/9855168

---

## 7. ホーム画面バナーの推奨配置案（3案）と誤タップ評価

前提条件：**「ホーム画面のみ表示」「Android/iOS・タブレット対応」「課金で広告削除」**を踏まえた評価です。

### 案1: ホーム画面・上部固定（AppBar／検索バー直下）アンカー型アダプティブバナー【最推奨】
* **レイアウト構成**:
  * 上部 `AppBar`（タイトル、設定、広告削除ボタン）の下に、明確な余白（8〜16dp）と境界線（`Divider`）を挟んでアンカー型アダプティブバナーを固定配置し、その下にPDFファイル一覧を配置する。
  * タブレットの2ペイン構成時は、一覧ペインの上部幅に合わせて計算する。
* **誤タップ観点の評価（◎ 最も安全）**:
  * ユーザーの親指が頻繁に動く画面下部（ボトムナビゲーションや右下の「＋（PDFを開く/作成）」FAB）から物理的に最も離れており、誤タップ率が極めて低い。
  * 固定枠を事前確保するため、一覧読み込みによるレイアウトシフトも起きない。
  * *注意点*: AppBar の検索アイコンやメニューボタンと直結しないよう、十分な上下マージンを取ること。

### 案2: ホーム画面・最下部固定アンカー型アダプティブバナー（独立フッター領域）
* **レイアウト構成**:
  * `SafeArea` 内の画面最下部に、ロード前から固定高のコンテナを確保してアンカー型アダプティブバナーを配置する。
  * **重要条件**: ホーム画面に `BottomNavigationBar` がある場合はその直上に密着させない（AdMob の非推奨配置に該当しやすいため、タブレット／スマホともにナビゲーションは上部タブやドロワー／サイドレールへ逃がすか、明確な境界線・十分な余白と FAB の離隔を確保する）。
* **誤タップ観点の評価（△〜○ 条件付きで良好）**:
  * 視認性・収益性が高く、スクロールによる追従誤タップは起きない。
  * 一方でスマートフォンの片手操作における親指の自然な到達圏にあるため、下部に「ファイルを開く」「スキャン」等のボタンや FAB を置く場合は、誤タップ防止のためボタンとの間に明確な距離（余白＋区切り）を設ける設計が必須。

### 案3: ホーム画面・PDFファイル一覧の末尾（スクロール最下部フッター）配置
* **レイアウト構成**:
  * ホーム画面のファイル一覧（`ListView` / `GridView`）の最終アイテムの下に、十分な余白と仕切り線を置いたフッター領域としてバナーを配置する（例: 「最近のファイル」をすべて見終わった後の最下部）。
* **誤タップ観点の評価（○ 誤タップ少・ただし初期表示に注意）**:
  * PDFファイルを選ぶ通常の操作中はバナーが画面下部へ押し出される（またはスクロール外にある）ため、誤タップが起きにくい。課金で広告を削除した際もリスト構造が自然に詰まる。
  * *注意点*: ファイルが0〜2件しかない初期状態では、バナーが画面中央付近に露出する。一覧の読み込み中やファイル追加時にバナーが急に動いて誤タップを誘発しないよう、アイテム数に関わらず固定スロットとして安定表示させる配慮が必要。また、ファイル数が多いヘビーユーザーほどバナーまでスクロールせず収益性は低下する。
