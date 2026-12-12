> **下書き・未承認（オーナー承認前は公開・提出しない）**
>
> - 本書は [privacy-policy-ja.md](privacy-policy-ja.md) の付録として、「PDFのアプリ」の **Google Play「データ セーフティ」** および **App Store「App のプライバシー（プライバシー『栄養ラベル』）」** に回答するための項目下書きをまとめたものです。
> - **法的助言ではない旨の注記**: 本書は開発資料・実装コードおよび公式ヘルプの公開情報をもとに作成した作業用下書きであり、法的助言やストア審査の合格を保証するものではありません。各ストアの申告フォーム・ポリシーおよびサードパーティ SDK の挙動は随時更新されるため、**ストア提出直前に必ず最新公式ヘルプ、導入 SDK の正確なバージョン・`PrivacyInfo.xcprivacy`、および実機通信監査結果と照合し、オーナー責任のもとで最終確認**してください。
> - 未確定・未実装の項目は推測で断定せず **【要確認】** と明記しています。
> - 確認日・作成日: `2026-12-11`

---

## 0. 申告にあたっての前提整理

1. **アプリ本体の設計（D-004）**: アカウント不要・開発者サーバー（バックエンド）なし・独自アナリティクスなし。PDF ファイル本体・画像・注釈・フォーム入力内容・パスワード・閲覧履歴・しおり・設定・ワークスペース・手書き署名（登録署名ライブラリ）は**すべて端末内のみで処理・保存**され、開発者サーバーへ送信されません。端末内完結のデータは、両ストアの定義上「収集（端末外への送信）」に該当しません。
2. **無料版と広告削除課金後の申告基準**: 広告削除課金後は広告 SDK を初期化しない設計（D-002・P13 調査）であっても、**ストア申告は無料版利用者が該当し得る最大範囲**を基準に回答する必要があります。
3. **コンポーネントの実装・決定状況（2026-12-12 時点）**:
   - **広告 SDK**: Google LLC の AdMob（google_mobile_ads 9.2.0）。ホームのバナーのみで非パーソナライズ（nonPersonalizedAds: true）。地域に応じた同意・設定変更は Google UMP を使用し、広告削除済みの場合は起動時の UMP と広告 SDK の初期化を省きます。
   - **アプリ内課金**: Flutter in_app_purchase 3.3.2（Google Play Billing / Apple StoreKit）。D-016 の広告削除（非消費型・購入復元あり）と応援課金（消費型・複数回・特典なし）を実装。月額課金なし。
   - **OCR（Android: Google ML Kit / iOS: Apple Vision）**: D-014 で Android の日本語非バンドル版（明示操作後にモデル取得）、iOS の Apple Vision を選定。**【要確認：初回公開 R1 に含めるか、および P08 通信監査結果に基づき確定】**。初回公開 R1 に OCR を含めない場合、R1 提出時は ML Kit 行を除外し、OCR 追加リリース時に再申告します。
4. **Google Play と App Store の概念の違い**:
   - **Google Play（データ セーフティ）**: 「**収集**（端末外へ送信）」「**共有**（第三者へ転送）」「**一時的処理**」「**任意（オプション）か必須か**」「**目的**」をデータタイプごとに申告。
   - **App Store（App のプライバシー）**: 「**収集**（端末外へ送信）」「**ユーザーとの関連付け（Linked / Not Linked）**」「**トラッキングに使用（Used to Track You）**」「**目的**」「**任意開示（Optional Disclosure）の除外条件該当有無**」をデータタイプごとに申告。

---

## 1. Google Play「データ セーフティ」回答下書き（Android）

### 1.1 概要セクション（フォーム前半の共通質問）

