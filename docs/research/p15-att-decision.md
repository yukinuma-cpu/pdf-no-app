# P15 調査: iOS における ATT（App Tracking Transparency）表示要否の判定

> 確認日: `2026-12-12`
> 対象構成: iOS / Flutter `google_mobile_ads` 9.2.0（Google Mobile Ads iOS SDK 13.x 系・UMP SDK 3.x 系）/ ホーム画面のバナー広告のみ / `AdRequest(nonPersonalizedAds: true)` / UMP で同意取得 / アプリ独自の解析・外部送信なし / ログイン・アカウントなし / 個人情報非取り扱い

## 判定の要約

1. **基本判定（条件付き）**: 本アプリの前提（`nonPersonalizedAds: true`・独自解析なし・IDFA 不使用）では、Apple の定義する「トラッキング」を行わない限り **「ATT を表示しない」** のが要件・UX 上適切である。
2. **確定の条件（CI 確認必須）**: `google_mobile_ads` 9.2.0 が同梱する Google Mobile Ads SDK / UMP SDK の `PrivacyInfo.xcprivacy` における `NSPrivacyTracking` および `NSPrivacyCollectedDataTypeTracking` の実値はローカル未ビルドのため **【未検証】**。
3. **分岐ルール**: CI 成果物の `PrivacyInfo.xcprivacy` で `NSPrivacyTracking` が `false`（かつトラッキング用途宣言なし）なら **「ATT を表示しない」** を確定する。`true` の場合は、審査（5.1.2）と申告整合のため **「UMP の後に ATT を表示する」** へ切り替える。
4. **App Privacy 申告**: 「ATT を表示しない」場合は「トラッキングに使用」を **いいえ**、「ATT を表示する」場合は **はい** とし、コード・マニフェスト・App Store Connect の 3 点を必ず一致させる。

---

## 1. Apple の公式定義（トラッキング・ATT・5.1.2・Privacy Manifest）

### 1.1 「トラッキング」の定義と例外・IDFA / IDFV の扱い

Apple の「User Privacy and Data Use」における定義は以下のとおりである。

| 項目 | Apple 公式定義・仕様 | 本アプリへの当てはめ |
|---|---|---|
| **トラッキングの定義** | アプリから収集したユーザーデータまたはデバイスデータを、**ターゲティング広告**または**広告効果測定**の目的で、他社のアプリ・Web サイト・オフラインデータから収集されたデータと**紐付ける（linking）行為**、または**データブローカーへ共有する行為**。 | `nonPersonalizedAds: true` によりパーソナライズ広告を配信せず、IDFA を取得・送信しない場合、ターゲティング広告目的の紐付けには該当しない。ただし Google 側での「広告効果測定」の扱いは SDK の実際の送信内容・マニフェスト次第。 |
| **トラッキングに該当しない例外** | (1) ユーザー端末上のみでサードパーティデータと紐付け、ユーザー・端末を識別できる形で端末外へ送信しない場合。<br>(2) 共有先（データブローカー等）が**不正検出・不正防止・セキュリティ目的のみ**にデータを使用する場合。 | 不正クリック防止やセキュリティ目的のみの利用はトラッキングに該当しない。 |
| **IDFA（広告識別子）** | 異なる開発者のアプリ間でも共通のデバイス単位識別子。iOS 14.5 以降、`ATTrackingManager.requestTrackingAuthorization` で `authorized` を得ない限り取得不可。未許可（`notDetermined` / `denied` / `restricted`）時は `ASIdentifierManager.advertisingIdentifier` が**すべてゼロ（`00000000-0000-0000-0000-000000000000`）**を返す。 | ATT を表示しない場合（ステータス `notDetermined`）、OS レベルで IDFA はゼロ値となり、SDK は有効な IDFA を取得できない。 |
| **IDFV（ベンダー識別子）** | 同一開発者（ベンダー）のアプリ間で共有される識別子。**自社アプリ間の分析等のみ**に使う場合は ATT 不要。ただし、**他社アプリ・Web サイトを跨いだトラッキングのために他データと組み合わせることは禁止**（組み合わせる場合はトラッキングに該当）。 | 単一アプリまたは自社アプリ内の処理に留まり、他社データと結合してクロスアプリ追跡しない限り ATT 不要。 |

