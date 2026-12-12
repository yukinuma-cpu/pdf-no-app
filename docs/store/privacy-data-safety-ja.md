> **下書き・未承認（オーナー承認前は公開・提出しない）**
>
> - 本書は [privacy-policy-ja.md](privacy-policy-ja.md) の付録として、「PDFのアプリ」の **Google Play「データ セーフティ」** および **App Store「App のプライバシー（プライバシー『栄養ラベル』）」** に回答するための項目下書きをまとめたものです。
> - **法的助言ではない旨の注記**: 本書は開発資料・実装コードおよび公式ヘルプの公開情報をもとに作成した作業用下書きであり、法的助言やストア審査の合格を保証するものではありません。各ストアの申告フォーム・ポリシーおよびサードパーティ SDK の挙動は随時更新されるため、**ストア提出直前に必ず最新公式ヘルプ、導入 SDK の正確なバージョン・`PrivacyInfo.xcprivacy`、および実機通信監査結果と照合し、オーナー責任のもとで最終確認**してください。
> - 未確定・未実装の項目は推測で断定せず **【要確認】** と明記しています。
> - 更新日 2026-12-12。[実装と公式資料の根拠一覧](../changes/privacy-disclosure-update.md)

---

## 0. 申告にあたっての前提整理

1. **アプリ本体の設計（D-004）**: アカウント不要・開発者サーバー（バックエンド）なし・独自アナリティクスなし。PDF ファイル本体・画像・注釈・フォーム入力内容・パスワード・閲覧履歴・しおり・設定・ワークスペース・手書き署名（登録署名ライブラリ）は**すべて端末内のみで処理・保存**され、開発者サーバーへ送信されません。端末内完結のデータは、両ストアの定義上「収集（端末外への送信）」に該当しません。
2. **無料版と広告削除課金後の申告基準**: 広告削除課金後は広告 SDK を初期化しない設計（D-002・P13 調査）であっても、**ストア申告は無料版利用者が該当し得る最大範囲**を基準に回答する必要があります。
3. **コンポーネントの実装・決定状況（2026-12-12 時点）**:
   - **広告 SDK**: Google AdMob のバナーをホームのみに表示します。iOS は UMP の後、最初の広告読み込み前に未決定の場合だけ ATT を一度要求します。ATT 許可済みの iOS のみ Same App Key を有効にし、パーソナライズの可否を UMP に委ねます。Android と未決定・拒否・制限時の iOS は非パーソナライズ広告を要求します。広告削除済みの場合は UMP・ATT・広告 SDK の初期化を行いません。
   - **アプリ内課金**: Flutter in_app_purchase 3.3.2（Google Play Billing / Apple StoreKit）。D-016 の広告削除（非消費型・購入復元あり）と応援課金（消費型・複数回・特典なし）を実装。月額課金なし。
   - **スキャン・OCR**: iOS は VisionKit と Apple Vision。Android は ML Kit Document Scanner 16.0.0 と Text Recognition v2 日本語非バンドル版 16.0.2 を使用します。スキャン用モジュールと OCR モデルは Google Play 開発者サービス経由で取得します。検索可能 PDF は別名保存します。
   - **自動保存・原本保護**: 作業コピー、編集ジャーナル、書き戻し用の復旧データはアプリ専用領域に置き、OS バックアップから除外する構成です。
4. **Google Play と App Store の概念の違い**:
   - **Google Play（データ セーフティ）**: 「**収集**（端末外へ送信）」「**共有**（第三者へ転送）」「**一時的処理**」「**任意（オプション）か必須か**」「**目的**」をデータタイプごとに申告。
   - **App Store（App のプライバシー）**: 「**収集**（端末外へ送信）」「**ユーザーとの関連付け（Linked / Not Linked）**」「**トラッキングに使用（Used to Track You）**」「**目的**」「**任意開示（Optional Disclosure）の除外条件該当有無**」をデータタイプごとに申告。

---

## 1. Google Play「データ セーフティ」回答下書き（Android）

### 1.1 概要セクション（フォーム前半の共通質問）

