## ARCHITECTURE

「購入と権利確認」に追記。応援課金は iOS（App Store）で `tip_small`、`tip_medium`、`tip_large`、Android（Google Play）で `support_small`、`support_medium`、`support_large` を使う。いずれも繰り返し購入できる消費型。広告削除は両ストアで `remove_ads` を使う復元可能な非消費型。関連 Issue は #134。

iOS の広告削除は StoreKit が所有を検証できた場合に有効化する。確認結果が不明でも既存の権利は維持する。購入が承認待ちになると、その商品だけを無効にして他の商品を購入できる。JPN の StoreKit テスト価格は広告削除と小が各 100 円、中が 300 円、大が 1,000 円。

## REAL_DEVICE

- iOS の Sandbox で応援の 3 商品と価格が表示され、同じ商品を繰り返し購入できることを確認する。
