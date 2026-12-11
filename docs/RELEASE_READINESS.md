# 初回公開（R1）の準備状況

監査日 2026-12-11。実装の基準は develop の `353b36b`（#77）。[ロードマップ](ROADMAP.md) は、実機チェックリストの必須項目合格とオーナー承認を R1 の申請条件としている。状態は **済**（行に記載した作業の完了を確認）、**未**（実装・判断・確認が残る）、**オーナー作業**（承認・アカウント・費用・ストア操作など）。

## R1 に含める機能

[ロードマップ](ROADMAP.md) では M1〜M3 を R1 より前に置く一方、M1+M2 での公開も再評価対象。M4 は R1 の後に置かれている。D-014 は開発優先度と OCR の初期範囲を定めており、R1 の機能一覧や必須 RD 番号は未確定。[決定事項](DECISIONS.md)・[機能監査](FEATURES.md)

| 時期 | 残作業 | 状態 | R1 での扱いと根拠 |
|---|---|---|---|
| M1 | 他アプリから共有された PDF を開く | 未 | 要確認。OS ピッカーは搭載済み。ROADMAP の M1 完了条件に共有受信の明記なし |
| M2 | 起動時の復元確認 UI・編集中の自動保存 | 未 | クラッシュ後の原本保護・復旧の検証は必須（M2 完了条件、REQUIREMENTS §4、RD-05/13）。起動時 UI と自動保存まで R1 に含めるかは要確認 |
| M2 | ライブラリ管理画面へのホーム導線 | 未 | 要確認。ROADMAP の M2 にフォルダ管理があり、搭載機能として出す場合は導線を接続して RD-16 を確認する |
| M3 | OS マルチウィンドウ | 未 | 要確認。M3 の採否に連動。狭幅対策は #59/#72、OS ごとの実機確認は RD-11 |
| M3 | ツールバーのカスタマイズ | 未 | 要確認。ROADMAP の M3 範囲。M1+M2 で公開する場合は後続 |
| M3 | ペン・ハイライトのプリセット | 未 | 要確認。ROADMAP の M3 範囲。#75 は Open（未マージ） |
| M3 | 下線・取り消し線の作成 UI | 未 | 要確認。ROADMAP の M3「注釈一式」に含まれる。FRB API まで統合済み |
| M3 | 注釈ペンの筆圧・消しゴム・パームリジェクション | 未 | 要確認。ROADMAP の M3 と P06。筆圧とパームリジェクションの端末確認は RD-07 |
| M3 | 独立したコメント・図形・矢印・スタンプ | 未 | 要確認。ROADMAP の M3「注釈一式」に含まれる。本文付き付箋は搭載済み |
| M4 | 既存 PDF への画像追加・変更 | 未 | 任意（ROADMAP の標準順序では R1 後）。#55 の画像から PDF を作成する機能とは別 |
| M4 | 複数ファイル一括処理 | 未 | 任意（ROADMAP の標準順序では R1 後） |

すでに搭載された M4 機能は、R1 候補ビルドに含める範囲を確定し、含まれる機能の受入項目・掲載文・開示に反映する。OCR は ROADMAP では M5。D-014 の初期範囲に沿って後続作業を扱う。

## 公開準備