| 質問項目 | 回答案 | 根拠・【要確認】 |
|---|---|---|
| アプリで必要なユーザーデータの種類のいずれかを収集または共有していますか？ | **はい** | AdMob の SDK が広告配信に伴いデータを収集・共有します。課金については Google Play の処理と端末内の保存を §1.2(D) で区別します。OCR 搭載時は ML Kit の通信を追加で申告します。 |
| アプリによって収集されるすべてのユーザーデータは転送中に暗号化されますか？ | **はい（暫定）** | Google Mobile Ads SDK と ML Kit は公式開示で転送中の暗号化を説明しています。Google Play Billing の通信も含め、配布版の全通信で平文 HTTP がないことを【要確認】。 |
| ユーザーがデータの削除をリクエストする方法を提供していますか？ | **いいえ**（アカウント作成なし） | 本アプリはアカウント機能・開発者サーバーを持たないため。なお端末内データ（履歴・しおり等）の削除機能はアプリ内に提供【要確認：フォーム上の設問文言・アカウントなしアプリ向けの最新選択肢を提出時に確認】 |
| アプリでアカウントを作成できますか？ | **いいえ** | D-004 によりアカウント不要 |
| 独立したセキュリティ審査（MASA 等）を受けましたか？ | **いいえ** | 現時点で予定なし【要確認】 |
| Google Play のファミリー ポリシーに準拠していますか？ | **対象外**（13 歳未満をターゲットに含めない） | 一般・ビジネス向けアプリとして設定する方針【オーナー記入】（ターゲット年齢層） |

---

### 1.2 コンポーネント別データタイプ回答表（Google Play）

#### (A) アプリ本体（PDF 閲覧・編集・履歴・しおり・設定・署名）

| データカテゴリ / タイプ | 収集 | 共有 | 一時的処理 | 収集は任意か | 目的 | 備考・【要確認】 |
|---|---|---|---|---|---|---|
| PDF・画像・注釈・フォーム入力・パスワード・閲覧履歴・しおり・ワークスペース・設定・手書き署名（登録署名ライブラリ） | **いいえ**（申告不要） | **いいえ** | — | — | — | 端末内完結で端末外へ送信されないため、Google Play データ セーフティ上の「収集」「共有」に非該当。OS 共有シート・印刷・外部ファイルプロバイダ経由のユーザー操作による移転は本アプリによる収集ではない。 |
| 他アプリから受け取った PDF・一時コピー（shared-in） | **いいえ**（申告不要） | **いいえ** | — | — | — | アプリが端末内で読み取り、外部送信なし。一時コピーはタブを閉じたときに削除し、残存分は 7 日経過後の起動時に削除。 |

#### (B) 広告 SDK（Google AdMob / Google Mobile Ads SDK・google_mobile_ads 9.2.0）

> 参照: Google AdMob 公式「Google Play data disclosure」（確認日 `2026-12-11`）。Google Mobile Ads SDK の既定挙動に基づく下書きであり、導入バージョン・メディエーション有無・EEA/UMP 設定・非パーソナライズ設定に応じて変動します。

| データカテゴリ / タイプ | 収集 | 共有 | 一時的処理 | 収集は任意か | 目的（想定） | 備考・【要確認】 |
|---|---|---|---|---|---|---|
| **位置情報 ＞ おおよその位置情報**（IP アドレスから推定） | **はい** | **はい** | いいえ【要確認】 | **いいえ（必須）**※ | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス | IP アドレスは広告配信時に自動送信される。`ACCESS_COARSE_LOCATION` 権限は本アプリでは要求しない方針。※広告削除課金で停止できるが、無料版利用では回避不可のため原則「必須」扱いとするのが安全。Google 公式開示で収集・共有の対象を確認（2026-12-12） |
| **アプリのアクティビティ ＞ アプリの操作**（プロダクトインタラクション：起動・タップ・広告視聴等） | **はい** | **はい** | いいえ【要確認】 | **いいえ（必須）**【要確認】 | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス | 広告 SDK が広告表示・クリック測定や不正検知のため自動取得。Google 公式開示で収集・共有の対象を確認（2026-12-12） |
| **アプリの情報とパフォーマンス ＞ クラッシュログ** | **はい** | **はい** | いいえ【要確認】 | **いいえ（必須）**【要確認】 | アナリティクス、不正行為防止・セキュリティ・コンプライアンス【要確認】 | 広告 SDK の障害診断ログ。公式開示の診断情報として収集・共有を申告 |
| **アプリの情報とパフォーマンス ＞ 診断**（起動時間・ハング率・エネルギー使用量等） | **はい** | **はい** | いいえ【要確認】 | **いいえ（必須）**【要確認】 | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス | 広告 SDK のパフォーマンス診断情報。Google 公式開示で収集・共有の対象を確認（2026-12-12） |
| **デバイスまたはその他の ID**（Android 広告 ID〔AAID〕、App Set ID 等） | **はい** | **はい** | いいえ【要確認】 | **いいえ（必須）**【要確認】 | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス | ユーザーが OS 設定で広告 ID を削除・オプトアウト可能だが、無料版で既定送信されるため「必須」とするか「任意」とするか提出前に公式指針を確認【要確認】 |