### 1.2 App Store Review Guidelines 5.1.2（Data Use and Sharing）

* **5.1.2(i) の要件**: トラッキングを行う場合は、**App Tracking Transparency API（`ATTrackingManager`）を通じてユーザーの明示的な許可を得る必要がある**。
* **実装・UX 上の禁止事項**:
  * トラッキング許可をアプリの基本機能利用の条件（ゲーティング）にしてはならない。
  * OS 標準の ATT ダイアログを迂回・代替するような独自プロンプトで許可を代替してはならない。
* **整合性要件（リジェクト主要因）**: App Store Connect の App Privacy（「トラッキングに使用」の有無）、アプリ内 `PrivacyInfo.xcprivacy`、実際のコード・SDK 挙動（ATT 実装有無）の 3 者に矛盾があると 5.1.2 違反でリジェクト対象となる。

### 1.3 プライバシーマニフェスト（`PrivacyInfo.xcprivacy`）と iOS 17 以降の通信遮断

| キー | 型・役割 | iOS 17 以降の挙動・制約 |
|---|---|---|
| **`NSPrivacyTracking`** | Boolean。アプリまたはサードパーティ SDK が ATT 定義の「トラッキング」目的でデータを使用するかを示す。 | `true` にする場合、`NSPrivacyTrackingDomains` に 1 つ以上のドメイン指定が必須（空配列だと App Store Connect 提出時に `ITMS-91064` エラーとなる）。 |
| **`NSPrivacyTrackingDomains`** | 文字列配列。トラッキングに関与するドメイン（サブドメイン含む、パス・クエリ・末尾 `/` 不可）を列挙する。 | **iOS 17 以降、ユーザーが ATT でトラッキングを許可していない場合、ここに列挙されたドメインへのネットワーク通信は OS によって自動的に遮断（エラーで失敗）される。** |

---

## 2. Google Mobile Ads SDK（iOS）の実際の動作

### 2.1 ATT 未許可・NPA 指定時に扱う識別子と用途

`google_mobile_ads` 9.2.0 は Dart 側の `AdRequest(nonPersonalizedAds: true)` を通じて、iOS ネイティブ側の `GADRequest` に `npa=1` パラメータを付与して広告リクエストを行う。ATT 未許可（`notDetermined` / `denied`）かつ `npa=1` 指定時の挙動は以下のとおり。

* **IDFA**: OS がゼロ値（`00000000-0000-0000-0000-000000000000`）を返すため、GMA SDK は広告リクエストに有効な IDFA を含めない。
* **IDFV / Publisher First-Party ID（旧 Same-App Key）**:
  * GMA iOS SDK 10.14.0 以降、**Publisher first-party ID**（アプリ内・自社アプリデータを用いる機能）がデフォルトで有効になっている（`GADRequestConfiguration.sharedInstance().setPublisherFirstPartyIDEnabled(false)` で無効化可能）。
  * また UMP SDK は複数アプリ間で同意状態を同期する機能等において IDFV を参照し得る。
* **その他の送信情報・用途**:
  * Google の公式ガイド（NPA 定義および App Store data disclosure）によると、NPA 指定時であっても**フリークエンシーキャップ（表示回数制限）、集計レポート、不正・無効トラフィック防止、広告パフォーマンス計測、SDK 診断**のために、IP アドレス（おおよその位置情報）、端末・アプリ情報、広告表示・操作データ、クラッシュログ・パフォーマンスデータ、ローカル識別子等を取り扱う場合がある。
