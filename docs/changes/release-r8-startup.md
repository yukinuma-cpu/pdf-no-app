# #207 Android release の起動クラッシュ対策

## PROGRESS

- 報告された例外は `androidx.startup.InitializationProvider` による `WorkDatabase` の初期化失敗。Room がリフレクションで呼ぶ `WorkDatabase_Impl` の引数なしコンストラクタを R8 full mode が削除した可能性が高い。最深部の例外と R8 出力が未確認のため、原因は推定。
- `pubspec.lock` の `google_mobile_ads` 9.2.0 は、プラグインの既定設定で `play-services-ads` 25.5.0 を宣言する。静的推定では `play-services-ads-api` 25.5.0 → `work-runtime` 2.7.0 → `room-runtime` 2.2.5 が候補。アプリ側で宣言する ML Kit のドキュメントスキャナ 16.0.0、日本語テキスト認識 16.0.2 も含めた release の依存解決結果は未確認。 [プラグインの build.gradle](https://github.com/googleads/googleads-mobile-flutter/blob/v9.2.0/packages/google_mobile_ads/android/build.gradle) · [Ads API の POM](https://dl.google.com/dl/android/maven2/com/google/android/gms/play-services-ads-api/25.5.0/play-services-ads-api-25.5.0.pom) · [WorkManager の POM](https://dl.google.com/dl/android/maven2/androidx/work/work-runtime/2.7.0/work-runtime-2.7.0.pom)
- AndroidX Room は新しい R8 full mode に対応するため、`RoomDatabase` 派生クラスの引数なしコンストラクタを明示的に保持する consumer rule を追加した。Room 2.7.0-beta01 のリリースノートには、別件として JVM artifact にもこの種のルールを同梱した修正がある。WorkManager と Room の依存関係は維持し、AndroidX の修正と同じ keep ルールを release の `proguard-rules.pro` で適用する。 [AndroidX の修正（b/347890178）](https://android.googlesource.com/platform/frameworks/support/+/e4765e38e27a3f4d86188b996df97a52403dff46%5E!/) · [Room リリースノート](https://developer.android.com/jetpack/androidx/releases/room#2.7.0-beta01) · [WorkManager リリースノート](https://developer.android.com/jetpack/androidx/releases/work)
- `release-audit` の Android ジョブが x86_64 の release split APK をアップロードする。後続ジョブが KVM を有効にした API 34 の x86_64 エミュレータに同じ APK をインストールし、Manifest の `jp.pdfnoapp.app/.MainActivity` を起動する。15 秒後に PID と起動後の crash バッファを確認し、起動失敗、プロセス終了、または `FATAL EXCEPTION` を検出した場合はログをエラー注釈に出して失敗させる。既存の配布物監査と D-019 の 64 bit 限定を維持する。

## REAL_DEVICE

- ARM64 実機で R8 を通した release と、報告に使った benchmark ビルドのコールドスタートを確認する。
