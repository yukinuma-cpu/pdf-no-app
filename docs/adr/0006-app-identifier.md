# ADR-0006: アプリ識別子 `jp.pdfnoapp.app`（暫定）

- 状態: 承認（暫定。ストア登録時にオーナーが最終確定）
- 日付: 2026-12-09

## 背景
P03 の雛形は暫定 `io.github.yukinumacpu.pdf_no_app` を使っていた。オーナーが第一候補として `jp.pdfnoapp.app` を指定し、Android の applicationId と iOS の Bundle Identifier を可能なら統一するよう指示した（D-007）。

## 決定
- Android `applicationId` / `namespace` と iOS `PRODUCT_BUNDLE_IDENTIFIER` を `jp.pdfnoapp.app` に統一する。iOS テストターゲットは `jp.pdfnoapp.app.RunnerTests`。
- 変更可能に保つため、`tool/set_app_id.py <新ID>` で Android の namespace/applicationId、Kotlin パッケージ（ディレクトリ移動含む）、iOS の PRODUCT_BUNDLE_IDENTIFIER（RunnerTests 含む）を一括変更できるようにした。
- 表示名は Android `android:label`、iOS `CFBundleDisplayName`/`CFBundleName` を「PDFのアプリ」とする。

## 利用可否の確認（2026-12-09、公開情報のみ）
| 確認先 | 結果 | 備考 |
|---|---|---|
| Google Play 公開ページ `details?id=jp.pdfnoapp.app` | 404（公開アプリなし） | 非公開・削除済みアプリによる予約は外部から確認不可 |
| iTunes Lookup API `bundleId=jp.pdfnoapp.app` | resultCount 0 | 同上。App Store Connect の登録可否はオーナーのアカウントで登録時に確定 |
| ドメイン `pdfnoapp.jp` | DNS 上に存在しない（未登録の可能性） | 逆ドメイン方式の慣例上、ドメイン保有は必須ではないが、第三者が取得すると紛らわしい。取得するかはオーナー判断（費用発生） |

**未確認**: App Store Connect / Google Play Console での実登録可否（オーナー本人のアカウントでのみ確認可能）。

## 影響
- applicationId は Play 公開後は変更不可、Bundle ID も App Store 登録後は実質変更不可。**ストア初回登録前に最終確定が必要**（要相談事項）。
- 既存インストール（開発ビルド）は別アプリ扱いになり、端末内データは引き継がれない（開発段階のため問題なし）。
