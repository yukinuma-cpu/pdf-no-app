# iOS の広告削除の返金確認（#99）

## CI

- `flutter.yml` の `ios` ジョブは、iOS 17 以降の iPhone シミュレータで既存の保存復旧テストと `StoreKitRefundTests` を同じ `xcodebuild test` で実行する。購入・返金それぞれの反映待ちは約 10 秒までとする。
- `RunnerTests/StoreKitRefund.storekit` は XCTest 専用。広告削除 `remove_ads`（非消費型）と iOS の応援（小）`tip_small`（消費型）を含む。価格は仮値で、App Store Connect の本番設定とは独立している。
- XCTest は `SKTestSession` で広告削除を購入・返金し、起動時と復帰時に共通の StoreKit 2 照会で、有効な権利から検証済みの取り消しに変わることを確認する。取引情報が空の場合は、取り消しを返さないことを確認する。
- `analyze-test` の `purchase_controller_test.dart` は起動時の照会と復帰時に使う再照会をテストする。返金後に保存済みの権利が解除され、取引情報が空の場合や検証失敗・通信エラーを模擬した場合は維持されることを確認する。
- 日付、コミット、各テストの成否と所要時間は Actions の実行に残る。失敗時も `ios-native-test-results` に生成済みの `ios-native.xcresult` と `xctest.log` を保存する。シミュレータの機種・OS は XCTest のログで確認する。

## REAL_DEVICE

- 実機に Sandbox 対応の開発ビルドを入れ、Xcode の Run 設定の StoreKit Configuration を `None` にする。Sandbox Apple Account で広告削除を購入し、ホームから広告枠と余白が消えることを確認する。[Apple の Sandbox テスト手順](https://developer.apple.com/documentation/storekit/testing-in-app-purchases-with-sandbox)
- 返金前に機内モードにし、Wi-Fi も切る。アプリを再起動し、さらにバックグラウンドから復帰して、広告削除の権利と広告枠が非表示の状態が維持されることを確認する。
- オンラインに戻し、Sandbox の返金リクエストを送って承認させる。本アプリには返金申請 UI がないため、実機検証用ビルドで同じ広告削除取引に対する `Transaction.beginRefundRequest(in:)` を呼び出せる手段を用意する。承認後は確認対象に応じてアプリを最初から起動するか、バックグラウンドから復帰させる。自動照会で広告削除が解除され、広告表示に必要な同意を満たす場合はホームに広告枠が戻ることを確認する。起動時と復帰時は、それぞれ有効な購入を用意して別々に試す。[Apple の返金テスト手順](https://developer.apple.com/documentation/storekit/testing-refund-requests)
- #99 に、実施日、コミットまたはビルド番号、端末と iOS バージョン、Sandbox での操作、期待結果、実際の結果、返金承認から反映までの時間を記録する。起動・復帰・オフラインをそれぞれ「成功／失敗／未実施」で記録し、アカウント情報は記載しない。
