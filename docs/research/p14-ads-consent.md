# P14 調査: 広告（NPA）・同意管理（UMP）・ストア申告・各国法対応

> 確認日: `2026-12-12`（対象: Flutter / `google_mobile_ads` 9.2.0、ホーム画面 Anchored Adaptive Banner のみ、`nonPersonalizedAds: true`、UMP 使用・ATT 非表示予定、一般向けアプリ・独自外部送信/解析 SDK なし、広告削除/応援課金はストア IAP。参照: `docs/DECISIONS.md` D-002・D-004・D-016、`docs/research/2026-12-09-ads-policy-agy.md`、`docs/store/privacy-policy-ja.md`、`docs/store/privacy-data-safety-ja.md`）

## 結論の要約

> **Claude レビュー注記（2026-12-12）**: 要約 4 の「ATT なしは審査でリジェクトリスクが高い」は根拠が不十分なため【要確認】とする。Apple の規定（App Store Review Guidelines 5.1.2、User Privacy and Data Use）で ATT が必要なのは「トラッキング」（他社のデータと結び付けた広告・データブローカーへの共有）を行う場合で、ATT を表示しなければ IDFA はゼロ値になる。判断は、CI の iOS ビルド成果物に含まれる Google Mobile Ads SDK の `PrivacyInfo.xcprivacy`（`NSPrivacyTracking`・`NSPrivacyTrackingDomains`）と Google の App Store データ開示ガイドを確認してから行う。`NSPrivacyTracking` が true の場合は、UMP の後に ATT を表示する実装へ切り替える（追加費用なし。方針変更としてオーナーへ報告）。

1. **NPA（`nonPersonalizedAds: true`）でも EEA・英国・スイスでは同意取得が必須**。ターゲティングに使わなくても、フリークエンシーキャップ・不正防止等のための端末アクセス（広告 ID / ローカル保存）に ePrivacy 指令上の同意が要るため、Google 認定 CMP（UMP SDK）とアプリ内「プライバシー設定」再表示導線が必須。
2. **米国州プライバシー法（CPRA 等）**では、AdMob の「米国州の規制」メッセージ（RDP / IAB GPP 対応）を配信・設定する運用が推奨・標準。
3. **日本（電気通信事業法・外部送信規律）**はローカル完結ツールへの法的該当性は機能仕様に依存するが、実務上はプライバシーポリシーへの「3 事項」公表で対応するのが安全。
4. **iOS ATT 非表示の運用**は、Google Mobile Ads SDK が `PrivacyInfo.xcprivacy`（SDK 11.2.0+ に同梱）で Device ID 等を開示しており、`nonPersonalizedAds: true` でも **ATT なしは App Store 審査（5.1.2）でリジェクトリスクが高い**ため注意が必要（実機・ビルド時の `PrivacyInfo.xcprivacy` 内容は【未検証】）。
5. **Android `AD_ID` 権限**は `google_mobile_ads` が自動マージするため、NPA のみでも Play Console の「広告 ID の宣言」およびデータセーフティ申告が必須。

---

## 1. 非パーソナライズ広告（NPA）でも同意が必要な地域と理由

### 1.1 対象地域と要件（EEA・英国・スイス）

| 項目 | 要件・内容 |
|---|---|
| **対象地域** | 欧州経済領域（EEA）、英国（UK）、スイス |
| **適用される枠組み** | Google「EU ユーザー同意ポリシー（EU User Consent Policy）」、GDPR / UK GDPR、ePrivacy 指令 / PECR |
| **IAB TCF / 認定 CMP 要件** | EEA・英国・スイスのユーザーに AdMob 広告を配信する場合、**IAB TCF（Transparency and Consent Framework）に統合された Google 認定 CMP**（例: Google UMP SDK）の使用が必須（2024 年 1 月以降の Google 要件）。 |