* **SKAdNetwork のみでの計測**:
  * `Info.plist` の `SKAdNetworkItems`（Google の `cstr6suwn9.skadnetwork` 等）を設定することで、IDFA が利用できない（ATT 未許可・非表示）環境でも、Apple のプライバシー保護型計測フレームワークである **SKAdNetwork** 経由で広告主のインストール計測が可能となる。SKAdNetwork は個人・端末を特定しない集約計測であり、ATT 許可を前提としない。

### 2.2 Google 公式「iOS 14 以降の対応」「App Store のデータ開示」ガイドの記載

* **Prepare for iOS 14+ / Request ATT authorization**:
  * Google はパーソナライズ広告や IDFA 活用のために ATT（`NSUserTrackingUsageDescription` + `ATTrackingManager.requestTrackingAuthorization`）と `SKAdNetworkItems` の実装を推奨・案内している。
  * 一方で、ユーザーが ATT を拒否（または未許可）した場合でも広告リクエスト自体は通常どおり実行でき、SDK は IDFA を送信せずに広告を配信する仕様となっている。
* **App Store data disclosure（`developers.google.com/admob/ios/data-disclosure`）**:
  * GMA SDK が収集し得るデータカテゴリとして、**Device ID（IDFA またはアプリ/開発者境界のデバイス ID）**、**Coarse Location（IP 由来等）**、**Advertising Data**、**Product Interactions**、**Performance Data**、**Crash Logs** を列挙している。
  * 用途として「Third-Party Advertising」「Analytics」等が含まれるが、App Store Connect 上の最終的な開示内容（特に「トラッキングに使用」に該当するか）は、アプリ側の設定（IDFA 取得有無・NPA/RDP 等）を踏まえて**開発者自身の責任で判断・申告する**よう記載されている。

### 2.3 SDK 同梱の `PrivacyInfo.xcprivacy`

* Google Mobile Ads iOS SDK v11.2.0 以降（`google_mobile_ads` 9.2.0 が利用する SDK 13.x 系を含む）および UMP SDK には、フレームワーク内に署名付き `PrivacyInfo.xcprivacy` が同梱されている。
* Xcode はビルド時にアプリ本体と埋め込みフレームワーク（`Embed & Sign`）の `PrivacyInfo.xcprivacy` を自動集約し、Privacy Report や App Store Connect の検証に用いる。
* **【未検証】**: `google_mobile_ads` 9.2.0 が取得する `GoogleMobileAds.xcframework` および `UserMessagingPlatform.xcframework` 内の `PrivacyInfo.xcprivacy` において、**`NSPrivacyTracking` が `false` か `true` か**、**`NSPrivacyTrackingDomains` が空かドメイン記載ありか**、**`NSPrivacyCollectedDataTypes` 内の `NSPrivacyCollectedDataTypeTracking` が `Device ID` 等で `true` になっているか**は、ローカル環境（RAM 8GB 制限により `flutter build` / CocoaPods 実行不可）および Google 公式ドキュメント上の生 XML 未公開のため未確認である。

---

## 3. 広告設定・UMP・収益への影響

### 3.1 AdMob 管理画面の設定と制御手段

| 設定項目 | 仕様・本アプリへの影響 |
|---|---|
| **パーソナライズ広告の無効化** | AdMob 管理画面に「全世界一律でパーソナライズ広告を完全無効化する単一スイッチ」はなく、アプリ側の **`AdRequest(nonPersonalizedAds: true)`**（`npa=1`）、または `GADPublisherPrivacyPersonalizationStateDisabled`、および CMP（UMP）による同意シグナルで制御する。 |
| **制限付き広告（Limited Ads）** | EEA・英国・スイス等で同意（TCF Purpose 1 等）が得られない場合や CMP 未導入時のフォールバック。ローカル識別子や Cookie を使わず、無効トラフィック検知専用の仕組みのみで配信する。 |
| **ブロック設定** | 一般カテゴリ・デリケートカテゴリ・広告主 URL 等のブロックは、IDFA の有無や NPA かどうかに関わらず適用される。 |
| **iOS「IDFA メッセージ（ATT 説明メッセージ）」** | AdMob 管理画面の「プライバシーとメッセージ」で設定し、UMP SDK 経由で OS 標準 ATT ダイアログの直前に表示する機能。**「ATT を表示しない」方針をとる場合は、AdMob 管理画面で IDFA メッセージを作成・公開してはならない**（公開すると UMP が ATT フローを起動し得る）。 |