| 質問項目 | 回答案 | 根拠・【要確認】 |
|---|---|---|
| アプリで必要なユーザーデータの種類のいずれかを収集または共有していますか？ | **はい** | AdMob の SDK が広告配信に伴いデータを収集・共有します。課金については Google Play の処理と端末内の保存を §1.2(D) で区別します。ML Kit OCR の利用統計も収集に含めます。Document Scanner 固有の通信は §1.2(C′) を参照します。 |
| アプリによって収集されるすべてのユーザーデータは転送中に暗号化されますか？ | **はい（暫定）** | Google Mobile Ads SDK と ML Kit は公式開示で転送中の暗号化を説明しています。Google Play Billing の通信も含め、配布版の全通信で平文 HTTP がないことを【要確認】。 |
| ユーザーがデータの削除をリクエストする方法を提供していますか？ | **アカウント削除要件は対象外**。収集データの削除申請は【要確認・本人】 | Google Play のアカウント削除要件はアプリ内でアカウントを作成できる場合に適用されます。SDK データを含む削除申請窓口と対応範囲は別途確定します。 |
| アプリでアカウントを作成できますか？ | **いいえ** | D-004 によりアカウント不要 |
| 独立したセキュリティ審査（MASA 等）を受けましたか？ | **いいえ** | 現時点で審査を受けた記録は確認できません。 |
| Google Play のファミリー ポリシーに準拠していますか？ | **【要確認・本人】** | 対象年齢層とファミリー ポリシーへの該当性（#137） |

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

#### (C) Android OCR（Google ML Kit Text Recognition v2 日本語非バンドル版）

モデル取得は利用者の操作で開始し、ページ画像・認識結果の処理は端末内で行います。Google の Android 向け公式開示では、利用統計は HTTPS で Google に送られ、Google は開示対象データを第三者へ移転しないと説明しています。収集の目的は診断・利用状況分析です。

| データカテゴリ / タイプ | 収集 | 共有 | 一時的処理・必須／任意 | 目的・備考 |
|---|---|---|---|---|
| PDF・ページ画像・認識テキスト | いいえ | いいえ | — | 画像と認識結果は Google に送信されないと ML Kit 規約に明記。検索可能 PDF は別名保存。 |
| アプリの情報とパフォーマンス ＞ 診断 | はい | いいえ（案） | 【要確認】 | アナリティクス。端末・アプリ情報、イベント、機能バージョン、API 設定（画像形式・解像度等）、入出力サイズ。 |
| アプリの情報とパフォーマンス ＞ その他のアプリのパフォーマンス データ | はい（案） | いいえ（案） | 【要確認】 | アナリティクス。処理時間などのパフォーマンス指標。 |
| デバイスまたはその他の ID | はい | いいえ（案） | 【要確認】 | アナリティクス。非バンドル版の端末識別子とインストール単位識別子。 |

公式資料にはこのアプリでの保持時間と収集を回避できる条件が示されていません。OCR が任意機能であることと、各統計項目の収集を利用者が選べることを分けて確認します。

#### (C′) Android 基本スキャン（ML Kit Document Scanner）

| データカテゴリ / タイプ | 収集 | 共有 | 根拠・備考 |
|---|---|---|---|
| 書類画像・生成 PDF | いいえ | いいえ | 撮影・補正は端末内。Google Play 開発者サービスがカメラ権限を使用し、選択したスキャン結果をアプリに返します。アプリで PDF に変換します。 |
| モジュール取得・利用統計 | 【要確認】 | 【要確認】 | モデル・スキャン処理・画面は Google Play 開発者サービス経由で配信。ML Kit 共通資料には性能・利用統計の説明がありますが、Document Scanner 固有の端末情報・識別子等の一覧や送信条件は確認できません。収集・共有・目的・一時的処理・必須／任意の回答は配布候補の調査後に確定します。 |

#### (D) アプリ内課金（Google Play Billing Library / `in_app_purchase` 3.3.2 実装）

> 参照: Google Play Console ヘルプ（10787469）、Android Developers「Declare your app's data use / Data safety」（確認日 `2026-12-11`）。