配布版の回答を確定する際は、一般的な SDK の収集・共有と、アプリの設定で抑止される送信を照合します。

- **同意と広告リクエスト**: UMP の同意状態が広告リクエストの条件です。EEA・英国・スイスの同意、米国州のオプトアウト、ホームからの再設定後の挙動を確認します。
- **必須・任意**: 無料版の既定動作を基準とする回答案です。地域別の同意・端末設定で当該データの収集を回避できる範囲を確かめ、データ種別ごとに回答します。
- **一時的処理**: Google の SDK 開示は収集・共有を説明しています。各データ型が Play Console の一時的処理の要件を満たすかは【要確認】です。

#### 広告 ID の宣言（Play Console）

| 質問項目 | 回答案 | 根拠・提出前の確認 |
|---|---|---|
| アプリは広告 ID を使用しますか？ | **はい**（AdMob の広告配信を含む配布版） | Google Mobile Ads SDK は利用可能な Android 広告 ID を扱います。非パーソナライズ広告でも、表示回数の制御、集計、不正防止等で利用され得ます。 |
| 広告 ID の利用目的 | 広告またはマーケティング、アナリティクス、不正行為防止・セキュリティ・コンプライアンス | Google の SDK 開示の用途に基づく回答案。提出画面の該当項目と照合します。 |
| 配布版に含まれる権限 | com.google.android.gms.permission.AD_ID | SDK のライブラリマニフェストから結合される場合があります。【要確認】AAB のマージ済みマニフェストを点検し、広告 ID の宣言と一致させます（#95）。 |

Android の広告 ID を OS 設定で削除すると SDK が有効な広告 ID を取得できなくなります。App Set ID 等はデータ セーフティの「デバイスまたはその他の ID」に含めて検討します。

#### (C) Android OCR（Google ML Kit Text Recognition v2 Japanese 非バンドル版・【要確認：R1 搭載と通信確認】）

> 参照: Google ML Kit 公式「Prepare for Google Play's data disclosure requirements」（確認日 `2026-12-11`）。  
> **重要**: 初回公開（R1）に OCR を含めない場合は、本セクション (C) は R1 の申告には含めず、OCR を搭載するリリースで反映します。また、画像および認識テキスト本体は端末内処理のため申告対象外ですが、**P08 通信監査で実通信を確認したうえで最終確定**します。

| データカテゴリ / タイプ | 収集 | 共有 | 一時的処理 | 収集は任意か | 目的（想定） | 備考・【要確認】 |
|---|---|---|---|---|---|---|
| **PDF・ページ画像・認識テキスト** | **いいえ**（申告不要） | **いいえ** | — | — | — | 端末内処理のみ【要確認：P08 の実通信監査で外部送信ゼロを検証後に確定】 |
| **アプリの情報とパフォーマンス ＞ 診断**（端末情報・ML ハードウェア情報・アプリ情報・API 性能メトリクス等） | **はい** | **いいえ** | いいえ【要確認】 | **はい（任意）** または **いいえ（必須）**【要確認】 | アナリティクス、アプリの機能（診断・性能改善・不正利用検知） | ML Kit 公式開示では「第三者への共有（transfer to third parties）はしない」「HTTPS 暗号化」と明記。オプトアウト API がないため、OCR 機能自体が任意操作であることを根拠に「任意」とできるか、SDK 組み込み時点で「必須」とすべきか提出時に確認【要確認：P08 通信確認後に確定】 |
| **アプリの情報とパフォーマンス ＞ その他のアプリのパフォーマンス データ**（API 利用・遅延・エラーメトリクス等） | **はい**【要確認】 | **いいえ** | いいえ【要確認】 | 【要確認】 | アナリティクス、不正行為防止・セキュリティ・コンプライアンス | 公式開示の「usage analytics / diagnostics」が Play フォーム上の「診断」のみで足りるか「その他のパフォーマンスデータ」も含めるか最新ガイドと照合【要確認】 |
| **デバイスまたはその他の ID**（インストール単位識別子／非バンドル版 GMS 経由時のデバイス識別子） | **はい**【要確認】 | **いいえ** | いいえ【要確認】 | 【要確認】 | アナリティクス、不正行為防止・セキュリティ・コンプライアンス | 公式開示は「バンドル版：個人や物理端末を一意に特定しないインストール単位識別子」「非バンドル版（thin features）：GMS によるデバイス識別子」と記載。本アプリの方針は非バンドル版（D-014）。【要確認】P08 の通信確認と配布版の SDK に基づき、該当 ID と必須・任意の扱いを確定 |