### 3.2 `nonPersonalizedAds: true` と UMP の同意結果が SDK 動作に与える影響

* **UMP の役割**: EEA・英国・スイスでは NPA であってもフリークエンシーキャップや不正防止等の端末アクセスに ePrivacy 指令上の同意が必要なため、UMP で同意を取得する。また米国対象州では「米国州の規制」メッセージ（GPP / RDP 連携）を担う。
* **`nonPersonalizedAds: true` との組み合わせ**:
  * ユーザーが UMP でパーソナライズ広告に同意した場合でも、アプリが `nonPersonalizedAds: true`（`npa=1`）を指定していれば**非パーソナライズ広告のみ**が配信される。
  * ユーザーが UMP で同意を拒否した場合、設定に応じて限定広告（Limited Ads）または非配信となる（`canRequestAds()` に従う）。
  * どちらの場合も、ATT を表示しなければ IDFA はゼロ値のままであり、IDFA に依存するパーソナライズは発生しない。

### 3.3 ATT を出さない場合の収益影響（公式記述）

* Google AdMob 公式ヘルプでは、IDFA が利用できない場合やパーソナライズが無効化された場合（NPA・Limited Ads・ATT オプトアウト）、過去の行動履歴に基づくターゲティングができないため、**一般に eCPM や収益が低下し得る**ことが説明されている（AdMob レポートでは「ATT の同意ステータス」や「配信制限」ディメンションで影響を確認可能）。
* ただし本アプリは設計方針として**最初から `nonPersonalizedAds: true` に固定**しているため、ATT の許可を得たとしてもパーソナライズ広告は配信しない。したがって、**本アプリにおいて ATT を表示しないことによる追加の収益悪化は限定的**である（【未検証】：IDFA ありの NPA と IDFA なしの NPA で広告主側のフリークエンシーキャップ精度等にわずかな差が出る可能性はあるが、Google 公式に定量値はない）。

---

## 4. 判定と今後の確認事項

### 4.1 「ATT を表示しない」vs「UMP の後に ATT を表示する」の比較と判定

| 比較軸 | 案 A: ATT を表示しない（推奨・暫定） | 案 B: UMP の後に ATT を表示する |
|---|---|---|
| **Apple 要件との整合** | IDFA を取得せず（ゼロ値）、他社データとの紐付けによるターゲティング・計測も行わないため、**原則 ATT 不要**。ただし SDK の `PrivacyInfo.xcprivacy` が `NSPrivacyTracking = true` を宣言している場合は不整合リスクあり。 | `NSPrivacyTracking = true` であっても要件を満たせる。ただし `nonPersonalizedAds: true` なのにトラッキング許可を求めることになり、ユーザー・審査官に意図が伝わりにくい。 |
| **UX・プライバシー方針** | 不要なトラッキング許可ダイアログが出ず、プライバシー重視 PDF ツールとして自然。 | UMP 同意フォームに加えて ATT ダイアログも出るため離脱・不信感の要因になり得る。 |
| **App Privacy 申告（「トラッキングに使用」）** | **いいえ（使用しない）** | **はい（使用する）**（該当データ型をトラッキング用途で申告） |