* 出典: [Google AdMob ヘルプ — EU ユーザー同意ポリシー / 認定 CMP 要件](https://support.google.com/admob/answer/13554116)（確認日: 2026-12-12）
* 出典: [Google — EU ユーザー同意ポリシー](https://www.google.com/about/company/user-consent-policy/)（確認日: 2026-12-12）

### 1.2 NPA でも同意が必要な理由と「限定広告（Limited Ads）」との違い

* **なぜ NPA（`nonPersonalizedAds: true`）でも同意が必要か**:
  * NPA はユーザーの行動データに基づく「広告のパーソナライズ」を行いませんが、Google の解釈する **ePrivacy 指令（および英国 PECR）**上、**フリークエンシーキャップ（表示回数制限）、集計レポート、不正・悪用防止**のために端末上の情報（Cookie、ローカルストレージ、モバイル広告 ID〔AAID / IDFA〕等）へアクセス・保存が行われます。
  * そのため、NPA を配信する場合であっても、端末へのアクセス・保存に関する**法的有効な同意（IAB TCF Purpose 1 等）**が必須とされています。
* **限定広告（Limited Ads）との違い**:

| 比較項目 | 非パーソナライズ広告（NPA） | 限定広告（Limited Ads） |
|---|---|---|
| **発動条件** | 同意取得済み＋アプリ側で `nonPersonalizedAds: true` 指定等 | 認定 CMP 未導入、またはユーザーが同意を拒否した場合のフォールバック（Programmatic Limited Ads 等） |
| **パーソナライズ** | なし（コンテキスト情報等に基づく配信） | なし |
| **端末アクセス（Cookie / 広告 ID 等）** | あり（フリークエンシーキャップ・不正検知等のため、**同意が必要**） | 原則制限（無効トラフィック検知専用の仕組みのみを使用し、同意なしでも配信可能な設計） |

* 出典: [Google AdMob ヘルプ — 欧州の規制メッセージと非パーソナライズ広告 / 限定広告](https://support.google.com/admob/answer/9012903)（確認日: 2026-12-12）
* 出典: [Google AdMob ヘルプ — 限定広告（Limited Ads）について](https://support.google.com/admob/answer/10105530)（確認日: 2026-12-12）

---

## 2. 米国の州プライバシー法（CPRA など）と RDP・UMP メッセージ

| 項目 | 内容 |
|---|---|
| **対象となる主な州法** | カリフォルニア州（CCPA / CPRA）、バージニア州（VCDPA）、コロラド州（CPA）、コネチカット州（CTDPA）、ユタ州（UTDPA）、テキサス州等、包括的プライバシー法が施行されている米国の各州 |
| **制限付きデータ処理（RDP）** | RDP が有効になると、Google はプロファイル作成やパーソナライズ広告への個人データ利用を停止し、対象州法上の「サービスプロバイダ／処理者」として動作する（結果として非パーソナライズ相当の配信となる）。 |
| **UMP「米国州の規制」メッセージの要否** | AdMob 管理画面（プライバシーとメッセージ）で「米国州の規制（US state regulations）」メッセージを作成・公開すると、UMP SDK が対象州のユーザーにオプトアウト導線（「個人情報を販売または共有しない」等）を表示し、**IAB Global Privacy Platform（GPP）シグナル**を自動記録して Google Mobile Ads SDK へ RDP を連携する。 |
| **NPA のみの場合の考え方** | アプリが常に `nonPersonalizedAds: true` のみを送る場合でも、Google Mobile Ads SDK が広告 ID・IP 等を扱うため、対象州のユーザー向けに **RDP を適用する構成**（AdMob の「米国州の規制」メッセージ公開＋UMP 連携、または広告リクエストへの `rdp` パラメータ付与等）にしておくことがコンプライアンス上安全。なお、小規模事業者が各州法の適用閾値（売上高・処理データ件数等）に該当するかは事業規模によるため、法的な適用要否の最終判断はオーナー確認が必要（【未検証：本アプリの適用閾値該当性】）。 |

* 出典: [Google AdMob ヘルプ — 制限付きデータ処理（RDP）と米国州の規制](https://support.google.com/admob/answer/9561022)（確認日: 2026-12-12）
* 出典: [Google AdMob ヘルプ — 米国州の規制メッセージを作成する](https://support.google.com/admob/answer/13554020)（確認日: 2026-12-12）
* 出典: [Google Developers — UMP / GPP と RDP（Flutter / Android / iOS）](https://developers.google.com/admob/flutter/privacy/ump/us-states)（確認日: 2026-12-12）

---

## 3. 日本（電気通信事業法の外部送信規律）

### 3.1 通知・公表の要否

* **規律の概要**: 電気通信事業法第 27 条の 12 に基づき、利用者の端末から外部へ情報送信を指令する（広告 SDK やタグ等を組み込む）場合、「通知・公表」「同意の取得」「オプトアウト措置」のいずれかが必要。
* **対象サービス（電気通信事業法施行規則 第 22 条の 2 の 27 の 4 類型）**:
  1. 利用者間のメッセージ媒介サービス（メール、チャット等）
  2. SNS、電子掲示板、動画共有、オンラインモール等
  3. オンライン検索サービス
  4. 各種情報のオンライン提供サービス（ニュース、電子書籍、地図等）
* **本アプリへの該当性と方針**:
  * 本アプリは原則オフライン・ローカル完結の PDF 閲覧・編集ツールであり、独自サーバーやクラウド共有・メッセージ媒介を持たないため、上記 4 類型に直接該当するかは機能仕様に依存し、法的義務の確定判断は **【未検証】**（`docs/research/2026-12-09-ads-policy-agy.md` §3-3 と同趣旨）。
  * ただし総務省は対象外事業者にも透明性確保の配慮を推奨しているため、**プライバシーポリシーに法定 3 事項を明記して「公表」する対応をとるのが実務上安全**（既存の `docs/store/privacy-policy-ja.md` 第 5.3 項で対応済み・SDK 確定後に文言確定）。

### 3.2 プライバシーポリシーに書くべき 3 事項

| 必須記載項目 | 本アプリ（AdMob 採用時）での記載内容案 |
|---|---|
| **1. 送信される利用者に関する情報の内容** | 広告識別子（AAID / IDFA 等）、IP アドレス（おおよその位置情報）、端末・アプリ情報、広告の表示・操作履歴、診断・パフォーマンス情報 |
| **2. 情報の送信先となる者の氏名又は名称** | Google LLC（サービス名だけでなく事業者名・法人名を明記） |
| **3. 利用者の情報の利用目的** | 広告の配信・表示、広告効果測定、不正クリック防止・セキュリティ確保、SDK の性能改善 |

* 出典: [総務省 — 電気通信事業法 外部送信規律](https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu.html)（確認日: 2026-12-12）
* 出典: [総務省 — 外部送信規律 FAQ / ガイドライン等](https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu_00002.html)（確認日: 2026-12-12）

---

## 4. ブラジル（LGPD）、カナダ、韓国、その他 UMP 対応地域

| 地域・法令 | UMP 専用メッセージの有無 | 要件・実務上の扱い |
|---|---|---|
| **ブラジル（LGPD）** | AdMob の「プライバシーとメッセージ」に専用テンプレートはなし（欧州・米国州が主） | ブラジル IP からの広告リクエストは Google 認定広告テクノロジープロバイダに自動制限される。プライバシーポリシーへの明記と、`nonPersonalizedAds: true` による非パーソナライズ配信で整合しやすい。 |
| **カナダ（PIPEDA / ケベック州 Law 25）** | UMP 専用メッセージなし | 明示または黙示の同意・透明性確保が必要。iOS では ATT（実施する場合）、全プラットフォームでプライバシーポリシー記載と広告パーソナライズ制限で対応。 |
| **韓国（PIPA）** | UMP 専用メッセージなし | 個人情報の収集・第三者提供・越境移転等についてプライバシーポリシーでの明確な開示が必要。 |
| **その他（オーストラリア等）** | UMP 専用メッセージなし | 起動時の UMP 初期化フローを全地域共通で通し、プライバシーポリシーで外部 SDK のデータ処理を明記する。 |

* 出典: [Google AdMob ヘルプ — ブラジル（LGPD）への対応](https://support.google.com/admob/answer/9955794)（確認日: 2026-12-12）
* 出典: [Google AdMob ヘルプ — プライバシーとメッセージ（対応規制）](https://support.google.com/admob/answer/10113004)（確認日: 2026-12-12）

---

## 5. UMP の実装で必須の事項（`google_mobile_ads` 9.2.0）

本アプリは**一般向けであり、子ども向けではない**前提（D-002・`docs/store/privacy-policy-ja.md` 第 9 条）での必須実装は以下のとおりです。

| 実装項目 | 必須要件・API（Flutter `google_mobile_ads` 9.2.0） | 注意点 |
|---|---|---|
| **1. 起動時の同意情報更新** | アプリ起動ごとに `ConsentInformation.instance.requestConsentInfoUpdate(params, success, error)` を呼ぶ。 | 広告削除の買い切り課金済みユーザー（ローカルフラグが `true`）は UMP も `MobileAds.instance.initialize()` も呼ばない（`docs/research/2026-12-09-ads-policy-agy.md` §4）。 |
| **2. 同意フォームの自動表示** | 更新成功コールバック内で `ConsentForm.loadAndShowConsentFormIfRequired((FormError? error) { ... })` を呼ぶ。 | 対象地域（EEA 等）で未同意の場合のみ表示される。 |
| **3. `canRequestAds()` の確認** | `await ConsentInformation.instance.canRequestAds()` が `true` のときのみ `MobileAds.instance.initialize()` と広告ロードを実行する（Fail-Closed）。 | `requestConsentInfoUpdate()` 完了前（または失敗時でもキャッシュがある場合を除き）は原則広告を初期化しない。なお失敗時フォールバックとして前回キャッシュに基づく `canRequestAds()` 確認が公式ガイドにある。 |
| **4. プライバシー設定の再表示導線** | `ConsentInformation.instance.getPrivacyOptionsRequirementStatus()` が `PrivacyOptionsRequirementStatus.required` を返す場合、アプリ内の設定画面等にボタンを表示し、タップ時に `ConsentForm.showPrivacyOptionsForm(...)` を呼ぶ。 | 起動時に自動表示してはいけない。`required` でない地域（日本等）ではボタンを非表示にする。 |
| **5. 子供向け設定（TFUA / TFCD）** | 本アプリは一般向けのため、原則 `ConsentRequestParameters(tagForUnderAgeOfConsent: false)` とし、広告側の `RequestConfiguration` でも `tagForChildDirectedTreatment: TagForChildDirectedTreatment.no`（または未指定）、`tagForUnderAgeOfConsent: TagForUnderAgeOfConsent.no` とする。 | UMP の `tagForUnderAgeOfConsent` は Google Mobile Ads SDK 側へ自動引き継ぎされない仕様のため、将来子ども向け判定を入れる場合は両方に設定が必要。 |

* 出典: [Google Developers — Set up UMP SDK (Flutter)](https://developers.google.com/admob/flutter/privacy/ump/set-up-ump)（確認日: 2026-12-12）
* 出典: [Google Developers — RequestConfiguration / 子ども向け・同意年齢未満タグ (Flutter)](https://developers.google.com/admob/flutter/targeting)（確認日: 2026-12-12）

---

## 6. iOS の ATT・SKAdNetwork・App Privacy・Privacy Manifest

### 6.1 ATT を出さない運用は許されるか（IDFA 不使用・NPA のみの場合）

* **Apple の定義**: App Tracking Transparency（ATT、ガイドライン 5.1.2(i)）は、IDFA の取得だけでなく「自社アプリで収集したデータを他社アプリ・Web サイトのデータと紐づけてターゲティング広告や広告効果測定に使うこと（トラッキング）」全般に対して許可を要求します。
* **Google Mobile Ads SDK と NPA の実態**:
  * Google Mobile Ads SDK（iOS 11.2.0 以降）は `PrivacyInfo.xcprivacy` を同梱しており、SDK が収集し得るデータ（Device ID、おおよその位置情報〔IP 由来〕、広告データ、製品インタラクション、診断データ等）を宣言しています。
  * **`nonPersonalizedAds: true` を指定して ATT を出さない場合でも、Google Mobile Ads SDK 自体がバイナリに含まれ、Apple 定義上の「トラッキング」や Device ID 収集に該当し得る挙動・マニフェスト宣言を持つため、ATT プロンプトなしでの提出は App Store Review（ガイドライン 5.1.1 / 5.1.2）でリジェクトされる事例が多い**点に注意が必要です。
  * 【未検証】: `google_mobile_ads` 9.2.0 が依存する iOS 版 Google Mobile Ads SDK の正確なバージョン、およびその `PrivacyInfo.xcprivacy` 内で `NSPrivacyTracking` が `true` に設定されているか否かは、実際の iOS ビルド（CocoaPods / SPM で取得した実ファイルと Xcode Privacy Report）での確認が必要です。
* **設計上の判断ポイント**:
  * 「ATT を絶対に出さない」方針を維持する場合は、App Store Connect の「App のプライバシー」で「トラッキングに使用（Used to Track You）＝ いいえ」と整合させられるか（かつ SDK の `PrivacyInfo.xcprivacy` と矛盾しないか）をビルド時の Xcode Privacy Report で必ず確認する必要があります。矛盾する場合は、**① UMP 後に ATT プロンプトを表示する構成へ変更する**か、**② AdMob 以外の非トラッキング広告／広告方式を再検討する**必要があります。

### 6.2 SKAdNetwork の扱い

* **ATT との関係**: SKAdNetwork は Apple が提供するプライバシー保護型の広告効果測定（インストール帰属計測）であり、**SKAdNetwork の利用自体は ATT の許可ダイアログを必要としません**。
* **設定要否**: Google Mobile Ads SDK を使う場合、`Info.plist` に `SKAdNetworkItems`（Google 等の `SKAdNetworkIdentifier`）を追加することが公式ガイドで推奨されています（未設定でも動作はしますがコンソール警告や収益・計測低下の原因になります）。

### 6.3 App Store「App Privacy」での Google Mobile Ads SDK 申告項目

Google 公式の iOS データ開示ガイド（`https://developers.google.com/admob/ios/privacy/data-disclosure` / `https://developers.google.com/admob/ios/app-privacy`）に基づく申告対象は以下のとおりです（導入バージョンの `PrivacyInfo.xcprivacy` との最終照合が必須）。

| データタイプ | 収集 | 用途（例） | 備考 |
|---|---|---|---|
| **位置情報 ＞ おおよその位置情報** | はい | サードパーティの広告、アナリティクス | IP アドレスから推定 |
| **識別子 ＞ デバイス ID** | はい | サードパーティの広告、アナリティクス | IDFA、IDFV 等 |
| **使用状況データ ＞ 製品の操作** | はい | サードパーティの広告、アナリティクス | 起動・タップ等 |
| **使用状況データ ＞ 広告データ** | はい | サードパーティの広告、アナリティクス | 表示された広告等 |
| **診断 ＞ クラッシュデータ** | はい | サードパーティの広告、アナリティクス、アプリの機能 | ユーザー非紐付け（Not Linked）が一般的 |
| **診断 ＞ パフォーマンスデータ** | はい | サードパーティの広告、アナリティクス、アプリの機能 | 起動時間・ハング率等 |
| **診断 ＞ その他の診断データ** | 条件による | — | `PrivacyInfo.xcprivacy` に含まれる場合のみ |

### 6.4 プライバシーマニフェスト（`PrivacyInfo.xcprivacy`）の同梱

* Google Mobile Ads SDK for iOS **11.2.0 以降**には、SDK 側が収集するデータや利用 API を宣言した `PrivacyInfo.xcprivacy` が**SDK 側に標準同梱**されています。
* ただしアプリ本体側（`Runner` ターゲット）でも `UserDefaults` やファイルタイムスタンプ等の Required Reason API を使う場合（または他プラグイン分）は、アプリ側の `PrivacyInfo.xcprivacy` が別途必要になるため、ビルド時に **Xcode の Privacy Report（Generate Privacy Report）** を出力して確認します。

* 出典: [Apple Developer — App Store Review Guidelines 5.1.2](https://developer.apple.com/app-store/review/guidelines/#data-use-and-sharing)（確認日: 2026-12-12）
* 出典: [Apple Developer — App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)（確認日: 2026-12-12）
* 出典: [Google Developers — Prepare for iOS 14+ / ATT / SKAdNetwork (AdMob iOS)](https://developers.google.com/admob/ios/ios14)（確認日: 2026-12-12）
* 出典: [Google Developers — App Store data disclosure (AdMob iOS)](https://developers.google.com/admob/ios/privacy/data-disclosure)（確認日: 2026-12-12）

---

## 7. Android の `AD_ID` 権限・広告 ID ポリシー・データ セーフティ

### 7.1 NPA でも `com.google.android.gms.permission.AD_ID` は必要か

* **自動マージと宣言の必要性**:
  * `google_mobile_ads` 9.2.0（依存する Google Mobile Ads Android SDK 25.5.0）は、ライブラリ側のマニフェストに `<uses-permission android:name="com.google.android.gms.permission.AD_ID" />` を含んでおり、ビルド時にアプリのマージ済み `AndroidManifest.xml` に**自動追加**されます。
  * Android 13（API 33）以降をターゲットとする場合、この権限がマニフェストに含まれていると Google Play Console の「アプリのコンテンツ ＞ 広告 ID」で「広告 ID を使用するか＝はい」および用途（広告・マーケティング、アナリティクス等）の申告が必須になります（`nonPersonalizedAds: true` でも SDK が不正防止や計測等で広告 ID にアクセスし得るため、権限を明示的に削除しない限り申告が必要）。
  * もし広告 ID を一切使わない構成にする場合はマニフェストで `tools:node="remove"` を指定する手段もありますが、Google Mobile Ads SDK の標準的な収益・不正検知要件と競合し得るため、通常は SDK 同梱のまま宣言します。

### 7.2 Google Play の広告 ID ポリシー

* 広告目的の永続的端末識別子（IMEI 等）の利用は禁止されており、リセット可能な **Android 広告 ID（AAID）** を使用する必要があります。
* ユーザーが OS 設定で広告 ID を削除またはオプトアウトした場合、システムはゼロ埋め文字列（`00000000-0000-0000-0000-000000000000`）を返し、アプリ・SDK はこれを尊重する必要があります（Google Mobile Ads SDK は標準で対応）。
* 本アプリは子ども向け（ファミリーポリシー対象）ではないため、AAID の利用制限対象外です。

### 7.3 Google Play「データ セーフティ」での Google Mobile Ads SDK 申告項目

Google 公式の Android データ開示ガイド（`https://developers.google.com/admob/android/play-data-disclosure`）に基づく申告項目は以下のとおりです（`docs/store/privacy-data-safety-ja.md` §1.2(B) と整合）。

| データカテゴリ / タイプ | 収集 | 共有 | 目的 |
|---|---|---|---|
| **位置情報 ＞ おおよその位置情報** | はい | はい | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス |
| **アプリのアクティビティ ＞ アプリの操作** | はい | はい | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス |
| **アプリの情報とパフォーマンス ＞ クラッシュログ** | はい | はい | アナリティクス、不正行為防止・セキュリティ・コンプライアンス |
| **アプリの情報とパフォーマンス ＞ 診断** | はい | はい | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス |
| **デバイスまたはその他の ID**（AAID、App Set ID 等） | はい | はい | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス |

* 暗号化: 転送中はすべて TLS で暗号化（「はい」）。

* 出典: [Google Play Console ヘルプ — 広告 ID（Advertising ID）](https://support.google.com/googleplay/android-developer/answer/6048248)（確認日: 2026-12-12）
* 出典: [Google Developers — Google Play data disclosure (AdMob Android)](https://developers.google.com/admob/android/play-data-disclosure)（確認日: 2026-12-12）
* 出典: [Google Play Console ヘルプ — データ セーフティ](https://support.google.com/googleplay/android-developer/answer/10787469)（確認日: 2026-12-12）

---

## 8. 結論: 本アプリで「やること」一覧

### 8.1 実装（コード・設定ファイル）

* [ ] `google_mobile_ads` 9.2.0 を導入し、ホーム画面（AppBar 直下等）に Anchored Adaptive Banner を配置する。
* [ ] 広告削除課金（買い切り非消費型）のローカルフラグが `true` の場合、起動時に UMP も `MobileAds.instance.initialize()` も実行しない。
* [ ] 未課金時は起動ごとに `ConsentInformation.instance.requestConsentInfoUpdate()` → `ConsentForm.loadAndShowConsentFormIfRequired()` を呼び、`await ConsentInformation.instance.canRequestAds()` が `true` になってから `MobileAds.instance.initialize()` と広告ロードを行う。
* [ ] `AdRequest(nonPersonalizedAds: true)` で広告をリクエストする。
* [ ] 設定画面等に、UMP の `getPrivacyOptionsRequirementStatus() == PrivacyOptionsRequirementStatus.required` のときのみ表示される「プライバシー設定」ボタンを追加し、`ConsentForm.showPrivacyOptionsForm()` を呼ぶ。
* [ ] `RequestConfiguration` および `ConsentRequestParameters` は一般向け（`tagForUnderAgeOfConsent: false` 等）として明示設定する。
* [ ] **iOS**: `Info.plist` に `GADApplicationIdentifier` と `SKAdNetworkItems` を設定し、Xcode ビルドで `PrivacyInfo.xcprivacy`（`NSPrivacyTracking` の値を含む）と Privacy Report を実確認する。ATT 非表示のままで審査通過が見込めるか、または ATT 実装に切り替えるかをこの結果で最終判断する。
* [ ] **Android**: `AndroidManifest.xml` に `APPLICATION_ID` を設定し、マージ済みマニフェストに `AD_ID` 権限が含まれることを確認する。

### 8.2 プライバシーポリシー記載（`docs/store/privacy-policy-ja.md` 更新）

* [ ] 第 5.2 項・第 5.3 項の【要確認】を解消し、AdMob（Google LLC）の外部送信 3 事項（送信情報・送信先 `Google LLC`・利用目的）を確定記載する。
* [ ] 第 5.4 項に、非パーソナライズ広告（NPA）での配信方針、EEA・英国・スイス向けの UMP 同意確認とアプリ内「プライバシー設定」からの再設定導線、米国州向け（RDP）の扱いを反映する。
* [ ] ATT を実装しない方針を確定した場合、第 4.3 項・第 5.4 項の ATT 関連記述（「実施する場合のみ」等）を実態に合わせて整理する。

### 8.3 ストア申告（App Store Connect / Google Play Console）

* [ ] **Google Play**: 「データ セーフティ」で AdMob SDK の 5 項目（おおよその位置情報、アプリの操作、クラッシュログ、診断、デバイスまたはその他の ID）および転送中暗号化「はい」を申告する（`docs/store/privacy-data-safety-ja.md` 準拠）。
* [ ] **Google Play**: 「広告 ID の宣言」で「はい」および利用目的（広告、アナリティクス等）を申告する。
* [ ] **Google Play / App Store**: 両ストアで「子ども向け（ファミリーポリシー / キッズカテゴリ）」ではない設定にする。
* [ ] **App Store**: 「App のプライバシー」で、実ビルドの Xcode Privacy Report（`PrivacyInfo.xcprivacy`）と一致する形で AdMob SDK の収集データおよびトラッキング有無を申告する。

### 8.4 AdMob 管理画面・ストア管理画面でのオーナー操作（本人のみ可）

* [ ] **AdMob アカウント**: アプリ（Android / iOS）を登録し、アプリ ID とバナー広告ユニット ID を発行する。
* [ ] **AdMob「プライバシーとメッセージ」**: 「欧州の規制（GDPR）」メッセージを作成・公開する（IAB TCF 対応・広告パートナー確認）。
* [ ] **AdMob「プライバシーとメッセージ」**: 「米国州の規制（US state regulations）」メッセージを作成・公開する（RDP / GPP 対応）。
* [ ] **方針判断（要オーナー承認）**: iOS で「ATT を出さないまま `PrivacyInfo.xcprivacy` との整合・審査リスクを取るか」、あるいは「UMP の後に ATT を表示して審査リスクを回避するか」を最終決定する。

---

## 出典一覧（確認日: `2026-12-12`）

| 区分 | 資料名 | 公式 URL | 確認日 |
|---|---|---|---|
| Google AdMob | EU ユーザー同意ポリシー（認定 CMP 要件） | https://support.google.com/admob/answer/13554116 | 2026-12-12 |
| Google | EU ユーザー同意ポリシー | https://www.google.com/about/company/user-consent-policy/ | 2026-12-12 |
| Google AdMob | 欧州の規制メッセージ・NPA | https://support.google.com/admob/answer/9012903 | 2026-12-12 |
| Google AdMob | 限定広告（Limited Ads）について | https://support.google.com/admob/answer/10105530 | 2026-12-12 |
| Google AdMob | 制限付きデータ処理（RDP）と米国州の規制 | https://support.google.com/admob/answer/9561022 | 2026-12-12 |
| Google AdMob | 米国州の規制メッセージを作成する | https://support.google.com/admob/answer/13554020 | 2026-12-12 |
| Google AdMob | ブラジル（LGPD）への対応 | https://support.google.com/admob/answer/9955794 | 2026-12-12 |
| Google AdMob | プライバシーとメッセージ（対応規制） | https://support.google.com/admob/answer/10113004 | 2026-12-12 |
| Google Developers | Set up UMP SDK (Flutter) | https://developers.google.com/admob/flutter/privacy/ump/set-up-ump | 2026-12-12 |
| Google Developers | UMP / 米国州の規制 (Flutter) | https://developers.google.com/admob/flutter/privacy/ump/us-states | 2026-12-12 |
| Google Developers | Targeting / RequestConfiguration (Flutter) | https://developers.google.com/admob/flutter/targeting | 2026-12-12 |
| Google Developers | iOS 14+ / ATT / SKAdNetwork (AdMob iOS) | https://developers.google.com/admob/ios/ios14 | 2026-12-12 |
| Google Developers | App Store data disclosure (AdMob iOS) | https://developers.google.com/admob/ios/privacy/data-disclosure | 2026-12-12 |
| Google Developers | Google Play data disclosure (AdMob Android) | https://developers.google.com/admob/android/play-data-disclosure | 2026-12-12 |
| Apple Developer | App Store Review Guidelines 5.1.2 | https://developer.apple.com/app-store/review/guidelines/#data-use-and-sharing | 2026-12-12 |
| Apple Developer | App Privacy Details on the App Store | https://developer.apple.com/app-store/app-privacy-details/ | 2026-12-12 |
| Google Play | 広告 ID（Advertising ID）ポリシー・宣言 | https://support.google.com/googleplay/android-developer/answer/6048248 | 2026-12-12 |
| Google Play | データ セーフティ | https://support.google.com/googleplay/android-developer/answer/10787469 | 2026-12-12 |
| 総務省 | 電気通信事業法 外部送信規律 | https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu.html | 2026-12-12 |
| 総務省 | 外部送信規律 FAQ | https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu_00002.html | 2026-12-12 |