#### (D) アプリ内課金（Google Play Billing Library / `in_app_purchase` 3.3.2 実装）

> 参照: Google Play Console ヘルプ（10787469）、Android Developers「Declare your app's data use / Data safety」（確認日 `2026-12-11`）。

| データカテゴリ / タイプ | 収集 | 共有 | 一時的処理 | 収集は任意か | 目的（想定） | 備考・【要確認】 |
|---|---|---|---|---|---|---|
| **財務情報 ＞ 購入履歴**（広告削除・応援課金の購入結果、広告削除の購入復元） | **【要確認】** | **いいえ**（アプリからの第三者共有なし） | —（アプリの端末内保存） | **はい（任意）** | アプリの機能（購入処理、権利確認・復元、二重処理防止） | Google Play が決済・照会を処理し、アプリは受け取った結果から購入状態と処理済み取引 ID を端末に保存します。端末内保存自体は収集に該当しません。Play Billing の通信で申告対象となる購入履歴があるかを、決済情報の免除と区別して配布版で確認します。 |
| **財務情報 ＞ ユーザーの支払い情報**（クレジットカード番号・口座等） | **いいえ**（申告不要） | **いいえ** | — | — | — | 決済情報は Google Play が直接収集・処理し、本アプリは一切アクセスしないため、公式ガイドの免除要件に該当。 |
| **処理済み取引 ID・支払い待ち状態** | **いいえ**（アプリの端末内処理） | **いいえ** | — | — | アプリの機能 | アプリが独自に端末外へ送信する経路なし。Google Play が支払い待ち（PENDING）を返す間は権利を付与しません。SDK・ストア自身の処理は購入履歴の行で確認します。 |

---

## 2. App Store「App のプライバシー（プライバシー『栄養ラベル』）」回答下書き（iOS）

### 2.1 概要（App Store Connect の基本設定）

| 確認事項 | 回答案 | 根拠・【要確認】 |
|---|---|---|
| このアプリまたはサードパーティパートナーはデータを収集しますか？ | **はい** | ホーム画面の Google Mobile Ads SDK が公式開示に記載のデータを収集する場合があります。データ型と利用目的は §2.2(B) を参照。 |
| トラッキング（Data Used to Track You）を行いますか？ | **【要確認】（#96）** | ATT を表示しない方針。Google Mobile Ads・UMP の Privacy Manifest、Xcode Privacy Report、最終設定を確認して回答を確定します。非パーソナライズ指定や IDFA の不使用だけで判定せず、他社データとの紐付けによるターゲティングや広告効果測定の有無も確認します。該当する場合は ATT の実装・Info.plist・申告を一致させます。 |
| `PrivacyInfo.xcprivacy`（Privacy Manifest）の確認 | **必須（実装時）** | 導入する広告 SDK 等の Privacy Manifest と Xcode の Privacy Report 生成結果を、App Store Connect の回答と一致させること【要確認：ビルド時に Xcode Privacy Report で照合】 |
| 子ども向け（Kids Category）に該当しますか？ | **いいえ** | 一般・ビジネス向けアプリとして配信する方針（13 歳未満対象としない方針）【オーナー記入】（対象年齢・カテゴリ） |

---

### 2.2 コンポーネント別データタイプ回答表（App Store）

#### (A) アプリ本体（PDF 閲覧・編集・履歴・しおり・設定・署名）

| データタイプ | 収集 | ユーザーとの関連付け | トラッキングに使用 | 目的 | 任意開示（Optional Disclosure） / 備考 |
|---|---|---|---|---|---|
| PDF・画像・注釈・フォーム入力・パスワード・閲覧履歴・しおり・ワークスペース・設定・手書き署名（登録署名ライブラリ） | **いいえ**（申告不要） | — | — | — | 端末内完結であり端末外へ送信されないため、Apple の定義上「収集」に非該当。 |
| 他アプリから受け取った PDF・一時コピー（shared-in） | **いいえ**（申告不要） | — | — | — | 受け取った PDF を端末内で処理。外部送信なし。一時コピーはタブを閉じたときに削除し、残存分は 7 日経過後の起動時に削除。 |

#### (B) 広告 SDK（Google AdMob / Google Mobile Ads SDK for iOS・google_mobile_ads 9.2.0）

