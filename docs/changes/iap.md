## FEATURES
広告削除と応援課金を追加。広告削除は非消費型でローカル保存し、応援（チップ）は消費型・特典なしで複数回購入可能。

## REAL_DEVICE
- Apple Sandbox（Sandbox tester）で、広告削除の購入・アプリ再起動後の維持・購入復元を確認する。Xcode の Scheme > Edit Scheme > Run > Options で `app/ios/StoreKitConfiguration.storekit` を選び、StoreKit Configuration によるローカル購入も確認する。
- Google Play License testing にテスターの Google アカウントを登録し、内部テストトラックからインストールする。テスト用カードで通常購入・承認待ち（保留）・キャンセル・支払いエラーを確認する。
- 応援（チップ）の消費後に同じ商品を再購入できること、重複通知・アプリ再起動直後の再配信でもお礼と完了処理が一度だけであることを確認する。
- Play Console / App Store Connect の Sandbox で広告削除の取り消し・返金後、オンライン復元で権利が外れること、オフライン時はローカルの権利が維持されることを確認する。
- 未登録商品・ストア未接続・オフラインでは価格が表示されず購入操作が無効になることを確認する。

## OSS
- Flutter 公式 `in_app_purchase` 3.3.2（BSD-3-Clause）を課金プラットフォームのアダプターとして追加。Dart/Flutter パッケージのライセンスは Flutter `LicenseRegistry` が pub パッケージから収集し、`showLicensePage` で表示される。`tool/gen_third_party_licenses.py` は Dart パッケージを対象外とする既存仕様のため変更不要。
- StoreKit Configuration は Xcode のローカル Sandbox テスト専用のプレースホルダ商品を定義。本番商品 ID と価格ではない。

## 補足（レビューで変更）
- 起動時の自動照会と「照会で見つからなければ権利を外す」（返金の反映）は Android のみ。iOS の StoreKit の復元は Apple ID のパスワードを求めることがあり、結果が呼び出し完了後に届くこともあるため、iOS では復元を利用者の操作時だけ行い、権利は外さない。iOS で返金を反映するには StoreKit 2 の現在の権利照会が必要で、公開後の改善候補とする。