| データカテゴリ / タイプ | 収集 | 共有 | 一時的処理 | 収集は任意か | 目的（想定） | 備考・【要確認】 |
|---|---|---|---|---|---|---|
| **財務情報 ＞ 購入履歴**（広告削除・応援課金の購入結果、広告削除の購入復元） | **【要確認】** | **いいえ**（アプリからの第三者共有なし） | —（アプリの端末内保存） | **はい（任意）**【要確認】購入状態の確認は、購入操作をしなくても起動時に行われる（#105 監査）。この照会が「収集」に当たるか、当たる場合に任意と答えられるかを配布版で確認する | アプリの機能（購入処理、権利確認・復元、二重処理防止） | Google Play が決済・照会を処理し、アプリは受け取った結果から購入状態と処理済み取引 ID を端末に保存します。端末内保存自体は収集に該当しません。Play Billing の通信で申告対象となる購入履歴があるかを、決済情報の免除と区別して配布版で確認します。 |
| **財務情報 ＞ ユーザーの支払い情報**（クレジットカード番号・口座等） | **いいえ**（申告不要） | **いいえ** | — | — | — | 決済情報は Google Play が直接収集・処理し、本アプリは一切アクセスしないため、公式ガイドの免除要件に該当。 |
| **処理済み取引 ID・支払い待ち状態** | **いいえ**（アプリの端末内処理） | **いいえ** | — | — | アプリの機能 | アプリが独自に端末外へ送信する経路なし。Google Play が支払い待ち（PENDING）を返す間は権利を付与しません。SDK・ストア自身の処理は購入履歴の行で確認します。 |

---

## 2. App Store「App のプライバシー（プライバシー『栄養ラベル』）」回答下書き（iOS）

### 2.1 概要（App Store Connect の基本設定）

| 確認事項 | 回答案 | 根拠・【要確認】 |
|---|---|---|
| このアプリまたはサードパーティパートナーはデータを収集しますか？ | **はい** | ホーム画面の Google Mobile Ads SDK と UMP がデータを収集する場合があります。データ型と利用目的は §2.2(B) を参照。 |
| トラッキング（Data Used to Track You）を行いますか？ | **はい（#96）** | Apple の ATT を許可したユーザーについて、Device ID をトラッキングに使用します。 |
| `PrivacyInfo.xcprivacy`（Privacy Manifest）の確認 | **Runner の宣言を追加済み。配布版で照合** | [Runner のマニフェスト](../../app/ios/Runner/PrivacyInfo.xcprivacy)では、アプリ本体のトラッキングを `false`、トラッキングドメインと収集データ型を空配列とし、Required Reason API を 3 区分で申告しています。[理由コードと呼び出し箇所](../changes/ios-privacy-manifest.md)を参照。広告 SDK の収集・トラッキングの申告には SDK 同梱のマニフェストを使用します（PR #155 の CI 記録は §2.2(B′) 参照）。【要確認】配布アーカイブで Runner と SDK の同梱マニフェストを確認し、Xcode Privacy Report で関連付け・目的・トラッキング・Required Reason API を照合します。 |
| 子ども向け（Kids Category）に該当しますか？ | **【要確認・本人】** | 対象年齢・Kids Category（#137） |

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
| **位置情報 ＞ おおよその位置情報**（Coarse Location：IP アドレスからの推定） | **はい** | 【要確認】 | **いいえ**（CI の SDK 宣言） | サードパーティの広告（Third-Party Advertising）、アナリティクス（Analytics） | 任意開示の対象外（広告目的・自動送信）。【要確認：SDK 同梱 `PrivacyInfo.xcprivacy` と照合】 |
| **識別子 ＞ デバイス ID**（Device ID：アプリまたは開発者単位の識別子、IDFA は許可時のみ） | **はい** | 【要確認】 | **はい（ATT 許可時のみ）** | サードパーティの広告、自社の広告またはマーケティング、アナリティクス | 任意開示の対象外。IDFA を利用する場合は ATT 許可ダイアログ必須。【要確認】配布成果物と AdMob の IDFA メッセージ設定を照合（#96） |
| **使用状況データ ＞ 製品の操作**（Product Interaction：起動・タップ等） | **はい** | 【要確認】 | **いいえ**（CI の SDK 宣言） | サードパーティの広告（Third-Party Advertising）、アナリティクス（Analytics） | 任意開示の対象外。【要確認：SDK 同梱 `PrivacyInfo.xcprivacy` と照合】 |
| **使用状況データ ＞ 広告データ**（Advertising Data：表示された広告等） | **はい** | 【要確認】 | **いいえ**（CI の SDK 宣言） | サードパーティの広告（Third-Party Advertising）、アナリティクス（Analytics） | 任意開示の対象外。【要確認：SDK 同梱 `PrivacyInfo.xcprivacy` と照合】 |
| **診断 ＞ クラッシュデータ**（Crash Data） | **はい** | 【要確認】 | **いいえ**（CI の SDK 宣言） | サードパーティの広告、アナリティクス、アプリの機能【要確認】 | 任意開示の対象外（自動送信）。AdMob 公式開示ではクラッシュログはユーザー非紐付けとされるが、導入版の `PrivacyInfo.xcprivacy` で最終確認【要確認】 |
| **診断 ＞ パフォーマンスデータ**（Performance Data：起動時間・ハング率・消費電力等） | **はい** | 【要確認】 | **いいえ**（CI の SDK 宣言） | サードパーティの広告、アナリティクス、アプリの機能 | 任意開示の対象外。【要確認：導入版の `PrivacyInfo.xcprivacy` で Linked / Tracking 区分を確認】 |
| **診断 ＞ その他の診断データ** | **はい（CI の SDK 宣言）** | 【要確認】 | **いいえ**（CI の SDK 宣言） | 【要確認】 | 公式公開表と CI 記録の粒度が異なるため、配布版のデータ型・目的を照合します。 |