> 参照: Apple Developer「App Privacy Details on the App Store」、Google AdMob 公式「App Store data disclosure」（確認日 `2026-12-11`）。  
> 実際のチェック項目は、導入する Google Mobile Ads SDK バージョンに同梱される `PrivacyInfo.xcprivacy` およびメディエーション・ATT・非パーソナライズ設定に応じて最終確定してください。

| データタイプ | 収集 | ユーザーとの関連付け（Linked / Not Linked） | トラッキングに使用（Used to Track You） | 目的（想定） | 任意開示該当可否・【要確認】 |
|---|---|---|---|---|---|
| **位置情報 ＞ おおよその位置情報**（Coarse Location：IP アドレスからの推定） | **はい** | **関連付けあり（Linked）**【要確認】 | 【要確認】（#96） | サードパーティの広告（Third-Party Advertising）、アナリティクス（Analytics） | 任意開示の対象外（広告目的・自動送信）。【要確認：SDK 同梱 `PrivacyInfo.xcprivacy` と照合】 |
| **識別子 ＞ デバイス ID**（Device ID：アプリまたは開発者単位の識別子、IDFA は許可時のみ） | **はい** | **関連付けあり（Linked）**【要確認】 | 【要確認】（#96） | サードパーティの広告（Third-Party Advertising）、アナリティクス（Analytics） | 任意開示の対象外。IDFA を利用する場合は ATT 許可ダイアログ必須。【要確認】配布成果物と AdMob の IDFA メッセージ設定を照合（#96） |
| **使用状況データ ＞ 製品の操作**（Product Interaction：起動・タップ等） | **はい** | **関連付けあり（Linked）**【要確認】 | 【要確認】（#96） | サードパーティの広告（Third-Party Advertising）、アナリティクス（Analytics） | 任意開示の対象外。【要確認：SDK 同梱 `PrivacyInfo.xcprivacy` と照合】 |
| **使用状況データ ＞ 広告データ**（Advertising Data：表示された広告等） | **はい** | **関連付けあり（Linked）**【要確認】 | 【要確認】（#96） | サードパーティの広告（Third-Party Advertising）、アナリティクス（Analytics） | 任意開示の対象外。【要確認：SDK 同梱 `PrivacyInfo.xcprivacy` と照合】 |
| **診断 ＞ クラッシュデータ**（Crash Data） | **はい** | **関連付けなし（Not Linked）**【要確認】 | 【要確認】（#96） | サードパーティの広告、アナリティクス、アプリの機能【要確認】 | 任意開示の対象外（自動送信）。AdMob 公式開示ではクラッシュログはユーザー非紐付けとされるが、導入版の `PrivacyInfo.xcprivacy` で最終確認【要確認】 |
| **診断 ＞ パフォーマンスデータ**（Performance Data：起動時間・ハング率・消費電力等） | **はい** | **関連付けあり（Linked）**【要確認】 | 【要確認】（#96） | サードパーティの広告、アナリティクス、アプリの機能 | 任意開示の対象外。【要確認：導入版の `PrivacyInfo.xcprivacy` で Linked / Tracking 区分を確認】 |
| **診断 ＞ その他の診断データ**（Other Diagnostic Data） | **はい**【要確認】 | 【要確認】 | 【要確認】 | サードパーティの広告、アナリティクス、アプリの機能 | 導入版の `PrivacyInfo.xcprivacy` に含まれる場合のみ申告【要確認】 |

Google の公式開示で確認できるデータ型は、おおよその位置情報、デバイス ID、製品の操作、広告データ、クラッシュデータ、パフォーマンスデータです。関連付けとトラッキングの有無は、各 SDK の NSPrivacyTracking、NSPrivacyTrackingDomains、各データ型の 利用目的・関連付け・トラッキングの値 と Xcode の集約結果を照合します（#93・#96）。

トラッキングの確定に使う配布物と確認項目は以下のとおりです。

| 配布物・設定 | 【要確認】の内容 |
|---|---|
| Google Mobile Ads と UMP の PrivacyInfo.xcprivacy | NSPrivacyTracking、NSPrivacyTrackingDomains、データ型ごとの関連付け・トラッキングの宣言 |
| Xcode Privacy Report | アプリ本体と SDK の集約結果が回答案と一致するか |
| 配布版 Info.plist | SKAdNetworkItems、NSUserTrackingUsageDescription の有無。広告実装ブランチのソースには前者を記載 |
| AdMob の本番 IDFA メッセージ設定 | ATT を表示しない方針と整合するか。IDFA メッセージが公開されていないか |