| 項目 | 状態 | 根拠と残作業 |
|---|---|---|
| ホームのバナー広告 | 未 | D-002。P13 の暫定案は AppBar 直下に余白・区切りを設ける固定アダプティブバナー。Notion の「タイトル横を優先」は PROGRESS に記録。狭幅・タブレット・回転時の誤タップ防止を比較して位置を決め、SDK、配信地域、同意・ATT の要否を確定する。テスト ID でホーム限定・無通信時の動作を確認（RD-08）。[P13 調査](research/2026-12-09-ads-policy-agy.md)・[進捗](PROGRESS.md)・[依存関係](../app/pubspec.yaml) |
| 広告削除課金 | 未 | D-002。P13 の買い切り・非消費型案で、購入・取消・復元・再起動時の権利反映と購入済み時の広告 SDK 初期化停止を検証する（RD-09）。[P13 調査](research/2026-12-09-ads-policy-agy.md)・[依存関係](../app/pubspec.yaml) |
| 日本語ストア掲載文・撮影構成の下書き | 済 | #28 に説明文・キーワード・スクリーンショット 6 枚の構成案。[掲載文案](store/listing-ja.md) |
| 掲載文の確定・スクリーンショット撮影 | 未 | R1 搭載機能と動作を照合し、Android/iOS のスマホ・タブレットで合成 PDF を使って撮影する。[掲載文案 §7](store/listing-ja.md#7-スクリーンショット-6-枚の構成案)・[ロードマップ](ROADMAP.md) |
| プライバシーポリシー・ストア開示案 | 未 | #56 に草案。下表の確認箇所を解消し、実際の SDK・通信、バックアップ、配布ビルドの権限と Privacy Manifest に合わせる。署名データのバックアップ除外は Android の XML と iOS の処理を確認済み。端末移行での検証は RD-23。公開 URL へのアプリ内導線も確認する。[ポリシー案](store/privacy-policy-ja.md)・[開示案](store/privacy-data-safety-ja.md)・[Android ルール](../app/android/app/src/main/res/xml/data_extraction_rules.xml)・[iOS 実装](../app/ios/Runner/AppDelegate.swift) |
| 暗号化の輸出申告に向けた技術資料 | 未 | #38 のパスワード付き PDF 閲覧と #57 の AES-256 R6 保存を含め、出荷物の暗号化用途・実装元・配布国を整理する。申告結果に合わせて Info.plist を設定する。[暗号化実装](../core/crates/engine_lopdf/src/password_protection.rs)・[Apple の輸出コンプライアンス案内](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance) |
| 識別子の設定 | 済 | Android applicationId と iOS Bundle Identifier は暫定の `jp.pdfnoapp.app`。ストアでの正式確定はオーナー作業。[ADR-0006](adr/0006-app-identifier.md)・[Android](../app/android/app/build.gradle.kts)・[iOS](../app/ios/Runner.xcodeproj/project.pbxproj) |
| release ビルド・容量 | 未 | GitHub Actions で Android AAB/APK と iOS の配布候補を生成して点検する。Android の各 ABI の配布物で debug 用 `libVkLayer_khronos_validation.so`（進捗記録では約 15 MB）の混入有無を確認し、両 OS のダウンロード／インストール容量と主な内訳を記録する。統合テスト用 PDF がアプリの assets に登録されているため、配布候補での同梱要否も確認する。[進捗](PROGRESS.md)・[assets 定義](../app/pubspec.yaml) |
| ライセンス表示と生成 | 済 | アプリ内ライセンス表示、NOTICE、第三者ライセンスの生成と PDFium 照合の仕組みあり（#31/#63）。[表示](../app/lib/legal/licenses.dart)・[NOTICE](../NOTICE)・[ADR-0011](adr/0011-shared-docs-and-generated-code.md) |
| 配布物へのライセンス同梱 | 未 | release 候補で NOTICE、PDFium と採用 SDK を含む第三者ライセンスの同梱と画面表示を照合する。[生成スクリプト](../tool/gen_third_party_licenses.py)・[クリーンビルド](../.github/workflows/clean-build.yml) |
| アクセシビリティ | 未 | リーダーの一部に Semantics、狭幅・文字拡大の部分テストあり。TalkBack／VoiceOver、読み上げ順、主要操作のラベル、文字拡大・狭幅での操作、コントラストを確認する。[リーダー UI](../app/lib/ui/reader_toolbar.dart)・[狭幅テスト](../app/test/narrow_width_test.dart) |
| オフライン動作 | 未 | D-004。機内モードで端末内 PDF の閲覧・対象編集・保存・再起動後の再オープン、広告エラー時のホーム操作、購入済み状態の利用を確認する。クラウドプロバイダの未取得ファイルや購入・復元の通信は別条件。OCR を含める場合は D-012〜014 の未取得時案内と取得後オフラインを検証する。[決定事項](DECISIONS.md)・[RD-16](REAL_DEVICE_CHECKLIST.md) |
| クラッシュ報告と外部送信 | 未 | 現行のアプリ依存・起動コードに専用の外部クラッシュ報告 SDK は確認できない。公開候補ではアプリ独自の自動送信を追加せず、広告 SDK 等の診断送信と OS・ストア側の診断の扱いを確認し、実挙動を開示する。PDF・画像・認識本文を外部報告に含めない。方針を変える場合はオーナー承認が必要。[アプリ依存](../app/pubspec.yaml)・[起動コード](../app/lib/main.dart)・[要件 §4](REQUIREMENTS.md#L39)・[開示案](store/privacy-data-safety-ja.md) |

### プライバシーポリシー草案の確認箇所

[草案本文](store/privacy-policy-ja.md#L10) に **41 件（40 行）**。`【要確認：…】` と `【要確認】` を出現ごとに数えた。冒頭の編集用注記（5 行目）にある表記例 2 件を除く。ストア向けデータ開示は別の草案。

| 場所 | 件数 | 主な確認内容 |
|---|---:|---|
| [冒頭・§1（12〜27 行）](store/privacy-policy-ja.md#L12) | 7 | 制定日・改定日・提供者・代表者・所在地・識別子・公開 URL |
| [§2（43〜56 行）](store/privacy-policy-ja.md#L43) | 5 | 画像変換・スキャンの公開範囲、署名の実装、広告と OCR の送信、問い合わせ |
| [§3（70〜82 行）](store/privacy-policy-ja.md#L70) | 8 | 作業状態・ライブラリ・権限参照の削除、署名と購入状態、OS バックアップ |
| [§4.3（100〜104 行）](store/privacy-policy-ja.md#L100) | 4 | 公開時の権限、広告 ID、ATT、カメラ・写真 |
| [§5（113〜134 行）](store/privacy-policy-ja.md#L113) | 7 | 購入後の初期化停止、広告 SDK・送信項目・送信先、同意・ATT |
| [§6（143 行）](store/privacy-policy-ja.md#L143) | 1 | 広告削除の商品形態 |
| [§7（153・162 行）](store/privacy-policy-ja.md#L153) | 2 | OCR の提供時期・エンジン・通信 |
| [§9〜11（183・192・202 行）](store/privacy-policy-ja.md#L183) | 3 | 対象年齢、安全管理、改定の告知 |
| [§12（211〜215 行）](store/privacy-policy-ja.md#L211) | 4 | 窓口・連絡先・受付方針・問い合わせ情報の扱い |

## 実機検証

[REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md) の状態を転記した。必要な端末・OS・日付・結果を記録し、R1 の必須 RD を候補ビルドの機能範囲と合わせて確定する。RD-06（スキャン）は M5、RD-07/11 は M3 の範囲に連動。RD-19、RD-21〜27 は M4 機能を搭載する場合の確認対象。

| RD | 項目 | 状態 | 根拠・部分確認 |
|---|---|---|---|
| RD-01 | 描画・スクロール性能 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L7) |
| RD-02 | 実メモリ・休眠タブ | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L8) |
| RD-03 | 発熱・電池消費 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L9) |
| RD-04 | OS ピッカー・プロバイダ・再起動後アクセス | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L10) |
| RD-05 | SAF 書き戻し中断復旧 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L11) |
| RD-06 | カメラスキャン | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L12) |
| RD-07 | 筆圧・パームリジェクション | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L13) |
| RD-08 | 広告表示・誤タップ防止 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L14) |
| RD-09 | 広告削除の購入・復元 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L15) |
| RD-10 | 実プリンタへの印刷 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L16) |
| RD-11 | OS マルチウィンドウ | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L17) |
| RD-12 | 32 bit ARM | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L18) |
| RD-13 | ページ編集の上書き・別名保存 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L19) |
| RD-14 | 抽出・OS 保存先への書き出し | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L20) |
| RD-15 | 結合・外部ビューア互換 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L21) |
| RD-16 | ライブラリ操作・オフライン再起動 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L22) |
| RD-17 | 注釈の配置・保存・Undo/Redo | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L23)、API 経由の保存・再読込は実機で部分確認 |
| RD-18 | FreeText の表示・検索・コピー | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L24)、API 経由の保存・再読込は実機で部分確認 |
| RD-19 | フォーム入力の外部表示 | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L25)、#43 に互換 CI |
| RD-20 | OS 共有シート | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L26) |
| RD-21 | ページ番号・透かし | 未 | [チェック表](REAL_DEVICE_CHECKLIST.md#L27)、#48 に互換 CI |
| RD-22 | 画像と PDF の相互変換 | 未 | [未チェック項目](REAL_DEVICE_CHECKLIST.md#L47) |
| RD-23 | 手書き署名とバックアップ除外 | 未 | [未チェック項目](REAL_DEVICE_CHECKLIST.md#L53) |
| RD-24 | AES-256 の保存結果と権限 | 未 | [未チェック項目](REAL_DEVICE_CHECKLIST.md#L59) |
| RD-25 | N アップ・冊子・余白調整 | 未 | [未チェック項目](REAL_DEVICE_CHECKLIST.md#L63) |
| RD-26 | 圧縮・画質調整 | 未 | [未チェック項目](REAL_DEVICE_CHECKLIST.md#L67) |
| RD-27 | 集約・圧縮のキャンセルと保存 | 未 | [未チェック項目](REAL_DEVICE_CHECKLIST.md#L71) |
| RD-28 | 白紙 PDF の作成・再オープン | 未 | [未チェック項目](REAL_DEVICE_CHECKLIST.md#L75) |

| 実機環境 | 状態 | 結果と残作業 |
|---|---|---|
| Firebase Test Lab の認証・実機実行 | 済 | Spark・WIF 設定済み。T1 は Android スマホ・タブレット、iPhone SE 3 の 3 台で合格。注釈 4 種の保存・再読込を部分確認。[運用記録](FIREBASE_TEST_LAB.md)・[run 48604186789](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48604186789) |
| Firebase Test Lab の最新機能の受入 | 未 | 12/11 の実行は Android スマホ成功、タブレットは無料枠上限で未実行（12/12 再実行予定）、iPhone はパスワード入力テスト失敗。PROGRESS では実機の入力欄に文字が届かず空パスワードを送信したと記録。診断ブランチの結果を確認し、手入力で正誤両方のパスワードを試す。[進捗](PROGRESS.md)・[run 48697853508](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48697853508)・[後続診断 run](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48801533336) |
| BrowserStack App Automate | 未 | #8 で iPhone/iPad の手動起動 XCUITest スモークを追加。公開 Actions の実行履歴は監査時点で 0 件。Secrets 登録後にアップロードと実機結果を確認する。Firebase Test Lab には iPad がない。[ワークフロー](../.github/workflows/browserstack.yml)・[進捗](PROGRESS.md)・[Test Lab の制約](FIREBASE_TEST_LAB.md#ios-の制約) |

## オーナー作業

| 項目 | 状態 | 判断・操作と根拠 |
|---|---|---|
| 公開範囲と実機受入 | オーナー作業 | M3・実装済み M4 の扱いと R1 必須 RD を確定し、手動の端末・周辺機器・プロバイダ確認（進捗では RD-16〜28 を含む）を調整する。[ロードマップ](ROADMAP.md)・[進捗](PROGRESS.md) |
| 広告・課金の方針と本番設定 | オーナー作業 | バナー位置、SDK・同意方針、配信地域、広告削除の商品形態・価格を承認。本番広告アカウントと ID、ストアの商品・購入テスター・支払い設定を用意する。[D-002](DECISIONS.md)・[P13 調査](research/2026-12-09-ads-policy-agy.md) |
| ストア登録・識別子・配布署名 | オーナー作業 | Apple Developer Program／Play Console のアカウント、契約・費用・署名を管理し、`jp.pdfnoapp.app` の登録可否を両ストアで確認して初回登録前に確定する。[ADR-0006](adr/0006-app-identifier.md)・[進捗](PROGRESS.md) |
| ポリシー掲載・ストア開示 | オーナー作業 | 公開事業者名・問い合わせ先・掲載 URL・配信地域・対象年齢・データ取扱いを確定する。承認後に公開し、App Privacy／データ セーフティを入力する。独自ドメインを使う場合は取得と費用を判断する。[ポリシー案](store/privacy-policy-ja.md)・[開示案](store/privacy-data-safety-ja.md) |
| 暗号化の輸出申告 | オーナー作業 | 技術資料と配布国に基づき App Store Connect の質問に回答し、必要な場合は資料を提出する。[Apple の申告手順](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation) |
| 実機サービスの認証・費用 | オーナー作業 | Test Lab は設定済みの Spark・WIF を維持。BrowserStack のアカウントと GitHub Secrets を登録し、追加費用が必要になった場合は事前承認する。[運用記録](FIREBASE_TEST_LAB.md)・[役割分担](DELEGATION.md#実機テストbrowserstackfirebase-test-lab) |
| ストアへの申請と公開 | オーナー作業 | 掲載文・スクリーンショット・配布ビルドを承認し、コンソールへ登録、審査申請、公開時期を判断する。[決定事項](DECISIONS.md)・[ロードマップ](ROADMAP.md) |
