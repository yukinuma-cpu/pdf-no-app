# 初回公開のオーナー手順書

## 作業順と依存関係

1. ストアアカウント、識別子、配布署名を確定する（[#133]）。Google Play の本番アクセスにクローズドテストが必要なら、この時点で日程を確保する。
2. 公開サイトの方針（[#138]）、国内価格（[#135]）、手数料優遇（[#136]）を確認する。実機サービスの準備（[#140]）も並行できる。
3. 広告・課金の本番 ID とテスターを用意する（[#134]）。地域別同意メッセージの公開にはポリシー URL が必要。
4. 配布予定の機能と地域を基に、ポリシー・開示（[#137]）と暗号化申告（[#139]）を準備する。配布候補の監査資料で照合して確定する。iOS の暗号化申告は TestFlight 配布前にも確認する。
5. 署名済み候補を受け取り、内部テスト・TestFlight で実機受入（[#108]・[#141]）、iOS 返金（[#99]）、掲載素材の最終確認（[#106]）を進める。
6. [R1 の必須項目](RELEASE_READINESS.md#初期リリース必須)を確認して審査提出し、公開時期を決める（[#142]）。CI 評価は D-022 に従い並行する。

CI に渡す署名鍵・API キー・パスワードは、リポジトリの **Settings → Secrets and variables → Actions → New repository secret** で登録する。リポジトリ、Issue、チャット、ログには記載しない。本人のログイン情報、本人確認書類、税務・口座情報は該当サービスの管理画面で扱う。Issue には非秘密の設定値、登録の成否、担当への依頼を残す。[GitHub Actions Secrets](https://docs.github.com/en/actions/security-for-github-actions/security-guides/using-secrets-in-github-actions)

## 1. アカウント・識別子・配布署名（#133）

**目的・完了条件**　両ストアの契約と署名の準備を行い、識別子を確定して ADR-0006 を「承認（確定）」にできる。

**事前に必要なもの**　Google アカウント、二要素認証を設定した Apple Account、各管理画面の権限。未登録なら Play Console は 25 USD（初回のみ）、Apple Developer Program は 99 USD 相当（年会費）。登録区分に応じて本人確認書類、組織の D‑U‑N‑S 番号、Android 実機による端末確認を求められる場合がある。Apple の署名操作には Mac と Xcode、または開発側が用意した署名済み CI 経路が必要。

1. アカウントの登録・本人確認・契約状況を確認する。Play Console の本番アクセス条件を確認する。2023-11-13 より後に作成した対象の個人アカウントは、12 人以上が連続 14 日間参加するクローズドテストを行い、本番アクセスを申請する。内部テストと並行して日程を組む。[Play 登録](https://support.google.com/googleplay/android-developer/answer/6112435)・[個人アカウントのテスト要件](https://support.google.com/googleplay/android-developer/answer/14151465)・[Apple 登録](https://developer.apple.com/help/account/membership/program-enrollment/)
2. 暫定 `jp.pdfnoapp.app` の利用可否を確認する。Apple Developer の **Certificates, Identifiers & Profiles → Identifiers** で明示的な App ID を登録し、App Store Connect の **Apps → ＋ → New App** で Bundle ID を選ぶ。Play Console の **All apps → Create app** でアプリを用意し、初回 AAB のアップロード時にパッケージ名を確認する。競合したら代替 ID を決め、設定の反映後にビルドを作り直す。[Apple App ID](https://developer.apple.com/help/account/identifiers/register-an-app-id/)・[Apple の新規アプリ](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/)・[Play の新規アプリ](https://support.google.com/googleplay/android-developer/answer/9859152)
3. Android はアップロード鍵を作成して保管し、Play App Signing を設定する。iOS は開発側と署名方式を合わせ、手動署名なら Apple Distribution 証明書と App Store Connect 用プロビジョニングプロファイルを用意する。秘密のバックアップはオーナーの管理下に置き、CI で必要な値だけ Secrets に登録する。署名ワークフローの Secrets 名・エンコード形式は【要確認】。登録前に開発側と #133 で合意する。[Play App Signing](https://developer.android.com/studio/publish/app-signing)・[Apple 配布プロファイル](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile/)

**開発への引き渡し**　[#133] に OS 別の確定 ID、表示名、登録・署名の準備状況、Secrets 名だけを記録し ADR 更新を依頼する。**用意済み**　[ADR-0006](adr/0006-app-identifier.md)、[識別子変更ツール](../tool/set_app_id.py)、[Android の applicationId](../app/android/app/build.gradle.kts)、[iOS の Bundle ID](../app/ios/Runner.xcodeproj/project.pbxproj)。

## 2. 掲載先と独自ドメイン（#138）

**目的・完了条件**　ポリシーの公開 URL 方針と問い合わせ先を決める。

**事前に必要なもの**　公開サイトを管理できるアカウント。既存サイトや条件を満たす無料ホスティングを利用できる。独自ドメインを取得する場合は登録・更新費がかかる。取得可否と見積もりは【要確認】。

1. 既存サイト、無料の公開サイト、独自ドメインを比較し、認証不要で読める HTTPS のポリシーページと問い合わせ先を用意できるものを選ぶ。GitHub Pages は利用可能なプランと公開条件を先に確認する。[GitHub Pages](https://docs.github.com/en/pages/getting-started-with-github-pages/about-github-pages)
2. AdMob 用の開発者サイトも決める。ストア掲載からリンクでき、AdMob のクロール対象となるホストのルートに `/app-ads.txt` を置けるか確認する。プロジェクト配下にポリシーを置く場合もルートの公開可否を別途確認する。[AdMob の app-ads.txt](https://support.google.com/admob/answer/9363762)

**開発への引き渡し**　[#138] に独自ドメインの採否、公開先の方針、確定した公開 URL を記録する。**用意済み**　[ポリシー案の事業者情報・問い合わせ先](store/privacy-policy-ja.md)、[ADR-0006](adr/0006-app-identifier.md)。

## 3. 日本の販売価格（#135）

**目的・完了条件**　両ストアで広告削除と各応援商品の価格を確定する。

**事前に必要なもの**　両ストアの商品編集権限、日本向け価格を確認できる商品下書き。価格確認だけなら購入や実機は不要。

1. Play Console の **Monetize with Play → Products → One-time products** と App Store Connect の **Apps → 対象アプリ → In-App Purchases → 対象商品 → Price Schedule** で、日本の購入者向け表示価格を確認する。Apple の基準国・地域と Google Play の地域別価格、税の扱いも見る。[Play の商品作成](https://support.google.com/googleplay/android-developer/answer/1153481)・[Apple の価格設定](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/set-a-price-for-an-in-app-purchase/)
2. 両ストアで広告削除と応援の最小額を 100 円にできるか確認する。100 円が選べない場合は D-016 と #135 に沿って最も近い選択肢を記録し、オーナーが決める。応援の中・大もストア別に決める。実際に選べる価格は【要確認】。

**開発への引き渡し**　[#135] にストア別の円価格（広告削除・応援小／中／大）と 100 円の可否を記録し、[#134] の設定に使う。アプリはストアから表示価格を取得する。**用意済み**　[D-016](DECISIONS.md)、[方式比較](research/p13-support-payments.md)、[購入画面](../app/lib/purchase/purchase_page.dart)。

## 4. 手数料優遇（#136）

**目的・完了条件**　Apple と Google の両方で優遇適用を確認する。

**事前に必要なもの**　契約と売上レポートを閲覧できる権限。手数料は売上から控除される。確認のための本番購入は不要。

1. Apple の Small Business Program は #136 上で申請済み。承認通知、契約の状態、適用開始日を確認する。[Apple Small Business Program](https://developer.apple.com/app-store/small-business-program/)
2. Google は #136 上で登録済み。Play Console の **Associated developer accounts** で 15% 手数料ティアの登録を確認し、最初の売上が計上されたら適用率を照合する。実売上がない段階では管理画面で確認した内容と、売上での照合待ちを記録する。[Google の 15% ティア](https://support.google.com/googleplay/android-developer/answer/10632485)

**開発への引き渡し**　[#136] にストア別の適用状況・確認日・適用開始日・売上照合の有無を記録する。**用意済み**　[手数料と方式比較](research/p13-support-payments.md)。

## 5. 広告とアプリ内課金（#134）

**目的・完了条件**　OS 別の本番広告 ID と商品 ID を確定し開発側に渡す。税務・口座、テスター、同意設定も用意する。

**事前に必要なもの**　AdMob と両ストアの権限、確定したアプリ識別子、#135 の価格、#138 のサイト方針、テスト用アカウントと実機。サービスが求める本人確認・税務・口座資料を手元に用意する。販売にはストア手数料がかかる。

1. AdMob の **Apps → Add app** で Android と iOS を別々に登録する。未公開なら未掲載の選択肢を使う。アプリごとの **Ad units → Add ad unit → Banner** でホーム用ユニットを作成する。公開後のストア関連付け、`app-ads.txt` 検証、配信準備状況の確認は #142 に引き継ぐ。[アプリ設定](https://support.google.com/admob/answer/9989980)・[バナー広告ユニット](https://support.google.com/admob/answer/7311349)
2. **Privacy & messaging** で配信地域に応じて欧州規制・米国州規制メッセージを設定する。#137 の公開 URL を設定してから対象アプリ向けに公開し、テスト端末で同意とプライバシーオプションを確認する。AdMob の IDFA メッセージは未公開とし、D-018 のアプリ内 UMP → ATT の順序を使う。[Privacy & messaging](https://support.google.com/admob/answer/10107561)・[ポリシー URL 設定](https://support.google.com/admob/answer/10113106)・[テスト広告](https://developers.google.com/admob/flutter/test-ads)
3. App Store Connect の **Business** で Paid Apps Agreement、税務、口座を整える。**In-App Purchases** で広告削除を Non-Consumable、応援小・中・大を Consumable として作成する。Play Console は支払いプロファイルを整え、**One-time products** で広告削除と応援 3 件を登録し、購入オプションを設定する。Play での消費処理はアプリが商品 ID に従って行う。[Apple の契約・支払い](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-sections/)・[Apple の商品種別](https://developer.apple.com/help/app-store-connect/reference/in-app-purchases-and-subscriptions/in-app-purchase-types/)・[Play の商品作成](https://support.google.com/googleplay/android-developer/answer/1153481)
4. Google Play は内部テストの参加者登録に加え **License testing** に登録する。Apple は **Users and Access → Sandbox** で Sandbox Apple Account を用意する。試験の広告はテスト広告、決済はストアのテスト環境を使う。[Play Billing テスト](https://developer.android.com/google/play/billing/test)・[Apple Sandbox アカウント](https://developer.apple.com/help/app-store-connect/test-in-app-purchases/create-a-sandbox-apple-account/)

**開発への引き渡し**　[#134] に OS 別に「AdMob App ID（`ca-app-pub-…~…`）／ホームのバナーユニット ID（`ca-app-pub-…/…`）／広告削除・応援小中大の商品 ID／価格／テスター準備状況」を書く。**用意済み**　テスト広告の参照は [Dart](../app/lib/ads/ad_configuration.dart)、Android の [Manifest](../app/android/app/src/main/AndroidManifest.xml) の `com.google.android.gms.ads.APPLICATION_ID`、iOS の [Info.plist](../app/ios/Runner/Info.plist) の `GADApplicationIdentifier`。商品 ID の仮値は [PurchaseProductIds](../app/lib/purchase/purchase_gateway.dart) の `remove_ads`、`support_small`、`support_medium`、`support_large`。

## 6. プライバシーポリシーとストア開示（#137）

**目的・完了条件**　承認したポリシーを公開 URL に掲載し、両ストアの回答を入力する。

**事前に必要なもの**　公開先（#138）、ストアと AdMob の編集権限、実装・SDK・配布地域の確定情報。本人確認書類の再提出や別途費用は掲載作業自体の前提に含めない。

1. 事業者名・公開問い合わせ先・配信地域・対象年齢を決定する。#101 の技術確認結果を受け取り、広告 SDK・ATT/UMP、OCR/スキャン、課金、バックアップ、外部送信、端末とクラウドの扱いを候補ビルドと照合する。
2. ポリシーを掲載し、ログアウト状態で URL が読めることを確認する。同じ URL をストアと AdMob の該当欄に設定し、アプリからの導線が実装されている場合は候補で開く。[AdMob のポリシー URL](https://support.google.com/admob/answer/10113106)
3. Play Console の **App content** で **Privacy policy** と **Data safety** を入力し、広告・広告 ID、対象年齢などの宣言を候補に合わせる。App Store Connect の **Apps → 対象アプリ → App Privacy** に URL と回答を入力して公開する。iOS は Runner と SDK の Privacy Manifest、Xcode Privacy Report、RD-34 の結果と Device ID の回答を照合する。[Play の App content](https://support.google.com/googleplay/android-developer/answer/9859455)・[データ セーフティ](https://support.google.com/googleplay/android-developer/answer/10787469)・[Apple の App Privacy](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/)

**開発への引き渡し**　[#137] に公開 URL、確認した候補、地域・年齢の方針、両ストアへの入力結果と技術確認の参照先を記録する。**用意済み**　[ポリシー案](store/privacy-policy-ja.md)、[開示案の Android §1・iOS §2・提出前 §3](store/privacy-data-safety-ja.md)、[外部送信監査](reviews/2026-12-13-external-transmission-audit.md)。

## 7. 暗号化の輸出申告（#139）

**目的・完了条件**　配布国と実装に基づいて Apple への申告を完了し、配布ビルド内の `Info.plist` と一致させる。

**事前に必要なもの**　App Store Connect の権限、配布国案、候補の暗号化棚卸し。分類や追加資料の要否、個別相談・申請の費用は【要確認】。資料等が必要ならオーナーが判断する。

1. 候補に含まれる AES-256 PDF 保護、暗号化 PDF の読み取り、通信、依存 SDK の用途を技術資料で確認する。フランスなど配布先の追加要件も確認する。暗号化の分類と免除の可否は、候補と配布国に基づいて確定する。
2. App Store Connect の **App Information → App Encryption Documentation** と、対象ビルドの輸出コンプライアンスの質問を確認する。必要な資料を提出し、承認コードが発行された場合は配布ビルドへの反映を依頼する。TestFlight 配布前にも対象ビルドの状態を見る。[Apple の申告手順](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation/)・[暗号化申告の概要](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/)
3. 開発側が配布候補の `ITSAppUsesNonExemptEncryption` と、必要時の `ITSEncryptionExportComplianceCode` を確認し、申告結果と照合する。[Apple の Info.plist キー](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)

**開発への引き渡し**　[#139] に配布対象地域、確定した申告結果、必要な plist の設定方針、提出・承認状況を記録する。公開可否を確認した値だけ Issue に書く。**用意済み**　[技術資料・回答案 §1〜4](store/export-compliance-ja.md) と [Info.plist](../app/ios/Runner/Info.plist)。

## 8. BrowserStack の実機サービス（#140）

**目的・完了条件**　Secrets を登録し、開発側が `browserstack` ワークフローを初回実行できることを確認する。

**事前に必要なもの**　BrowserStack アカウント、GitHub の Secrets 設定権限。App Automate の利用枠と残り時間はアカウントで【要確認】。無料枠を使う。

1. BrowserStack のアカウント設定で Username と Access Key を確認する。[BrowserStack のアクセスキー](https://www.browserstack.com/docs/app-automate/appium/getting-started/java/testng/integrate-your-tests)
2. 冒頭の GitHub Actions Secrets に `BROWSERSTACK_USERNAME` と `BROWSERSTACK_ACCESS_KEY` を登録する。[GitHub Actions Secrets](https://docs.github.com/en/actions/security-for-github-actions/security-guides/using-secrets-in-github-actions)
3. 開発側が Actions の **browserstack → Run workflow** で、iPhone・iPad の初回スモーク実行を確認し、実行 URL と結果を #140 に返す。

**開発への引き渡し**　[#140] に「Secrets 2 件を登録済み」と実行依頼を記録する。**用意済み**　[browserstack.yml](../.github/workflows/browserstack.yml)、[無料枠の運用](DELEGATION.md#実機テストbrowserstackfirebase-test-lab)、[Test Lab の運用](FIREBASE_TEST_LAB.md)。


## 9. 候補ビルドの実機受入（#141・#108）

**目的・完了条件**　候補ビルドで必須 RD と差別化要素をすべて合格させ、端末・OS・日付・候補・結果を [REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md) に記録する。オーナーは #107 の実機自動結果と手動結果を確認し、[#141] で受入を承認する。#108 の初版から増えた項目は [RELEASE_READINESS の実機検証](RELEASE_READINESS.md#実機検証) に従い、RD-43 は [#207](https://github.com/yukinuma-cpu/pdf-no-app/issues/207) にも記録する。

**事前に必要なもの**　Android スマホ／タブレット、iPhone／iPad、充電器、実プリンタ、クラウドの試験アカウント、別の PDF ビューア、合成 PDF 一式、決済テスター。候補の対応 OS・ABI を照合する。手持ちの機材と無料枠を優先し、不足機材への支出はオーナー判断。表の時間は 1 台あたりの操作目安で、ダウンロード、同期、再試験、バックアップ復元の待ち時間は別途見込む。

### 候補ビルドの入手

1. **署名準備前**。GitHub **Actions → release-audit → 対象の実行 → Artifacts** から `android-x86_64-release-apk` を取得する。対応 x86_64 実機でのみ先行確認に使える。現行の workflow は ARM64 APK・AAB もビルドするが、artifact として出す APK は x86_64 のみ。ARM64 実機用には開発側に同じ SHA のインストール可能な APK を依頼する。`android-release-audit` と `ios-release-audit` は監査レポート。iOS の未署名ビルドで手持ちの端末にはインストールできないため、先行実機は Test Lab、#140 の BrowserStack、または開発署名できる端末で行う。[release-audit 定義](../.github/workflows/release-audit.yml)・[Test Lab の実行方法](FIREBASE_TEST_LAB.md)
2. **署名準備後**。D-020 に従い main からタグまたは手動起動で作った候補を開発側から受け取る。Android は **Testing → Internal testing** のリリースにアップロード鍵で署名した AAB を登録し、参加リンクから Play 版を入れる。iOS は App Store Connect に署名済みビルドをアップロードし、輸出コンプライアンスを解決して **TestFlight → Internal Testing** のグループに追加する。招待した iPhone／iPad の TestFlight から入れる。[Play 内部テスト](https://support.google.com/googleplay/android-developer/answer/9845334)・[Apple ビルドのアップロード](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)・[TestFlight 内部テスター](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/)
3. 版／ビルド番号、コミット SHA、Actions 実行 URL、配布経路、広告・課金のテスト設定を記録する。先行確認と署名後の候補を区別し、配布条件に依存する起動・同意・ストア購入などを対象候補で確認する。Test Lab の Robo・instrumentation・XCTest、BrowserStack の自動確認は実行範囲を記録する。実機手動操作やプリンタとの接続が必要な項目は担当を割り当てる。

### 端末別チェック表

1. 各端末で該当列を上から回る。□ は実施枠、— は OS／機種の適用外。具体的な期待結果と例外条件は [RD の正本](REAL_DEVICE_CHECKLIST.md) を参照する。広告削除を買う前にバナー・同意を確認し、RD-34 の購入済み分岐は RD-09 と続けて行う。
2. 強制終了・クラウド断・バックアップ移行は合成文書と試験用アカウントで行う。RD-04/05/13 の中断点やハッシュ、RD-01〜03 の測定は開発側と分担する。[実機性能計測](FIREBASE_TEST_LAB.md#実機性能計測)
3. 各行を実行するたび、下記の書式で端末・OS・日付・候補・結果を記録する。失敗や未実施は理由を添え、候補が変わったときは再確認した行とビルドを記録する。

#### 必須

| 項目 | 操作 | 分 | 準備物 | Android スマホ | Android タブレット | iPhone | iPad |
|---|---|---:|---|:---:|:---:|:---:|:---:|
| RD-43 | コールドスタートを R8 release と benchmark で比較 | 10–20 | ARM64 端末、両ビルド、起動ログ | □ | □ | — | — |
| RD-08 | ホーム広告を縦横・読み込み前後・失敗時に確認 | 8–12 | テスト広告、オンライン・機内モード | □ | □ | □ | □ |
| RD-34 | UMP → ATT、未決定／許可／拒否／制限、削除後の状態 | 25–40 | テスト広告、初期状態と制限端末、デバッガー | — | — | □ | □ |
| RD-29 | PDF パスワードをキーボードで誤入力して再試行し、正しく入力して開く | 5 | 暗号化した合成 PDF | — | — | □ | — |
| RD-04 | ピッカー、再起動、上書き・競合・復旧 | 15–25 | 端末内と Drive／OneDrive／iCloud Drive、ハッシュ記録 | □ | □ | □ | □ |
| RD-05 | SAF 書き戻し中断・再開・再中断 | 20–40 | 書き込み可能な SAF、合成原本・候補、ADB、開発側の中断点観測 | □ | □ | — | — |
| RD-13 | ページ整理の上書き・別名保存・原本保護 | 12–20 | ローカル／クラウドの合成 PDF、ハッシュ記録 | □ | □ | □ | □ |
| RD-14 | 抽出、書き出し、保存先選択のキャンセル | 6–10 | ページ番号付き PDF、外部ビューア | □ | □ | □ | □ |
| RD-15 | 複数 PDF の結合と原本保持 | 6–10 | 端末内・クラウド PDF、外部ビューア | □ | □ | □ | □ |
| RD-16 | ホームからライブラリ、複数選択、オフライン再起動 | 8–12 | 合成 PDF、機内モード | □ | □ | □ | □ |
| RD-28 | 白紙作成・ライブラリから再オープン | 4–6 | 用紙サイズ・向き・ページ数の指定 | □ | □ | □ | □ |
| 差別化要素 | 複数タブ・左右上下分割・同じ PDF の別ページ・フローティング・ホーム項目の追加／削除／並べ替えと再起動 | 10–15 | 合成 PDF 2 件以上 | □ | □ | □ | □ |
| RD-31 | 閲覧ツールバーの変更・再起動・ペイン間の反映 | 5–8 | 複数タブ・分割可能な PDF | □ | □ | □ | □ |
| RD-01 | 大きな PDF・複数タブで描画・スクロールを測る | 10–15 | 300 ページの合成 PDF、性能計測ログ | □ | □ | □ | □ |
| RD-02 | 10 タブで RSS・休眠復帰・メモリ圧迫後の保存 | 15–25 | 同じ PDF、比較ビルド、メモリ計測 | □ | □ | □ | □ |
| RD-03 | 長時間閲覧中の発熱・電池を観測 | 30–45 | 電池残量・温度・輝度の開始／終了記録、搭載時は OCR 等も実施 | □ | □ | □ | □ |
| RD-17 | 注釈 4 種の座標、保存、Undo/Redo、削除 | 15–25 | 回転／CropBox 付き PDF、外付けキーボード、外部ビューア | □ | □ | □ | □ |
| RD-18 | FreeText と付箋の表示・検索・コピー | 8–12 | 日本語・英数字・補助面漢字、Acrobat／Apple プレビュー／Chrome | □ | □ | □ | □ |
| RD-30 | ペンとハイライトのプリセット保持・保存 | 6–10 | テキスト PDF、外部ビューア | □ | □ | □ | □ |
| RD-32 | 蛍光ペン・下線・取り消し線の色・外観 | 8–12 | 狭幅、反転／ダーク、Acrobat／macOS プレビュー／Chrome | □ | □ | □ | □ |
| RD-19 | フォーム入力・保存・外部ビューアの表示 | 6–10 | 合成 AcroForm | □ | □ | □ | □ |
| RD-20 | 共有シートで通常・暗号化 PDF を渡す | 6–10 | 受け取り側アプリ、暗号化合成 PDF | □ | □ | □ | □ |
| RD-21 | ページ番号・透かしの位置と検索 | 8–12 | 回転／CropBox 付き PDF、外部ビューア | □ | □ | □ | □ |
| RD-22 | 画像から PDF、PDF から PNG、上限と中止 | 8–12 | 合成 HEIC／JPEG／PNG、大きな画像 | □ | □ | □ | □ |
| RD-23 | 手書き署名の配置と保存・バックアップ除外 | 12–20 | 架空の署名、対応ペン、移行・復元用テスト端末 | □ | □ | □ | □ |
| RD-24 | AES-256 の保存・正誤パスワード・権限 | 8–12 | 試験用パスワード、Acrobat／macOS プレビュー／Chrome | □ | □ | □ | □ |
| RD-25 | N アップ・冊子・余白のプレビューと出力 | 8–12 | ページ番号付き PDF、外部ビューア | □ | □ | □ | □ |
| RD-26 | 可逆／非可逆圧縮のサイズ・画質 | 6–10 | 画像入りの合成 PDF、サイズ記録 | □ | □ | □ | □ |
| RD-27 | 集約・圧縮の中止・保存・競合検知 | 8–12 | 大容量 PDF、書き込み可能な SAF／iCloud | □ | □ | □ | □ |
| RD-10 | OS の印刷ダイアログから実際に印刷 | 8–12 | 対応実プリンタ、用紙、同じネットワーク | □ | □ | □ | □ |
| RD-09 | ストアの購入・保留・復元・取り消し、応援の再購入 | 15–25 | ストアテスター、署名済み候補、#99 の結果 | □ | □ | □ | □ |

#### 搭載機能に連動

□ の項目は候補の搭載機能と OS の対応状況に応じて実施する。RD-39〜41 は該当するページ整理・ライブラリ・ファイル操作の回帰確認として扱う。RD-07 は高度なペン対応を出すときに確認する（10〜15 分、対応 iPad／Android 端末と Pencil／S ペン）。RD-12 は D-019 により R1 対象外。

| 項目 | 操作 | 分 | 準備物 | Android スマホ | Android タブレット | iPhone | iPad |
|---|---|---:|---|:---:|:---:|:---:|:---:|
| RD-06 | カメラスキャン・権限・初回取得・再試行 | 10–20 | 合成印刷物、カメラ、オンライン／オフライン | □ | □ | □ | □ |
| RD-11 | OS マルチウィンドウ | 8–12 | 対応タブレット、Split View／Stage Manager／DeX 等 | — | □ | — | □ |
| RD-33 | 図形・矢印・スタンプの保存と見え方 | 8–12 | 回転／CropBox 付き PDF、Acrobat／iOS プレビュー | □ | □ | □ | □ |
| RD-35 | 外部から PDF を共有受信 | 12–20 | 共有元アプリ、クラウド、約 200 MB の合成 PDF、複数ファイル | □ | □ | □ | □ |
| RD-36 | OCR 初回取得・認識・コピー・通信確認 | 15–25 | 日本語＋英語の合成スキャン、機内モード、計測ログ | □ | □ | □ | □ |
| RD-37 | 検索可能 PDF の保存・互換性 | 12–20 | 回転／CropBox／既存本文入り PDF、外部ビューア、ハッシュ | □ | □ | □ | □ |
| RD-38 | 自動保存・強制終了・復元・破棄 | 15–25 | 合成原本、オンライン／オフライン、ハッシュ | □ | □ | □ | □ |
| RD-39 | ページ整理の未保存編集の保護 | 5–8 | 変更／未変更の合成 PDF、自動保存搭載時は復元も確認 | □ | □ | □ | □ |
| RD-40 | 移動・改名後の参照、共有コピーの履歴 | 6–10 | ライブラリと共有受信の合成 PDF | □ | □ | □ | □ |
| RD-41 | 権限喪失の案内と分割の部分保存 | 8–12 | 未取得クラウド PDF、権限変更可能な PDF、大容量 PDF | □ | □ | □ | □ |
| RD-42 | 読み上げ・最大文字サイズ・縦横 | 12–20 | TalkBack／VoiceOver、タグ付き PDF、画像 PDF | □ | □ | □ | □ |

### 結果の報告

開発側は [#108] の結果を RD 正本に反映し、オーナーは [#141] に iPhone の正誤手入力と受入可否を記録する。#141 の承認から #108 と #107 の結果を参照できるようにする。未実施・失敗の必須項目は修正または実施後に再判定する。

```text
日付 YYYY-MM-DD／端末 機種／OS バージョン／候補 バージョン＋ビルド番号・SHA
入手経路 内部テスト／TestFlight／Actions URL、実機手動／実機自動
RD-xx  合格／不合格／未実施／対象外
  条件・準備物／操作／期待結果／実際の結果／所要時間
  添付または実行 URL／未実施の理由または再確認先
#141 のみ 受入承認／保留、#108・#107 の結果リンク、RD-29 の正誤それぞれの結果
```

**開発への引き渡し**　上記コメントと個人情報を除いた証跡。**用意済み**　[RD 正本](REAL_DEVICE_CHECKLIST.md)、[Test Lab](FIREBASE_TEST_LAB.md)、[iPhone 入力の修正 PR #79](https://github.com/yukinuma-cpu/pdf-no-app/pull/79)。

## 10. iOS の返金反映を Sandbox で確認（#99）

**目的・完了条件**　返金後のオンライン起動時とフォアグラウンド復帰時に広告が戻り、オフライン・通信エラー時は購入済み状態が維持される。日付・環境・手順を記録し、開発側の StoreKit Configuration テストと合わせて判断する。

**事前に必要なもの**　#134 の商品と Sandbox Apple Account、iPhone／iPad、開発署名された候補または TestFlight、テスト広告、通信を切り替えられる環境。テスターの用意・操作担当と Sandbox の返金要求を実行する手段は【要確認】。Sandbox のテスト購入に実課金は発生しない。

1. **Users and Access → Sandbox** のテスターを使い、使用するビルドに応じて端末の Sandbox にサインインする。開発署名版では Developer Mode を有効にする。TestFlight では Apple の手順に従って Media & Purchases と Sandbox の設定を確認する。[Sandbox アカウント作成](https://developer.apple.com/help/app-store-connect/test-in-app-purchases/create-a-sandbox-apple-account/)・[端末の Sandbox 設定](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox)
2. テスト購入または復元で広告削除を有効にする。ホームのバナー枠が消え、オンラインで再起動しても維持されることを確認する。
3. Apple の Sandbox 返金テスト手順に従い、対象取引の返金シートを開き、理由を選んで要求を送る。Sandbox では承認され、対象取引の権利が取り消される。候補から返金要求を開始できない場合は #99 で開発側と検証経路を決める。起動と復帰は別の試行で確認し、権利が有効だった状態から、取り消し確認後にホームのテスト広告が戻る時点を記録する。[Apple の返金テスト](https://developer.apple.com/documentation/storekit/testing-refund-requests)
4. 権利キャッシュが有効な試行で、機内モードと通信エラーを個別に試す。起動・復帰で広告削除が維持され、再接続後はストアの権利に沿って更新されることを確認する。購入履歴の消去は再試験の準備に使う。

**開発への引き渡し**　[#99] に #108 と同じ形式で候補・環境・起動／復帰／通信エラー別の結果を記録する。取引 ID・テスター情報は記載しない。**用意済み**　[RD-09](REAL_DEVICE_CHECKLIST.md#rd-09-広告削除応援課金) と [StoreKit Configuration](../app/ios/StoreKitConfiguration.storekit)。開発側のローカル返金試験の結果も参照する。CI 自動化の可否は【要確認】。

## 11. ストア掲載素材の最終確認（#106）

**目的・完了条件**　掲載文の記述がすべて候補で確認でき、Android／iOS のスマホ・タブレットの画像がそろう。

**事前に必要なもの**　確定候補、4 種の実機または開発側の撮影結果、合成 PDF、撮影対象機種の素材規格。撮影作業の追加費用は不要。ストアの表示名や端末の通知・履歴に個人情報が出ない状態で行う。

1. 掲載文案 §1〜6 の機能・価格表現と配布予定の候補を照合する。搭載範囲と合わない説明、端末・OS による差、ストア別の価格を #106 に返す。
2. §7 の 6 画面（ホーム、タブ・分割、フローティング、履歴、ページ整理、閲覧・注釈）を基に、両 OS のスマホ・タブレットで合成 PDF を使って撮る。ストアが要求するデバイス枠、ピクセルサイズ、枚数を確認する。[Google Play のプレビュー素材](https://support.google.com/googleplay/android-developer/answer/9866151)・[Apple のスクリーンショット仕様](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/)
3. Play Console の **Main store listing** と App Store Connect の対象バージョンのスクリーンショット欄で、文面・画像・順序を確認する。最終承認は #142 に記録する。[Google Play の掲載情報](https://support.google.com/googleplay/android-developer/answer/9859152)・[Apple の素材アップロード](https://developer.apple.com/help/app-store-connect/manage-app-information/upload-app-previews-and-screenshots/)

**開発への引き渡し**　[#106] に候補番号、OS／端末区分、画像一式の参照先、文面照合結果を記録する。**用意済み**　[日本語掲載文・6 枚の構成案](store/listing-ja.md)。

## 12. 審査提出と公開（#142）

**目的・完了条件**　オーナーが掲載文・画像・配布ビルド・受入結果を承認し、両ストアに審査提出して公開時期を決める。

**事前に必要なもの**　提出権限、署名済み候補、公開素材、開示・暗号化申告の結果、審査用の連絡先と説明。登録料・年会費は #133、売上に対する手数料は #136 で確認する。

1. #133、#134、#137、#139、#141、#106 の結果と [R1 必須項目](RELEASE_READINESS.md#初期リリース必須)を照合する。#99 と #108 を含む受入結果、公開時の対象国、バージョン、ビルド番号、審査用の操作説明と必要なら合成サンプルの入手方法を確認する。
2. Play Console の **Production** に受入済み AAB を選び、**Publishing overview** から審査に送る。Google の案内では **Managed publishing** を使うにはアプリが既に利用可能である必要がある。初めてアプリを公開する場合は審査後の公開を見込んで提出日を決める。クローズドテストを既に公開している場合は、提出前に管理画面で公開方法を確認する。対象アカウントでは本番アクセスの承認も必要。[Google Play リリース](https://support.google.com/googleplay/android-developer/answer/9859348)・[公開の管理](https://support.google.com/googleplay/android-developer/answer/9859654)
3. App Store Connect の対象アプリ・バージョンで受入済みビルドを選ぶ。初回 IAP をバージョンに添付し、**Add for Review → Submit for Review** で提出する。バージョンのリリース方式（手動、承認後自動、指定日時以降）を決める。[Apple の審査提出](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app/)・[IAP の提出](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase/)・[公開方式](https://developer.apple.com/help/app-store-connect/manage-your-apps-availability/select-an-app-store-version-release-option/)
4. 審査結果と公開日時を確認する。掲載後、ストアの公開ページとインストールを確認し、AdMob にストア掲載を関連付けて `app-ads.txt` の検証と配信準備状況を追う。[AdMob アプリ設定](https://support.google.com/admob/answer/9989980)・[app-ads.txt](https://support.google.com/admob/answer/9363762)

**開発への引き渡し**　[#142] にストア別の提出日・バージョン・ビルド番号・審査状態・公開方針と、公開後のストア URL を記録する。**用意済み**　[公開準備の必須項目](RELEASE_READINESS.md)、[掲載文案](store/listing-ja.md)、[開示資料](store/privacy-data-safety-ja.md)。

## 費用のまとめ

| 項目 | 費用 | 無料で使える範囲・代替 |
|---|---|---|
| Google Play Console | 未登録なら 25 USD、初回のみ | 公開前の Android 実機確認は APK・Test Lab を使用できる。[登録](https://support.google.com/googleplay/android-developer/answer/6112435) |
| Apple Developer Program | 未登録なら 99 USD 相当／年。現地価格は登録画面で確認 | Test Lab の iOS 自動実機試験は Apple の配布証明書なしで実績あり。TestFlight・App Store 配布は会員資格が必要。[Apple 登録](https://developer.apple.com/help/account/membership/program-enrollment/)・[実行記録](FIREBASE_TEST_LAB.md#実行記録) |
| ストア手数料 | 有料 IAP の売上に適用。優遇状況は #136 で確認 | ストアのテスト購入は実課金なし。[Play Billing テスト](https://developer.android.com/google/play/billing/test)・[Apple Sandbox](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox) |
| ドメイン・サイト | 独自ドメインの登録・更新料、選択するホスティング料金 | 公開条件を満たす既存サイト・無料ホスティング。app-ads.txt の配置も確認する。 |
| BrowserStack App Automate | 有料プランを選択した場合 | 利用可能な無料枠内のスモークと、手持ち実機での確認。[BrowserStack 料金](https://www.browserstack.com/pricing) |
| Firebase Test Lab | 課金プランを選んだ場合に枠超過等で費用が発生 | Spark 無料枠を使用し、枠切れは翌日に回す。[使用量と割当](https://firebase.google.com/docs/test-lab/usage-quotas-pricing) |
| 機材・周辺機器・専門相談 | 購入・レンタル・相談を選んだ場合 | 手持ちや借用の端末・プリンタ、公式資料で進められる範囲を利用する。 |

追加費用の発生はオーナーが事前に判断する（D-009・D-015）。

[#133]: https://github.com/yukinuma-cpu/pdf-no-app/issues/133
[#134]: https://github.com/yukinuma-cpu/pdf-no-app/issues/134
[#135]: https://github.com/yukinuma-cpu/pdf-no-app/issues/135
[#136]: https://github.com/yukinuma-cpu/pdf-no-app/issues/136
[#137]: https://github.com/yukinuma-cpu/pdf-no-app/issues/137
[#138]: https://github.com/yukinuma-cpu/pdf-no-app/issues/138
[#139]: https://github.com/yukinuma-cpu/pdf-no-app/issues/139
[#140]: https://github.com/yukinuma-cpu/pdf-no-app/issues/140
[#141]: https://github.com/yukinuma-cpu/pdf-no-app/issues/141
[#142]: https://github.com/yukinuma-cpu/pdf-no-app/issues/142
[#108]: https://github.com/yukinuma-cpu/pdf-no-app/issues/108
[#99]: https://github.com/yukinuma-cpu/pdf-no-app/issues/99
[#106]: https://github.com/yukinuma-cpu/pdf-no-app/issues/106