#### (B′) A′ 案（ATT なし）の適合性確認の結果（2026-12-12、#96）

オーナー方針は A′ 案の優先です（2026-12-12）。広告収益の最大化より、プライバシー・操作性・初回起動の快適さを重視します。ただし、非パーソナライズ広告や IDFA を取得しないことだけを根拠に「トラッキングなし」とは判断しません。

**確認した根拠**

| 確認項目 | 結果 |
|---|---|
| 採用 SDK | google_mobile_ads 9.2.0 → Google-Mobile-Ads-SDK `~> 13.11`（SPM は 13.11.0 以上）。実際に解決された版は CI の「Resolved ad SDK versions」で記録する |
| Privacy Manifest（CI 実測、p15 §4.4） | GoogleMobileAds は Device ID を `Tracking = true` で宣言しており、トラッキングドメインはない。UMP・Flutter・その他のプラグインはトラッキングを宣言していない |
| Google 公式「App Store data disclosure」（SDK 13.12.0 時点） | Device ID は「広告 ID、またはアプリ・開発者単位の端末識別子」で、目的は第三者広告・分析。ATT・npa の有無で申告が変わるとは書いていない。Privacy Manifest を確認し、開示を最新に保つのは開発者の責任 |
| Google 公式「IDFA」 | ATT が拒否されると、SDK は広告リクエストに IDFA を送らない |
| Google 公式「Privacy strategies」 | Publisher first-party ID（Same App Key）は既定で有効 → **実装で無効化した**（`setSameAppKeyEnabled(false)`、PR で反映） |
| Google ヘルプ「Personalized and non-personalized ads」 | npa は識別子をターゲティングには使わない。ただし、頻度制限と集計レポートには Cookie や広告 ID を引き続き使う |
| Google ヘルプ「Limited ads」 | ローカル識別子を使う機能（頻度制限を含む）をすべて無効にする。主に EEA 向けの仕組みで、iOS で常時使う方法は公式に示されていない |
| Apple「User Privacy and Data Use」 | トラッキングとは、自社アプリのデータを他社のデータと結び付けて、ターゲティング広告や広告効果測定に使うこと、またはデータブローカーと共有することを指す。例外は、端末内だけでの結び付け、データブローカーによる不正対策・セキュリティ目的の利用、信用調査機関の 3 つだけで、頻度制限や集計レポートは例外に入っていない |
| 実際の設定 | ATT プロンプトなし、`NSUserTrackingUsageDescription` なし、`AdRequest(nonPersonalizedAds: true)`、Same App Key 無効、UMP は同意更新の失敗時に保存済みの同意で判断する |
| Xcode Privacy Report | **未確認**。macOS の Xcode Organizer でアーカイブから生成する必要があり、CI（ヘッドレス）では生成できない。代わりに、CI で全 SDK の Privacy Manifest を集約して記録している |

**結論**

- 公式資料からは、A′ 案の構成で Google Mobile Ads SDK が Apple の定義上「トラッキングをしない」ことを**確認できなかった**。
- Google は SDK が Device ID を `Tracking = true` で宣言していることを開示しているだけで、npa や ATT 拒否時の扱いを明示していない。また npa でも、頻度制限と集計レポートには識別子を使うとしている。
- したがって、「トラッキングに使用: いいえ」と申告する根拠はない。一方で「はい」と申告すると、ATT による許可が必要になり、A′ 案の前提と矛盾する。

**代替案（提出前にオーナーが選ぶ）**

| 案 | 内容 | プライバシー・初回起動 | 収益 | 適合性 |
|---|---|---|---|---|
| **C: iOS は R1 で広告なし**（推奨） | iOS では広告 SDK を組み込まず、応援課金だけにする。Android は現行どおり広告あり。広告削除は Android だけで販売する | 最良（ATT も同意画面も不要） | iOS の広告収益がない | 確実。トラッキングも、SDK によるデータ収集もない |
| **B: UMP の後に ATT** | 許可されたときだけ IDFA を使い、「トラッキングに使用: はい」と申告する | 初回に ATT のプロンプトが増える | 最大 | 確実（業界標準の構成） |
| **A′ + Google への照会** | Google（AdMob サポート）に、A′ の構成で Apple の定義上のトラッキングに当たるかを書面で確認する。回答を得られた場合だけ「いいえ」と申告する | A′ のまま | A′ のまま | 回答次第。得られなければ C か B にする |