* **結論**:
  1. **原則「案 A: ATT を表示しない」を採用する**。本アプリは `nonPersonalizedAds: true`・独自解析なし・個人情報非取り扱いであり、IDFA を取得してクロスアプリ追跡を行う設計ではないため、不要な ATT ダイアログを表示する合理的理由がない。
  2. **ただし、CI の iOS ビルド成果物に含まれる `PrivacyInfo.xcprivacy` の実値確認を必須ゲートとする**。もし Google Mobile Ads SDK（または UMP SDK）の `PrivacyInfo.xcprivacy` で `NSPrivacyTracking` が `true`、または `NSPrivacyCollectedDataTypeTracking` が `true` に設定されていた場合は、Apple 審査（5.1.2）および App Store Connect 申告との矛盾を避けるため、**「案 B: UMP の後に ATT を表示する」へ切り替える**（あわせて `NSUserTrackingUsageDescription` を `Info.plist` に追加し、App Privacy を「トラッキングに使用: はい」とする）。
  3. 案 A を採用する場合でも、不要な識別子送信を抑えるため `GADRequestConfiguration.sharedInstance().setPublisherFirstPartyIDEnabled(false)` の適用（および AdMob 管理画面で IDFA メッセージを無効のままにすること）を推奨する。

### 4.2 判定に残る不確実性

1. **SDK 同梱 `PrivacyInfo.xcprivacy` の実際の中身（【未検証】）**: `google_mobile_ads` 9.2.0 が実際にリンクする GMA SDK / UMP SDK の `NSPrivacyTracking`・`NSPrivacyTrackingDomains`・`NSPrivacyCollectedDataTypeTracking` の値。
2. **「広告効果測定」の解釈境界（【未検証】）**: `npa=1`・IDFA ゼロ値でも、GMA SDK が送信する広告インプレッション・クリック・IP・ローカル識別子を Google 側で集計・計測する処理について、Apple の審査官が「トラッキング（advertising measurement）」とみなすか、非トラッキング（集計・不正防止・SKAdNetwork 範囲）とみなすかは最終的には Apple の審査判断に依存する。
3. **App Store Connect 提出時の自動チェック挙動（【未検証】）**: Xcode Privacy Report の集約結果と App Store Connect の App Privacy 回答（「トラッキングに使用: いいえ」）の整合性チェック結果。

### 4.3 CI のビルド成果物で確かめるべき項目

iOS CI ビルド（`Runner.app` / `.xcarchive` / `Pods` 展開後）で、以下のファイルを直接確認すること。

- [x] `GoogleMobileAds.xcframework`（または `.framework`）内の `PrivacyInfo.xcprivacy` の存在確認
- [x] `UserMessagingPlatform.xcframework` 内の `PrivacyInfo.xcprivacy` の存在確認
- [x] 上記 2 ファイルの **`NSPrivacyTracking`** の値（`false` か `true` か）
- [x] 上記 2 ファイルの **`NSPrivacyTrackingDomains`** の有無と中身（空配列か、ドメインが列挙されているか）
- [x] 上記 2 ファイルの **`NSPrivacyCollectedDataTypes`** 内で **`NSPrivacyCollectedDataTypeTracking`** が `true` になっている項目（特に `Device ID` / `Advertising Data`）の有無
- [ ] Xcode の **Generate Privacy Report**（または `.xcarchive` 内の集約結果）で、アプリ全体としてトラッキングが宣言されていないか確認
- [ ] `Info.plist` に `SKAdNetworkItems`（`cstr6suwn9.skadnetwork` 等）が正しく含まれているか、また案 A の場合に不要な `NSUserTrackingUsageDescription` が混入していないか確認

### 4.4 CI で確認した結果（2026-12-12、PR #155 の iOS ジョブ、google_mobile_ads 9.2.0）

CI ステップ「Third-party privacy manifests (ATT evidence)」の出力。

| SDK | `NSPrivacyTracking` | `NSPrivacyTrackingDomains` | `Tracking = true` の収集データ |
|---|---|---|---|
| GoogleMobileAds.framework | 記載なし | 記載なし | **Device ID**（目的: 第三者広告・自社広告・分析） |
| UserMessagingPlatform.framework | 記載なし | 記載なし | なし（概略位置・性能・操作。目的はいずれも App の機能） |
| Flutter・in_app_purchase_storekit・url_launcher_ios・webview_flutter_wkwebview | `false` | 空 | なし |

