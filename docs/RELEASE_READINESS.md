# 初回公開（R1）の準備状況

> 2026-12-12 から残作業の正本は GitHub Issues（[ADR-0012](adr/0012-github-issues-task-management.md)）。運用は [ISSUES.md](ISSUES.md) を参照。マイルストーンは「R1 必須」「R1 推奨」「公開後」。

更新日 2026-12-13。実装の根拠は develop の b1f09b0 と統合履歴。実機の手順と結果は [REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md)、担当・残作業は各 Issue に記録する。

[D-015（2026-12-11 オーナー指示）](DECISIONS.md) に基づき、M3 までの主要機能を完成させて R1 を申請する。実装済みの M4 以降の機能も原則として R1 に含め、候補ビルドで受入と掲載文・開示を照合する。[ロードマップ](ROADMAP.md) の品質基準、必須実機項目の合格とオーナー承認、追加費用を発生させない方針を維持する。

## 初期リリース必須

| 項目 | 根拠・公開条件 | Issue |
|---|---|---|
| ツールバーのカスタマイズ | 実装済み（[PR #83](https://github.com/yukinuma-cpu/pdf-no-app/pull/83)）。表示・順序の変更と保持を RD-31 で確認 | [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108) |
| 下線・取り消し線の作成 UI | 実装済み（[PR #89](https://github.com/yukinuma-cpu/pdf-no-app/pull/89)）。外部ビューアでの外観は RD-32 | [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108) |
| ペン・ハイライトのプリセット | 実装済み（[PR #75](https://github.com/yukinuma-cpu/pdf-no-app/pull/75)）。設定・保持・保存結果は RD-30 | [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108) |
| ホームのライブラリ導線 | 実装済み（[PR #80](https://github.com/yukinuma-cpu/pdf-no-app/pull/80)）。ホームから開く操作は RD-16 | [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108) |
| クラッシュ後の原本保護・復旧 | 原本の保護と復旧を RD-04/05/13 で確認。中断点のテストは [PR #168](https://github.com/yukinuma-cpu/pdf-no-app/pull/168) | [#100](https://github.com/yukinuma-cpu/pdf-no-app/issues/100)・[#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108) |
| iPhone のパスワード入力 | テスト側の空入力対策を統合済み（[PR #79](https://github.com/yukinuma-cpu/pdf-no-app/pull/79)）。正誤両方の実機手入力は RD-29 | [#141](https://github.com/yukinuma-cpu/pdf-no-app/issues/141) |
| 必須 RD の実機受入 | [実機検証](#実機検証) を参照 | [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108) |
| ホームのバナー広告 | テスト ID で実装済み（[PR #155](https://github.com/yukinuma-cpu/pdf-no-app/pull/155)）。D-017 の配置は RD-08、D-018 の同意は RD-34 | [#96](https://github.com/yukinuma-cpu/pdf-no-app/issues/96)・[#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108)・[#134](https://github.com/yukinuma-cpu/pdf-no-app/issues/134) |
| 広告削除課金・応援（チップ） | 実装済み（[PR #87](https://github.com/yukinuma-cpu/pdf-no-app/pull/87)）。D-016 の購入・復元と支払い待ちは RD-09。iOS の返金・取り消しは StoreKit テストと Sandbox の両方で起動時・復帰時の反映を確認する（D-017） | [#99](https://github.com/yukinuma-cpu/pdf-no-app/issues/99)・[#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108)・[#134](https://github.com/yukinuma-cpu/pdf-no-app/issues/134) |
| 掲載文の確定・スクリーンショット | [掲載文案](store/listing-ja.md) と候補ビルドを照合 | [#106](https://github.com/yukinuma-cpu/pdf-no-app/issues/106) |
| プライバシーポリシー・ストア開示案 | [ポリシー案](store/privacy-policy-ja.md)・[開示案](store/privacy-data-safety-ja.md)。技術根拠と配布版の照合は [開示案の根拠](store/privacy-data-safety-ja.md#配布前の技術根拠) を参照 | [#101](https://github.com/yukinuma-cpu/pdf-no-app/issues/101)・[#137](https://github.com/yukinuma-cpu/pdf-no-app/issues/137) |
| 暗号化の輸出申告に向けた技術資料 | [暗号化用途と申告の技術資料](store/export-compliance-ja.md) | [#102](https://github.com/yukinuma-cpu/pdf-no-app/issues/102)・[#139](https://github.com/yukinuma-cpu/pdf-no-app/issues/139) |
| release ビルド・容量 | [release-audit](../.github/workflows/release-audit.yml) で AAB、ABI 別 APK、iOS 未署名アプリを生成し、容量・ライブラリ・マニフェストを監査する。配布 ABI は arm64-v8a・x86_64（D-019）。署名済み候補と照合する | [#95](https://github.com/yukinuma-cpu/pdf-no-app/issues/95)・[#207](https://github.com/yukinuma-cpu/pdf-no-app/issues/207) |
| 配布物へのライセンス同梱 | release-audit で NOTICE とライセンス資産を検査。表示は [依存とライセンス](OSS_RESEARCH.md#5-スキャンocr-のネイティブ依存) と照合 | [#103](https://github.com/yukinuma-cpu/pdf-no-app/issues/103) |
| オフライン動作 | D-004 と D-012〜D-014。端末内の閲覧・編集・保存・再起動後の再オープン、オフラインの広告と購入済み状態を確認 | [#104](https://github.com/yukinuma-cpu/pdf-no-app/issues/104) |
| クラッシュ報告と外部送信 | [外部送信の監査](reviews/2026-12-13-external-transmission-audit.md) と配布版の開示を照合 | [#105](https://github.com/yukinuma-cpu/pdf-no-app/issues/105)・[#101](https://github.com/yukinuma-cpu/pdf-no-app/issues/101) |

## 初期リリース推奨

| 項目 | 根拠・公開条件 | Issue |
|---|---|---|
| 図形・矢印・スタンプの基本形 | 実装済み（[PR #151](https://github.com/yukinuma-cpu/pdf-no-app/pull/151)・[PR #157](https://github.com/yukinuma-cpu/pdf-no-app/pull/157)）。RD-33 | [#110](https://github.com/yukinuma-cpu/pdf-no-app/issues/110) |
| 基本カメラスキャン | 実装済み（[PR #159](https://github.com/yukinuma-cpu/pdf-no-app/pull/159)）。RD-06 | [#111](https://github.com/yukinuma-cpu/pdf-no-app/issues/111) |
| 基本 OCR | D-014 の範囲を実装済み（[PR #167](https://github.com/yukinuma-cpu/pdf-no-app/pull/167)・[PR #170](https://github.com/yukinuma-cpu/pdf-no-app/pull/170)）。RD-36/37 | [#112](https://github.com/yukinuma-cpu/pdf-no-app/issues/112) |
| OS マルチウィンドウ | RD-11 | [#113](https://github.com/yukinuma-cpu/pdf-no-app/issues/113) |
| 他アプリから共有された PDF を開く | 実装済み（[PR #149](https://github.com/yukinuma-cpu/pdf-no-app/pull/149)）。RD-35 | [#94](https://github.com/yukinuma-cpu/pdf-no-app/issues/94) |
| 起動時の復元確認 UI・編集中の自動保存 | 実装済み（[PR #171](https://github.com/yukinuma-cpu/pdf-no-app/pull/171)）。RD-38 | [#114](https://github.com/yukinuma-cpu/pdf-no-app/issues/114) |
| アクセシビリティ | 主要画面のラベル・タップ領域・大きな文字への対応（[PR #163](https://github.com/yukinuma-cpu/pdf-no-app/pull/163)）。RD-42 | [#116](https://github.com/yukinuma-cpu/pdf-no-app/issues/116) |

## 公開後のアップデート

| 項目 | 根拠・公開条件 | Issue |
|---|---|---|
| 筆圧・パームリジェクション | RD-07 | [#117](https://github.com/yukinuma-cpu/pdf-no-app/issues/117) |
| 消しゴムの高度化 | ストロークの部分消去など | [#118](https://github.com/yukinuma-cpu/pdf-no-app/issues/118) |
| 特殊な注釈・独立したコメント | 本文付き付箋は搭載済み | [#119](https://github.com/yukinuma-cpu/pdf-no-app/issues/119) |
| 高度な OCR | 縦書き・表・項目抽出など（D-014） | [#120](https://github.com/yukinuma-cpu/pdf-no-app/issues/120) |
| 既存 PDF への画像追加・変更 | M4 | [#121](https://github.com/yukinuma-cpu/pdf-no-app/issues/121) |
| 複数ファイル一括処理・処理手順の保存と再実行 | M4/M5 | [#122](https://github.com/yukinuma-cpu/pdf-no-app/issues/122) |
| Office 変換 | P09 | [#123](https://github.com/yukinuma-cpu/pdf-no-app/issues/123) |
| 既存文字の直接編集・書式変更 | P07 | [#124](https://github.com/yukinuma-cpu/pdf-no-app/issues/124) |
| 完全な墨消し | 安全性の検証 | [#125](https://github.com/yukinuma-cpu/pdf-no-app/issues/125) |
| クラウド個別 API | 認証と規約の確認 | [#126](https://github.com/yukinuma-cpu/pdf-no-app/issues/126) |
| Windows・macOS | D1 | [#127](https://github.com/yukinuma-cpu/pdf-no-app/issues/127) |

## 公開後の確認（D-016）

| 項目 | 確認方法 |
|---|---|
| 広告収益 | 広告配信サービスの管理画面（表示回数・eCPM・収益） |
| 広告削除の購入率 | ストアの売上レポートの購入数とアクティブ端末数から概算 |
| 応援課金の利用状況 | ストアの売上レポートの消費型アイテムの件数・金額 |

アプリ内に外部送信の解析 SDK は入れない（D-004）。

## ユーザーの判断・操作が必要

本人が行う作業の順序と手順は [OWNER_RUNBOOK](OWNER_RUNBOOK.md) を参照。

| 項目 | 根拠・公開条件 | Issue |
|---|---|---|
| ストアアカウント・識別子・配布署名 | [ADR-0006](adr/0006-app-identifier.md) | [#133](https://github.com/yukinuma-cpu/pdf-no-app/issues/133) |
| 広告・課金の本番設定 | 本番広告アカウント・ID、ストア商品、地域別 UMP | [#134](https://github.com/yukinuma-cpu/pdf-no-app/issues/134) |
| 100 円の価格設定の可否 | D-016 | [#135](https://github.com/yukinuma-cpu/pdf-no-app/issues/135) |
| 手数料優遇の適用状況 | [比較資料](research/p13-support-payments.md) | [#136](https://github.com/yukinuma-cpu/pdf-no-app/issues/136) |
| プライバシーポリシー・ストア開示の確定と掲載 | [ポリシー案](store/privacy-policy-ja.md)・[開示案](store/privacy-data-safety-ja.md) | [#137](https://github.com/yukinuma-cpu/pdf-no-app/issues/137)・[#138](https://github.com/yukinuma-cpu/pdf-no-app/issues/138) |
| 暗号化の輸出申告 | [技術資料](store/export-compliance-ja.md) | [#139](https://github.com/yukinuma-cpu/pdf-no-app/issues/139) |
| 実機の手動確認と受入承認 | [実機検証](#実機検証) | [#141](https://github.com/yukinuma-cpu/pdf-no-app/issues/141) |
| 実機サービスの Secrets | BrowserStack の登録 | [#140](https://github.com/yukinuma-cpu/pdf-no-app/issues/140) |
| 審査提出と公開 | [掲載文案](store/listing-ja.md) と配布候補の承認 | [#142](https://github.com/yukinuma-cpu/pdf-no-app/issues/142) |

## 公開準備の監査記録

| 項目 | 状態 | 担当 | 根拠・残作業 |
|---|---|---|---|
| 日本語ストア掲載文・撮影構成の下書き | 済 | 開発 | #28 に説明文・キーワード・スクリーンショット 6 枚の構成案。[掲載文案](store/listing-ja.md) |
| 識別子の設定 | 済 | 開発 | Android applicationId と iOS Bundle Identifier は暫定の `jp.pdfnoapp.app`。ストアでの正式確定はオーナー作業。[ADR-0006](adr/0006-app-identifier.md)・[Android](../app/android/app/build.gradle.kts)・[iOS](../app/ios/Runner.xcodeproj/project.pbxproj) |
| ライセンス表示と生成 | 済 | 開発 | アプリ内ライセンス表示、NOTICE、第三者ライセンスの生成と PDFium 照合の仕組みあり（#31/#63）。[表示](../app/lib/legal/licenses.dart)・[NOTICE](../NOTICE)・[ADR-0011](adr/0011-shared-docs-and-generated-code.md) |

## 実機検証

手順と結果は [REAL_DEVICE_CHECKLIST](REAL_DEVICE_CHECKLIST.md) を参照。端末・OS・日付・候補ビルドを記録する。

- **必須の受入**は RD-01〜05、RD-08〜10、RD-13〜32、RD-34 と、タブ・分割表示・ホームのカスタマイズの操作。RD-29 の iPhone 手入力は [#141](https://github.com/yukinuma-cpu/pdf-no-app/issues/141)、Android 配布相当ビルドの起動（RD-43）は [#207](https://github.com/yukinuma-cpu/pdf-no-app/issues/207)。全体の受入は [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108)。
- **搭載機能に連動する受入**は RD-06、RD-11、RD-33、RD-35〜38、RD-42。ページ整理・ライブラリ・ファイル操作の回帰確認は RD-39〜41。RD-07 は高度なペン対応に合わせる。RD-12 は D-019 により R1 の対象外。
- **自動確認の記録**は [Firebase Test Lab](FIREBASE_TEST_LAB.md#実行記録) を参照。注釈 4 種の API 経由の保存・再読込は [run 48604186789](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48604186789) で部分確認。候補ビルドでの受入は [#107](https://github.com/yukinuma-cpu/pdf-no-app/issues/107)、BrowserStack の準備は [#140](https://github.com/yukinuma-cpu/pdf-no-app/issues/140)。