C は、iOS の収益化の仕様変更です（D-016・D-017）。オーナーの判断が必要です。実装は、iOS で広告 SDK を組み込まない設定に切り替えるだけの小さな変更で済みます。

#### (C) iOS OCR（Apple Vision、D-014・【要確認：R1 搭載】）

| データタイプ | 収集 | ユーザーとの関連付け | トラッキングに使用 | 目的 | 任意開示 / 備考・【要確認】 |
|---|---|---|---|---|---|
| **OCR 処理データ（ページ画像・認識テキスト）** | **いいえ**（申告不要） | — | — | — | iOS 版では **Google ML Kit は使用せず**、OS 標準の Apple Vision フレームワークにより完全オンデバイス・外部送信なしで処理する方針（D-011、`docs/research/p08-ocr.md`）。もし将来 iOS 側で外部送信を伴う別 SDK を採用する場合は、その時点で本表へ追加が必要【要確認】初回公開版への搭載と依存関係を確認。 |

#### (D) アプリ内課金（Apple StoreKit / `in_app_purchase` 3.3.2 実装）

> 参照: Apple Developer「App Privacy Details on the App Store」（確認日 `2026-12-11`）。

| データタイプ | 収集 | ユーザーとの関連付け | トラッキングに使用 | 目的 | 任意開示 / 備考・【要確認】 |
|---|---|---|---|---|---|
| **財務情報 ＞ 支払い情報**（Payment Info） | **いいえ**（申告不要） | — | — | — | Apple（StoreKit）が直接決済を処理し、開発者・アプリがカード情報等に一切アクセスしないため申告不要。 |
| **購入 ＞ 購入履歴**（Purchase History） | **いいえ**（アプリの端末内処理） | — | **いいえ** | アプリの機能（App Functionality） | StoreKit の購入確認・復元と StoreKit 2 の返金・取り消し確認は端末の API で処理します。開発者サーバーへのレシート・購入履歴送信なし。Apple の収集の定義に照らした回答案です。【要確認】提出時に配布版と組み込むプラグインの動作を照合。 |
| **処理済みの取引 ID・広告削除の購入状態** | **いいえ**（アプリの端末内保存） | — | — | アプリの機能（権利の維持、二重処理防止） | StoreKit 2 で確認できない間（オフライン等）は広告削除の保存済み状態を維持します。アプリから外部へ送信しません。 |

---

## 3. ストア提出前チェックリスト（実作業用）

1. **広告 SDK 確定・実機確認**: Google AdMob を基準に、配布版でのメディエーションの有無、EEA・英国・スイスおよび米国州の UMP 設定、同意変更と購入済み起動時の SDK 初期化停止を確認する。公式開示、Xcode Privacy Report、ATT の方針（#96）と本書の全行を照合する。
2. **OCR 搭載有無・通信監査（P08）**: R1 初回公開に OCR を含めない場合は Android ML Kit の行を申告から除外。ML Kit を搭載するリリースではは、事前にネットワークプロキシ／ログで実通信を監査し、PDF 本体・画像・認識テキストが送信されないことと、送信されるメタデータの具体項目を確認してプライバシーポリシーおよび Google Play Data Safety を更新する。
3. **アプリ内課金（`in_app_purchase`）の最終確認**: サーバーレス・オンデバイス完結の構成であることをコードで確認し、Google Play の「購入履歴」および App Store の「購入履歴」の最新ガイドラインに沿って回答を確定する。
4. **プライバシーポリシー URL の掲載**: 【オーナー記入】のプライバシーポリシー公開 URL を、Google Play Console、App Store Connect、および本アプリ内の設定／情報画面（【要確認：アプリ内導線の追加】）へ掲載する。

5. **配布版の Android 権限・宣言**: AAB のマージ済みマニフェストで AD_ID、INTERNET、課金等の権限を確認し、広告 ID の宣言・データ セーフティ・ポリシーの権限記載を照合する（#95）。
6. **オーナー記入項目（#137）**: 対象年齢・Kids Category / ファミリー ポリシーの対象、配信地域、公開 URL、問い合わせ先、事業者表記を確認する。事業者情報と日付等の一覧はプライバシーポリシー末尾を参照する。
7. **購入・同意の実機確認**: iOS の返金・取り消しを StoreKit テストと Sandbox で確認し、Android の支払い待ちでは広告削除権利が付かないことを確認する。UMP の本番メッセージとホームの「広告のプライバシー設定」の導線も確認する。

