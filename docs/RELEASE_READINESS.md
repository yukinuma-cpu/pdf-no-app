# 初回公開（R1）の準備状況

> 2026-12-12 から残作業の正本は GitHub Issues（[ADR-0012](adr/0012-github-issues-task-management.md)）。各行の Issue は [ISSUES.md の対応表](ISSUES.md#既存のタスク一覧と-issue-の対応表)、マイルストーンは「R1 必須」「R1 推奨」「公開後」。

監査日 2026-12-11。実装状況の基準は develop の `353b36b`（#77）。後続の PR・作業ブランチは進捗の根拠として参照する。状態は **済**（記載した作業の完了を監査で確認）、**未**（実装・判断・確認が残る）、**オーナー作業**（承認・アカウント・ストア操作など）。

[D-015（2026-12-11 オーナー指示）](DECISIONS.md) に基づき、M3 までの主要機能を完成させて R1 を申請する。実装済みの M4 以降の機能も原則として R1 に含め、候補ビルドで受入と掲載文・開示を照合する。[ロードマップ](ROADMAP.md) の品質基準、必須実機項目の合格とオーナー承認、追加費用を発生させない方針を維持する。

## 初期リリース必須

| 項目 | 状態 | 担当 | 根拠・残作業 |
|---|---|---|---|
| ツールバーのカスタマイズ | 未 | 開発 | 差別化要素。閲覧ツールの表示・順序の設定と再起動後の維持を確認する。[ツールバー](../app/lib/ui/reader_toolbar.dart)・[設定](../app/lib/home/settings_store.dart) |
| 下線・取り消し線の作成 UI | 未 | 開発 | 基本注釈の作成を UI まで接続し、外部ビューアで表示を確認する。Rust コアと FRB API は統合済み。#10/#17、[注釈画面](../app/lib/annotations/annotations_page.dart)、RD-17/18 |
| ペン・ハイライトのプリセット | 未 | 開発 | 頻繁に使う注釈の切り替えを優先。監査時点は Open（未マージ）。CI と実機で設定・適用を確認する。[#75](https://github.com/yukinuma-cpu/pdf-no-app/pull/75)、RD-17 |
| ホームのライブラリ導線 | 未 | 開発 | 搭載済みの管理画面をホームから開けるようにし、カスタマイズ時の表示も確認する。#9・[#80](https://github.com/yukinuma-cpu/pdf-no-app/pull/80)、[ホーム](../app/lib/ui/app.dart)、RD-16 |
| クラッシュ後の原本保護・復旧 | 未 | 開発 | 既存の原子的保存・書き戻し復旧と編集開始前チェックを候補ビルドで確認する。強制終了と再起動後に原本または復旧用バックアップが保全されることを検証する。#2/#16、[要件 §4](REQUIREMENTS.md#L39)、RD-04/05/13 |
| iPhone のパスワード入力 | PR 中（実機成功） | 開発 | 実機テストの入力が届かず空パスワードが送られた。[#79](https://github.com/yukinuma-cpu/pdf-no-app/pull/79) の CI・Test Lab 結果に加え、正しいパスワードと誤ったパスワードの両方を実機で手入力する。#38、[入力 UI](../app/lib/ui/pdf_password.dart) |
| 必須 RD の実機受入 | 未 | 開発 | 下記の必須 RD と差別化要素の操作を、候補ビルドで確認する。端末・OS・日付・結果を記録し、残る不具合を修正する。[実機検証](#実機検証) |
| ホームのバナー広告 | 未 | 開発 | D-002・D-017（配置確定 2026-12-12）。ホーム画面の最上部（OS のステータスバーの下、アプリタイトルより上）に固定した Anchored Adaptive Banner。広告と操作領域の間に余白と区切り線を設けて誤タップを防ぐ。広告が表示対象の間は読み込み前・失敗時も広告の高さと余白を予約し、読み込みや更新で操作ボタンの位置を動かさない。広告削除の購入後は広告領域と余白を完全になくす。PDF 閲覧・編集画面には出さない。テスト ID で、スマホ・タブレット × 縦・横、読み込み前後・失敗時のボタン位置不変、ホーム限定、無通信時の動作を確認（RD-08）。同意（UMP）・ATT・地域規制は P14 で調査。作業ブランチ `feat/ads`。[P13 調査](research/2026-12-09-ads-policy-agy.md)・[進捗](PROGRESS.md)・[依存関係](../app/pubspec.yaml) |
| 広告削除課金（永久・買い切り 100 円） | 未 | 開発 | D-016。非消費型。購入・取消・**購入復元**（「購入を復元」と起動時の権利確認）・再起動時の権利反映、購入済み時の広告 SDK 初期化停止を検証する（RD-09）。iOS の返金・取り消しの反映（StoreKit 2 の現在の権利照会。オフライン・通信エラー・検証失敗では外さない）も R1 に含める（2026-12-12 オーナー指示）。`in_app_purchase` で実装、テストはストアのテスト環境。**受入条件: iOS の返金反映は CI のコンパイル成功に加え、Xcode の StoreKit テスト（Transaction Manager での返金）と Sandbox で、起動時・復帰時に広告が戻ること、オフラインでは権利が維持されることを確認する**（D-017）。#87。[P13 応援課金の方式比較](research/p13-support-payments.md) |
| 応援課金（任意・複数回） | 未 | 開発 | D-016。各ストアのアプリ内課金の消費型（Apple IAP / Google Play Billing）。機能解放・特典なし、表記は「応援（チップ）」、外部支援サービスへは誘導しない。広告削除と同じ購入基盤を共用。[方式比較](research/p13-support-payments.md) |
| 掲載文の確定・スクリーンショット撮影 | 未 | 開発 | R1 搭載機能と動作を照合し、Android/iOS のスマホ・タブレットで合成 PDF を使って撮影する。[掲載文案 §7](store/listing-ja.md#7-スクリーンショット-6-枚の構成案)・[ロードマップ](ROADMAP.md) |
| プライバシーポリシー・ストア開示案 | 未 | 開発 | #56 に草案。[草案の確認箇所](#プライバシーポリシー草案の確認箇所)を解消し、実際の SDK・通信、バックアップ、配布ビルドの権限と Privacy Manifest に合わせる。署名データのバックアップ除外は Android の XML と iOS の処理を確認済み。端末移行での検証は RD-23。公開 URL へのアプリ内導線も確認する。[ポリシー案](store/privacy-policy-ja.md)・[開示案](store/privacy-data-safety-ja.md)・[Android ルール](../app/android/app/src/main/res/xml/data_extraction_rules.xml)・[iOS 実装](../app/ios/Runner/AppDelegate.swift) |
| 暗号化の輸出申告に向けた技術資料 | 未 | 開発 | #38 のパスワード付き PDF 閲覧と #57 の AES-256 R6 保存を含め、出荷物の暗号化用途・実装元・配布国を整理する。申告結果に合わせて [Info.plist](../app/ios/Runner/Info.plist) を設定する。[暗号化実装](../core/crates/engine_lopdf/src/password_protection.rs)・[Apple の輸出コンプライアンス案内](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance) |
| release ビルド・容量 | 未 | 開発 | 作業ブランチ `ci/release-audit`（`42f5545`、`.github/workflows/release-audit.yml`）の初回 CI レポートで Android AAB・ABI 別 APK と iOS 未署名アプリの容量・ネイティブライブラリ・マニフェストを点検し、署名済み配布候補とも照合する。Android の各 ABI の配布物で debug 用 `libVkLayer_khronos_validation.so`（進捗記録では約 15 MB）の混入有無を確認し、両 OS のダウンロード／インストール容量と主な内訳を記録する。統合テスト用 PDF がアプリの assets に登録されているため、配布候補での同梱要否も確認する。[進捗](PROGRESS.md)・[assets 定義](../app/pubspec.yaml) |
| 配布物へのライセンス同梱 | 未 | 開発 | release-audit とアプリ内画面で NOTICE、PDFium と採用 SDK を含む第三者ライセンスの同梱と画面表示を照合する。[生成スクリプト](../tool/gen_third_party_licenses.py)・[クリーンビルド](../.github/workflows/clean-build.yml) |
| オフライン動作 | 未 | 開発 | D-004。機内モードで端末内 PDF の閲覧・対象編集・保存・再起動後の再オープン、広告エラー時のホーム操作、購入済み状態の利用を確認する。クラウドプロバイダの未取得ファイルや購入・復元の通信は別条件。OCR を含める場合は D-012〜014 の未取得時案内と取得後オフラインを検証する。[決定事項](DECISIONS.md)・[RD-16](REAL_DEVICE_CHECKLIST.md) |
| クラッシュ報告と外部送信 | 未 | 開発 | 現行のアプリ依存・起動コードに専用の外部クラッシュ報告 SDK は確認できない。公開候補ではアプリ独自の自動送信を追加せず、広告 SDK 等の診断送信と OS・ストア側の診断の扱いを確認し、実挙動を開示する。PDF・画像・認識本文を外部報告に含めない。方針を変える場合はオーナー承認が必要。[アプリ依存](../app/pubspec.yaml)・[起動コード](../app/lib/main.dart)・[要件 §4](REQUIREMENTS.md#L39)・[開示案](store/privacy-data-safety-ja.md) |

## 初期リリース推奨

判断に迷う項目はここに置く。必須項目の実装・受入を優先し、品質基準と追加費用なしの条件を満たして候補ビルドに入れられるものを採用する。

| 項目 | 状態 | 担当 | 根拠・残作業 |
|---|---|---|---|
| 図形・矢印・スタンプの基本形 | 未 | 開発 | 付箋などの基本注釈に追加できると有用。優先度に判断の余地があるため推奨。#20/#40、[注釈画面](../app/lib/annotations/annotations_page.dart)、採用時 RD-17 に互換確認を追加 |
| 基本カメラスキャン | 未 | 開発 | 撮影・トリミング・傾き補正。画像→PDF の既存導線を活用し、カメラ権限・補正・保存を確認する。#55、[画像変換画面](../app/lib/conversion/image_pdf_page.dart)、RD-06 |
| 基本 OCR | 未 | 開発 | D-014 の範囲で R1 に間に合えば提供する。Android ML Kit／iOS Vision、日本語・英語の横書き、検索可能 PDF とテキストのコピー。基本的な読み順と文字座標を補正する。PoC の取得ゲートを移し、明示操作前は取得せず、取得後のオフライン動作と通信を確認する。#64/#70、[D-014](DECISIONS.md)、[P08](POC_PLAN.md#p08-日本語ocr比較後続) |
| OS マルチウィンドウ | 未 | 開発 | 狭幅対策は統合済み。OS ごとの動作は実機結果によって判断するため推奨。#53/#59/#72、[iOS 設定](../app/ios/Runner/Info.plist)、RD-11 |
| 他アプリから共有された PDF を開く | 未 | 開発 | 作業ブランチ `feat/share-in`。検証項目（2026-12-12 オーナー指示）: 複数ファイル、大容量ファイル、一時的なアクセス権（メール添付・ブラウザのダウンロード）、クラウドストレージ経由（Google ドライブ、iCloud Drive の未ダウンロード）、アプリ未起動時と起動済み。各 OS で確認する。#45 は共有の送信、[ファイルアクセス](../app/lib/platform/file_access.dart)、[Android Manifest](../app/android/app/src/main/AndroidManifest.xml) |
| 起動時の復元確認 UI・編集中の自動保存 | 未 | 開発 | 保存済み原本の保護と中断した書き戻しの復旧を必須とし、編集中の状態を復元する UI と自動保存は実装負担を見て判断するため推奨。#2/#16、[復旧処理](../core/crates/pdfapp_core/src/recovery.rs)、RD-05/13 |
| 32 bit ARM の配布可否 | 未 | 開発 | 実機と配布 ABI を照合し、サポート範囲を判断する。配布対象に含める場合は RD-12 合格が必要。[ADR-0005](adr/0005-flutter-rust-bridge.md)、[実機チェック](REAL_DEVICE_CHECKLIST.md#L18) |
| アクセシビリティ | 未 | 開発 | 主要操作の確認は候補ビルドで行い、追加の改善範囲は実機所見で判断するため推奨。リーダーの一部に Semantics、狭幅・文字拡大の部分テストあり。TalkBack／VoiceOver、読み上げ順、主要操作のラベル、文字拡大・狭幅での操作、コントラストを確認する。[リーダー UI](../app/lib/ui/reader_toolbar.dart)・[狭幅テスト](../app/test/narrow_width_test.dart) |

## 公開後のアップデート

| 項目 | 状態 | 担当 | 根拠・残作業 |
|---|---|---|---|
| 注釈ペンの筆圧・パームリジェクションの高度対応 | 未 | 開発 | 固定線幅の手書きを先行し、端末差の検証が必要な高度対応は後続。#20、[P06](POC_PLAN.md#p06-手書き筆圧性能)、RD-07。搭載済みの手書き署名は RD-23 で確認する |
| 消しゴムの高度化 | 未 | 開発 | 既存の一覧からの削除で基本操作を提供し、ストロークの部分消去などは後続。#20、[注釈画面](../app/lib/annotations/annotations_page.dart) |
| 特殊な注釈・独立したコメント | 未 | 開発 | 本文付き付箋を先行し、独立したコメント機能などは後続。#20/#40、[注釈画面](../app/lib/annotations/annotations_page.dart) |
| 高度な OCR | 未 | 開発 | 縦書き・表・項目抽出・歴史資料向けの認識、PaddleOCR の採用判断。D-014 に従って比較結果を保存する。#77、[OCR 比較調査](research/p08-ocr-ondemand.md) |
| 既存 PDF への画像追加・変更 | 未 | 開発 | M4 の未実装機能。#55 で搭載済みの画像→PDF は R1 候補に含める。[機能監査](FEATURES.md#内容編集) |
| 複数ファイル一括処理・処理手順の保存と再実行 | 未 | 開発 | 未実装の M4/M5 機能。既存の個別処理を先行する。[処理フロー](../app/lib/editor/pdf_processing_flow.dart) |
| Office 変換 | 未 | 開発 | 変換の互換性検証が必要。[P09](POC_PLAN.md#p09-office形式との相互変換後続) |
| 既存文字の直接編集・書式変更 | 未 | 開発 | 文字とレイアウトを維持するための検証が必要。#24/#25 の新規 FreeText は R1 候補に含める。[P07](POC_PLAN.md#p07-日本語pdf編集後続) |
| 完全な墨消し | 未 | 開発 | 情報の復元を防ぐ安全性の検証が必要。[機能監査](FEATURES.md#セキュリティ署名) |
| クラウド個別 API | 未 | 開発 | OS ファイルプロバイダ経由を先行し、個別の認証・規約確認は後続。[ファイルアクセス](../app/lib/platform/file_access.dart)・[要件](REQUIREMENTS.md) |

## 公開後の確認（D-016）

| 項目 | 確認方法 |
|---|---|
| 広告収益 | 広告配信サービスの管理画面（表示回数・eCPM・収益） |
| 広告削除の購入率 | ストアの売上レポートの購入数とアクティブ端末数から概算 |
| 応援課金の利用状況 | ストアの売上レポートの消費型アイテムの件数・金額 |

アプリ内に外部送信の解析 SDK は入れない（D-004）。

## ユーザーの判断・操作が必要

| 項目 | 状態 | 担当 | 根拠・残作業 |
|---|---|---|---|
| ストアアカウント・識別子・配布署名 | オーナー作業 | オーナー | Apple Developer Program／Play Console のアカウント、契約と署名を管理し、暫定の `jp.pdfnoapp.app` の登録可否を両ストアで確認して初回登録前に確定。[ADR-0006](adr/0006-app-identifier.md)・[進捗](PROGRESS.md) |
| 広告・課金の本番設定 | オーナー作業 | オーナー | 本番広告アカウントと ID、ストア商品の登録（広告削除 = 非消費型 100 円または最も近い価格、応援 = 消費型の複数価格）、税務・口座、購入テスター。手数料率は各コンソールで最新を確認 |
| 100 円の価格設定の可否 | 未確認 | オーナー | 広告削除（非消費型）と応援（消費型）を両ストアで 100 円にできるか、App Store Connect の価格帯と Play Console の価格範囲で確認。不可なら最も近い価格（D-016）。アプリは価格をストアから取得するため変更不要。[方式比較](research/p13-support-payments.md) |
| 手数料優遇の適用状況 | 未確認 | オーナー | Apple Small Business Program は申請済み（2026-12-12）、承認の確認待ち。Google Play の「年間収益の最初の 100 万 USD」の優遇は登録済み（2026-12-12）、Play Console の表示・最初の売上で適用を確認。[方式比較](research/p13-support-payments.md) |
| プライバシーポリシー・ストア開示の確定と掲載 | オーナー作業 | オーナー | 下表の 41 件（40 行）を確認し、公開事業者名・問い合わせ先・掲載 URL・配信地域・対象年齢・データ取扱いを確定する。承認後に掲載し、App Privacy／データ セーフティを入力する。独自ドメインの要否と費用はオーナー判断。[ポリシー案](store/privacy-policy-ja.md)・[開示案](store/privacy-data-safety-ja.md) |
| 暗号化の輸出申告 | オーナー作業 | オーナー | 技術資料と配布国に基づき App Store Connect の質問に回答し、必要な資料を提出する。[Apple の申告手順](https://developer.apple.com/help/app-store-connect/manage-app-information/determine-and-upload-app-encryption-documentation) |
| 実機の手動確認と受入承認 | オーナー作業 | オーナー | 手動確認に必要な端末・周辺機器・ファイルプロバイダを手配し、必須 RD（進捗にある RD-16〜28 を含む）と差別化要素の実機結果を確認する。[実機検証](#実機検証) |
| 実機サービスの Secrets | オーナー作業 | オーナー | Test Lab は設定済みの Spark・WIF を維持。BrowserStack のアカウントと GitHub Secrets を登録する。無料枠・既存契約を使用し、追加費用が必要な場合は事前承認。[運用記録](FIREBASE_TEST_LAB.md)・[役割分担](DELEGATION.md#実機テストbrowserstackfirebase-test-lab) |
| 審査提出と公開 | オーナー作業 | オーナー | 掲載文・画像・配布ビルドと受入結果を承認し、コンソールに登録して審査提出・公開時期を判断する。[掲載文案](store/listing-ja.md)・[ロードマップ](ROADMAP.md) |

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

## 公開準備の監査記録

| 項目 | 状態 | 担当 | 根拠・残作業 |
|---|---|---|---|
| 日本語ストア掲載文・撮影構成の下書き | 済 | 開発 | #28 に説明文・キーワード・スクリーンショット 6 枚の構成案。[掲載文案](store/listing-ja.md) |
| 識別子の設定 | 済 | 開発 | Android applicationId と iOS Bundle Identifier は暫定の `jp.pdfnoapp.app`。ストアでの正式確定はオーナー作業。[ADR-0006](adr/0006-app-identifier.md)・[Android](../app/android/app/build.gradle.kts)・[iOS](../app/ios/Runner.xcodeproj/project.pbxproj) |
| ライセンス表示と生成 | 済 | 開発 | アプリ内ライセンス表示、NOTICE、第三者ライセンスの生成と PDFium 照合の仕組みあり（#31/#63）。[表示](../app/lib/legal/licenses.dart)・[NOTICE](../NOTICE)・[ADR-0011](adr/0011-shared-docs-and-generated-code.md) |

## 実機検証

[REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md) の監査時点の状態を転記した。RD-01〜28 は全件未完了。下の部分確認と CI の結果は受入の証跡として残す。

- **必須 RD** は RD-01〜05、RD-08〜10、RD-13〜28。RD-03 は長時間閲覧と R1 搭載機能で確認する。RD-19、RD-21〜27 は原則 R1 に含める実装済み M4 機能の受入（フォーム、ページ番号・透かし、画像↔PDF、手書き署名、AES-256 保存、N アップ・冊子・余白調整、圧縮・画質調整とキャンセル・保存）。FreeText は RD-18、白紙 PDF は RD-28。RD-20 は搭載済みの共有シート送信を確認する。
- **搭載範囲に連動する RD** は RD-06（基本スキャン）、RD-11（OS マルチウィンドウ）、RD-12（32 bit ARM を配布する場合）。RD-07 は公開後の注釈ペンの高度対応に合わせて実施する。R1 に基本 OCR を含める場合は、検索・コピー・モデル取得とオフライン動作も受入に追加する。
- **差別化要素の実機確認は必須**。スマホ・タブレットでタブ切替／複数 PDF、左右・上下分割／同一 PDF の別ページ表示、ツールバーの項目変更と再起動後の維持、注釈とプリセットの作成・保存・再表示、ホーム項目の追加・削除・並べ替えと再起動後の維持を確認する。iPhone ではパスワード欄の手入力も確認する。既存 RD にない操作は候補ビルドの受入記録に残す。[P04](POC_PLAN.md#p04-複数タブ分割フローティング)・[ホーム受入テスト](../app/integration_test/home_acceptance_test.dart)・[ホーム設定](../app/lib/home/home_customize_page.dart)・[注釈の実機項目](REAL_DEVICE_CHECKLIST.md#L23)。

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

| 実機環境 | 状態 | 担当 | 結果と残作業 |
|---|---|---|---|
| Firebase Test Lab の認証・実機実行 | 済 | 開発 | Spark・WIF 設定済み。T1 は Android スマホ・タブレット、iPhone SE 3 の 3 台で合格。注釈 4 種の保存・再読込を部分確認。[運用記録](FIREBASE_TEST_LAB.md)・[run 48604186789](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48604186789) |
| Firebase Test Lab の最新機能の受入 | 未 | 開発 | 12/11 の実行は Android スマホ成功、タブレットは無料枠上限で未実行（12/12 再実行予定）、iPhone はパスワード入力テスト失敗。PROGRESS では実機の入力欄に文字が届かず空パスワードを送信したと記録。修正 PR #79 の結果を確認し、手入力で正誤両方のパスワードを試す。[進捗](PROGRESS.md)・[run 48697853508](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48697853508)・[後続診断 run](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48801533336) |
| BrowserStack App Automate | 未 | 開発 | #8 で iPhone/iPad の手動起動 XCUITest スモークを追加。公開 Actions の実行履歴は監査時点で 0 件。Secrets 登録後にアップロードと実機結果を確認する。Firebase Test Lab には iPad がない。[ワークフロー](../.github/workflows/browserstack.yml)・[進捗](PROGRESS.md)・[Test Lab の制約](FIREBASE_TEST_LAB.md#ios-の制約) |
