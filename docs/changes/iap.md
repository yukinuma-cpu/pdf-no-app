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

## 返金・取り消しの反映（2026-12-12 オーナー指示で R1 に含める）
- Android: 起動時に購入照会（Play Billing、サインイン不要）。照会が成功して広告削除が無ければ権利を外す。照会の失敗・ストア未接続では外さない。
- iOS: StoreKit 2 の現在の権利（`Transaction.currentEntitlements`）と取引履歴（`Transaction.all` の `revocationDate`）を、起動時・アプリ復帰時・広告削除の購入更新を受けたとき・「購入を復元」の後に照会する（`pdfnoapp/entitlements`、`AppDelegate.swift`）。どれも端末のキャッシュを読むだけで Apple ID のサインインを求めない（`AppStore.sync()` は使わない）。
- 権利を外すのは、検証済みの取引に取り消しが記録され、有効な権利も未検証の取引も無いときだけ。オフライン・通信エラー・検証失敗・「まだ見つからない」は「不明」として何もしない。
- 照会は多重実行しない（実行中の照会を共有）。
- 商品種別: 広告削除は非消耗型（`buyNonConsumable`、StoreKit Configuration で NonConsumable）、応援は繰り返し購入できる消耗型（`buyConsumable(autoConsume: true)`、Consumable）。

## REAL_DEVICE（返金）
- Xcode の StoreKit Configuration で広告削除を購入し、Debug > StoreKit > Manage Transactions で返金（Refund Purchases）→ アプリを前面に戻すと広告が戻り「取り消された」旨が出る。機内モードでは権利が維持される。
- Sandbox: 購入後に Sandbox の返金テスト（App Store Connect の Sandbox テスター設定または Apple のテスト手順）で取り消し、起動時・復帰時に反映されることを確認する。
- Android: License testing で購入し、Play Console から返金・取り消し → 再起動で広告が戻る。オフラインでは維持。

## Android の支払い待ち（PENDING）（#91 のレビュー指摘）
- Play の購入照会は支払い待ちの購入も「restored」で返すため、`purchaseState == pending` のものは保留扱いにし、権利を与えず acknowledge もしない。
- 支払い済みなのに消費されていない応援（再起動後に支払いが完了した、消費に失敗した）は、照会で届いたときにお礼を一度だけ表示して消費する。消費に失敗したら次の照会で再試行する。これで同じ応援を再び購入できる。
- iOS（StoreKit）の応援は消費の対象外（従来どおり）。