### 申告案の根拠

- 広告の依存バージョンと NPA・UMP の実装は origin/feat/ads の app/pubspec.yaml、app/lib/ads/google_mobile_ads_gateway.dart、ads_controller.dart と、[P14](../research/p14-ads-consent.md) に基づきます。
- iOS の ATT 方針は origin/feat/ads の app/ios/Runner/Info.plist と [P15](../research/p15-att-decision.md) に基づきます。ビルド成果物による最終照合を #93・#96 に残します。
- 課金のローカル保存・権利確認は origin/feat/iap の app/pubspec.yaml、app/lib/home/settings_store.dart、app/lib/purchase/、app/ios/Runner/AppDelegate.swift に基づきます。公式プラグイン資料でストアとの連携を、各ストアの公式ガイドで収集・共有の判定を確認しました。
- 共有 PDF の取り扱いは origin/feat/share-in の実装と docs/changes/share-in.md に基づきます。Android の PDF 受信用 Intent は AndroidManifest.xml、キャッシュの整理は Android の FileAccessChannel.kt と iOS の AppDelegate.swift を参照しています。

---

## 4. 確認した公式ヘルプ・一次情報一覧（確認日: `2026-12-11`・`2026-12-12`）

| 区分 | 資料名 | 公式 URL | 確認日 |
|---|---|---|---|
| Google Play | Google Play Console ヘルプ — Google Play のデータ セーフティ セクションの情報を提供する（Provide information for Google Play's Data safety section） | https://support.google.com/googleplay/android-developer/answer/10787469 | 2026-12-12 |
| Google Play / Android | Android Developers — Declare your app's data use（データ型定義） | https://developer.android.com/privacy/data-types | 2026-12-11 |
| Google Play / Android | Android Developers — Data safety（データ セーフティ・決済免除要件等） | https://developer.android.com/privacy/data-safety | 2026-12-11 |
| 広告 SDK（Android） | Google AdMob — Google Play data disclosure（Google Mobile Ads SDK） | https://developers.google.com/admob/android/privacy/play-data-disclosure | 2026-12-12 |
| 広告 SDK（iOS） | Google AdMob — App Store data disclosure / App Privacy（Google Mobile Ads SDK） | https://developers.google.com/admob/ios/privacy/data-disclosure | 2026-12-12 |
| OCR（Android） | Google ML Kit — Prepare for Google Play's data disclosure requirements | https://developers.google.com/ml-kit/android-data-disclosure | 2026-12-12 |
| OCR（Android） | Google ML Kit — Terms of Service | https://developers.google.com/ml-kit/terms | 2026-12-11 |
| App Store | Apple Developer — App Privacy Details on the App Store（プライバシー「栄養ラベル」） | https://developer.apple.com/app-store/app-privacy-details/ | 2026-12-12 |
| App Store | Apple Developer — App Store Review Guidelines | https://developer.apple.com/app-store/review/guidelines/ | 2026-12-11 |
| 日本法（参考） | 総務省 — 電気通信事業法 外部送信規律 | https://www.soumu.go.jp/main_sosiki/joho_tsusin/d_syohi/gaibusoushin_kiritsu.html | 2026-12-11 |
| Flutter | in_app_purchase — ストア連携・購入／復元 | https://pub.dev/documentation/in_app_purchase/latest/index.html | 2026-12-12 |
| Google Play | Play Billing — 購入フロー・支払い待ち | https://developer.android.com/google/play/billing/integrate | 2026-12-12 |
| Google Play | Play Console ヘルプ — 広告 ID と AD_ID 権限 | https://support.google.com/googleplay/android-developer/answer/6048248 | 2026-12-12 |
| Apple | StoreKit 2 — 現在の権利情報 | https://developer.apple.com/documentation/storekit/transaction/currententitlements | 2026-12-12 |
| Apple | User Privacy and Data Use — ATT・トラッキングの定義 | https://developer.apple.com/app-store/user-privacy-and-data-use/ | 2026-12-12 |
| Google UMP | 欧州規制メッセージと同意撤回 | https://developers.google.com/admob/flutter/privacy/gdpr | 2026-12-12 |
| Google UMP | 米国州の規制、GPP・制限付きデータ処理 | https://developers.google.com/admob/flutter/privacy/us-states | 2026-12-12 |