PR #155 の UMP マニフェストには概略位置・パフォーマンス・製品の操作がアプリの機能目的で記録されています。該当するデータ型には UMP の目的も含めます。

Google の公式開示で確認できるデータ型は、おおよその位置情報、デバイス ID、製品の操作、広告データ、クラッシュデータ、パフォーマンスデータです。関連付けとトラッキングの有無は、各 SDK の NSPrivacyTracking、NSPrivacyTrackingDomains、各データ型の 利用目的・関連付け・トラッキングの値 と Xcode の集約結果を照合します（#93・#96）。

トラッキングの確定に使う配布物と確認項目は以下のとおりです。

| 配布物・設定 | 【要確認】の内容 |
|---|---|
| Google Mobile Ads と UMP の PrivacyInfo.xcprivacy | NSPrivacyTracking、NSPrivacyTrackingDomains、データ型ごとの関連付け・トラッキングの宣言 |
| Xcode Privacy Report | アプリ本体と SDK の集約結果が回答案と一致するか |
| 配布版 Info.plist | SKAdNetworkItems、NSUserTrackingUsageDescription の有無。両方をソースに記載 |
| AdMob の本番 IDFA メッセージ設定 | アプリ側が UMP の後に ATT を要求するため、UMP の IDFA メッセージが未公開であること |

#### (B′) B 案の採用と申告根拠（2026-12-12、#96）

オーナーが B 案を採用（2026-12-12）。Android・iOS ともにホームのバナー、100 円の永久広告削除、任意の応援課金を提供します。

**確認した根拠**

| 確認項目 | 結果 |
|---|---|
| 採用 SDK | google_mobile_ads 9.2.0 → Google-Mobile-Ads-SDK `~> 13.11`（SPM は 13.11.0 以上）。実際に解決された版は CI の「Resolved ad SDK versions」で記録する |
| Privacy Manifest（CI 実測、p15 §4.4） | GoogleMobileAds は Device ID を `Tracking = true` で宣言しており、トラッキングドメインはない。UMP・Flutter・その他のプラグインはトラッキングを宣言していない |
| Google 公式「App Store data disclosure」（公開ページの開示） | Device ID は「広告 ID、またはアプリ・開発者単位の端末識別子」で、目的は第三者広告・分析。ATT・npa の有無で申告が変わるとは書いていない。Privacy Manifest を確認し、開示を最新に保つのは開発者の責任 |
| Google 公式「IDFA」 | ATT が拒否されると、SDK は広告リクエストに IDFA を送らない |
| Google 公式「Privacy strategies」 | Publisher first-party ID（Same App Key）は既定で有効。iOS では ATT の許可を確認した場合のみ有効化する |
| Google ヘルプ「Personalized and non-personalized ads」 | npa は識別子をターゲティングには使わない。ただし、頻度制限と集計レポートには Cookie や広告 ID を引き続き使う |
| Google ヘルプ「Limited ads」 | ローカル識別子を使う機能（頻度制限を含む）をすべて無効にする。主に EEA 向けの仕組みで、iOS で常時使う方法は公式に示されていない |
| Apple「User Privacy and Data Use」 | トラッキングとは、自社アプリのデータを他社のデータと結び付けて、ターゲティング広告や広告効果測定に使うこと、またはデータブローカーと共有することを指す。例外は、端末内だけでの結び付け、データブローカーによる不正対策・セキュリティ目的の利用、信用調査機関の 3 つだけで、頻度制限や集計レポートは例外に入っていない |
| 実際の設定 | iOS は UMP の後に ATT を確認する。許可済みの場合は UMP の同意に従い、許可以外は非パーソナライズ広告を指定して Same App Key を無効化する |
| Xcode Privacy Report | **未確認**。macOS の Xcode Organizer でアーカイブから生成する必要があり、CI（ヘッドレス）では生成できない。代わりに、CI で全 SDK の Privacy Manifest を集約して記録している |