GoogleMobileAds は、次のデータも `Tracking = false` で宣言している: 診断、概略位置、性能、クラッシュ、広告データ、製品の操作。

**結論（条件付き判定の更新。agy の相互レビューで訂正）**

1. **「ATT を出さない」だけでは「トラッキングに使用しない」とは申告できない。**
   - Apple の「トラッキング」は IDFA に限らない。他社のデータと結び付けて行う、ターゲティング広告や広告効果測定の全般を指す。
   - そのため、ATT を出さず IDFA がゼロでも、SDK が別の識別子や収集データでトラッキングに当たる処理をしていれば、「トラッキングに使用」になる。
   - GoogleMobileAds は Device ID を `Tracking = true` で宣言している。SDK の実際の動作を確かめないまま「使用しない」と申告するのは誤り。
2. **R1 の選択肢（オーナーが提出前に決める。DECISIONS「要相談事項」: ストア提出・収益化）:**
   - **案 A′: ATT を出さず、iOS では非パーソナライズ広告（`nonPersonalizedAds: true`。限定広告の扱いを含む）を要求する。**
     - Google が「その設定ではトラッキングしない」と開示していることを確認できた場合に限り、「トラッキングに使用: いいえ」と申告する。
     - 確認先は Google の「App Store data disclosure」。【要確認】
     - 収益は下がる。
   - **案 B: UMP の後に ATT を出し、Device ID を「トラッキングに使用: はい」と申告する。**
     - 許可しなかったユーザーには非パーソナライズで配信する。
     - 追加するのは `NSUserTrackingUsageDescription` と、プロンプト表示の 1 か所。
3. **どちらの案でも共通の申告:** App のプライバシーで、Device ID・概略位置・診断・性能・広告データ・製品の操作を、「第三者広告・分析」の目的で「収集する」と申告する。
4. **提出前の確認:** Xcode の Privacy Report で、アプリ全体の集約結果を確認する（未確認）。

---

## 出典一覧（確認日: 2026-12-12）

1. Apple Developer — User Privacy and Data Use: https://developer.apple.com/app-store/user-privacy-and-data-use/
2. Apple Developer — App Store Review Guidelines（5.1.2 Data Use and Sharing）: https://developer.apple.com/app-store/review/guidelines/#data-use-and-sharing
3. Apple Developer Documentation — `ATTrackingManager`: https://developer.apple.com/documentation/apptrackingtransparency/attrackingmanager
4. Apple Developer Documentation — `ASIdentifierManager.advertisingIdentifier`: https://developer.apple.com/documentation/adsupport/asidentifiermanager/advertisingidentifier
5. Apple Developer Documentation — Privacy manifest files / `NSPrivacyTracking` / `NSPrivacyTrackingDomains`: https://developer.apple.com/documentation/bundleresources/privacy_manifest_files/nsprivacytrackingdomains
6. Google for Developers — Prepare for iOS 14+（AdMob iOS）: https://developers.google.com/admob/ios/ios14
7. Google for Developers — Request App Tracking Transparency authorization（AdMob iOS）: https://developers.google.com/admob/ios/privacy/idfa
8. Google for Developers — Privacy strategies（AdMob iOS）: https://developers.google.com/admob/ios/privacy/strategies
9. Google for Developers — App Store data disclosure（AdMob iOS）: https://developers.google.com/admob/ios/data-disclosure
10. Google for Developers — `googleads-mobile-flutter`（`AdRequest` / `nonPersonalizedAds`）: https://github.com/googleads/googleads-mobile-flutter
11. Google AdMob ヘルプ — パーソナライズド広告と非パーソナライズド広告 / 欧州の規制メッセージ: https://support.google.com/admob/answer/9012903
12. Google AdMob ヘルプ — 限定広告（Limited Ads）について: https://support.google.com/admob/answer/10105530
13. Google AdMob ヘルプ — IDFA メッセージ（プライバシーとメッセージ）: https://support.google.com/admob/answer/10113004
