# R1 配布候補ビルド

関連 Issue は #133（配布署名の開発側）と #95（配布物の点検）。

- CI の外部 Actions は、確認済みのバージョンをコミット SHA で固定する。配布候補では FRB 生成器のキャッシュを使わない。
- Android と iOS の署名ジョブは GitHub Environment `release-candidate` を使用する。オーナーにはデプロイ元を `main` に限定し、承認者を設定することを推奨する。
- Android の Gradle Wrapper は、ダウンロードした Gradle 9.5.0 配布 ZIP を SHA-256 で検証する。

## GitHub Actions Secrets

Android は次の 4 件を登録する。Play Console に登録する upload 証明書に対応する鍵を使用する。

| 名前 | 形式 |
| --- | --- |
| `ANDROID_UPLOAD_KEYSTORE_BASE64` | upload 鍵を含む JKS または PKCS#12 ファイルの Base64 |
| `ANDROID_KEYSTORE_PASSWORD` | キーストアのパスワード |
| `ANDROID_KEY_ALIAS` | upload 鍵のエイリアス |
| `ANDROID_KEY_PASSWORD` | upload 鍵のパスワード |

CI が一時キーストアのパスを `ANDROID_KEYSTORE_PATH` に設定する。Gradle はこのパスとパスワード・エイリアスの 4 変数が揃うと upload 鍵を使い、不足時は従来の debug 署名を使う。

iOS は次の署名用 3 件を登録する。プロファイルには Runner の Bundle ID、配布証明書と同じチーム、対応する App ID を使用する。

| 名前 | 形式 |
| --- | --- |
| `IOS_DIST_CERT_P12_BASE64` | Apple Distribution 証明書と秘密鍵を含む PKCS#12 ファイルの Base64 |
| `IOS_DIST_CERT_PASSWORD` | PKCS#12 の書き出しパスワード |
| `IOS_PROVISIONING_PROFILE_BASE64` | App Store Connect 配布用 `.mobileprovision` ファイルの Base64 |
| `APPSTORE_API_KEY_ID` | App Store Connect チーム API キーの Key ID |
| `APPSTORE_API_ISSUER_ID` | チーム API キーの Issuer ID |
| `APPSTORE_API_KEY_P8_BASE64` | チーム API の秘密鍵 `.p8` ファイルの Base64 |

API キーの 3 件は TestFlight にアップロードする場合に必要。キーには対象アプリのビルドをアップロードできる権限を付与する。

Base64 は改行を含まない文字列として扱う。Bash と GitHub CLI を使う場合は、ファイルから Secret へ直接渡せる。次のファイル名は置き換える。

```bash
base64 < upload-keystore.jks | tr -d '\r\n' | gh secret set ANDROID_UPLOAD_KEYSTORE_BASE64
base64 < distribution.p12 | tr -d '\r\n' | gh secret set IOS_DIST_CERT_P12_BASE64
base64 < app-store.mobileprovision | tr -d '\r\n' | gh secret set IOS_PROVISIONING_PROFILE_BASE64
base64 < api-key.p8 | tr -d '\r\n' | gh secret set APPSTORE_API_KEY_P8_BASE64
```

鍵ファイルと Base64 化した値はリポジトリ外で管理する。

## GitHub Actions Variables

| 名前 | 設定値 |
| --- | --- |
| `ANDROID_ADMOB_APP_ID` | Android の本番 AdMob アプリ ID |
| `ANDROID_ADMOB_BANNER_ID` | Android の本番バナー広告ユニット ID |
| `IOS_ADMOB_APP_ID` | iOS の本番 AdMob アプリ ID |
| `IOS_ADMOB_BANNER_ID` | iOS の本番バナー広告ユニット ID |
| `PRIVACY_POLICY_URL` | 両ストアに登録する公開プライバシーポリシーの HTTPS URL |

未設定の値や Google のサンプル ID があれば候補ビルドを開始しない。署名済み候補では本番広告配信、公開ポリシー URL とストア登録 URL の一致、全課金商品の ID・表示価格・購入可否を照合する。

## 実行手順と点検内容

1. ワークフローを既定ブランチ `develop` に追加し、配布対象の変更とともに `main` に取り込む。Actions の `release-candidate` で **Run workflow** を選び、ブランチに `main` を指定する（D-020）。
2. `build_name` に `1.0.0` のような 3 要素のバージョン番号、`build_number` に正の整数を指定する。ストアへアップロードする場合は、既存のビルド番号を確認して採番する。
3. `upload_testflight` は既定でオフ。オンにすると IPA 保存後に `xcrun altool --upload-app` で App Store Connect にアップロードする。処理状況は App Store Connect の TestFlight で確認する。
4. 実行結果の Artifacts から `android-release-candidate` と `ios-release-candidate` を取得する。必要な Secrets が不足した OS は、未登録の名前を notice に出して正常終了し、artifact を作成しない。

- Android は `jarsigner` で AAB の署名と upload 証明書を照合し、Android debug 鍵を拒否する。AAB と証明書の SHA-256 をログとジョブサマリに記録する。既存の配布物監査で容量、64 bit ABI、debug 用ライブラリ、ライセンスを確認する。
- iOS は一時キーチェーンの Apple Distribution 証明書とプロファイルで署名し、App Store Connect 配布用の IPA を書き出す。アーカイブのコード署名と IPA の同梱ライセンスを確認する。
- 両ジョブは終了時に一時鍵ファイルを削除する。iOS ではキーチェーンとインストールしたプロファイルも削除する。

Apple 側の事前準備とアップロード要件は公式手順を参照。[配布用プロビジョニングプロファイル](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile)、[ビルドのアップロード](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds)

- 配布候補の AAB・IPA について、アプリ自身のファイル（マニフェストまたは Info.plist と、コンパイル済みの Dart コード）に Google のサンプル広告 ID が残っていないこと、本番のアプリ ID が入っていることを `tool/ci/check_production_ads.py` で確認する。リリースビルドではサンプル ID をコンパイル時に空にし、本番 ID がなければバナーを要求しない。