**結論**

オーナーが B 案を採用（2026-12-12）。PR #155 の CI 実測に従い、App Store Connect では Device ID を「トラッキングに使用する」と申告します。実行時の利用は ATT 許可時に限ります。SDK の更新時と提出前に配布版の Privacy Manifest・Xcode Privacy Report を照合します。

#### (C) iOS 基本スキャン・OCR

| データタイプ | 収集 | ユーザーとの関連付け | トラッキングに使用 | 目的・備考 |
|---|---|---|---|---|
| カメラで撮影した書類画像・生成 PDF | いいえ | — | — | VisionKit で撮影し、端末内で PDF に変換。カメラの利用目的は `NSCameraUsageDescription` に記載。 |
| OCR のページ画像・認識テキスト・検索可能 PDF | いいえ | — | — | iOS 16 以降の Apple Vision で端末内処理。検索可能 PDF は別名保存。 |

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
2. **Android スキャン・OCR の通信確認**: Google Play 開発者サービスによる初回取得、取得後の実行とオフライン復帰を分けて確認します。画像・認識結果の扱いは SDK の公式説明と実装を根拠とし、通信量だけで送信内容の有無を判断しません。
3. **アプリ内課金（`in_app_purchase`）の最終確認**: サーバーレス・オンデバイス完結の構成であることをコードで確認し、Google Play の「購入履歴」および App Store の「購入履歴」の最新ガイドラインに沿って回答を確定する。
4. **プライバシーポリシー URL の掲載**: 【要確認・本人】のプライバシーポリシー公開 URL を、Google Play Console、App Store Connect、および本アプリ内の設定／情報画面（現行の `app/lib` にポリシーへの導線は確認できません）へ掲載する。

5. **配布版の Android 権限・宣言**: AAB のマージ済みマニフェストで AD_ID、INTERNET、課金等の権限を確認し、広告 ID の宣言・データ セーフティ・ポリシーの権限記載を照合する（#95）。
6. **オーナー記入項目（#137）**: 対象年齢・Kids Category / ファミリー ポリシーの対象、配信地域、公開 URL、問い合わせ先、事業者表記を確認する。事業者情報と日付等の一覧はプライバシーポリシー末尾を参照する。
7. **購入・同意の実機確認**: iOS の返金・取り消しを StoreKit テストと Sandbox で確認し、Android の支払い待ちでは広告削除権利が付かないことを確認する。UMP の本番メッセージとホームの「広告のプライバシー設定」の導線も確認する。

### 申告案の根拠

- 広告の依存バージョンと NPA・UMP の実装は develop の app/pubspec.yaml、app/lib/ads/google_mobile_ads_gateway.dart、ads_controller.dart と、[P14](../research/p14-ads-consent.md) に基づきます。
- iOS の ATT 方針は app/ios/Runner/Info.plist と [P15](../research/p15-att-decision.md) に基づきます。ビルド成果物による最終照合を #93・#96 に残します。
- 課金のローカル保存・権利確認は develop の app/pubspec.yaml、app/lib/home/settings_store.dart、app/lib/purchase/、app/ios/Runner/AppDelegate.swift に基づきます。公式プラグイン資料でストアとの連携を、各ストアの公式ガイドで収集・共有の判定を確認しました。
- 共有 PDF の取り扱いは develop の実装と docs/changes/share-in.md に基づきます。Android の PDF 受信用 Intent は AndroidManifest.xml、キャッシュの整理は Android の FileAccessChannel.kt と iOS の AppDelegate.swift を参照しています。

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
