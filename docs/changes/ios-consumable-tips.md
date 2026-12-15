## ARCHITECTURE

「購入と権利確認」に追記。応援課金は iOS（App Store）で `tip_small`、`tip_medium`、`tip_large`、Android（Google Play）で `support_small`、`support_medium`、`support_large` を使う。いずれも繰り返し購入できる消費型。広告削除は両ストアで `remove_ads` を使う復元可能な非消費型。関連 Issue は #134。

## REAL_DEVICE

- iOS の Sandbox で応援の 3 商品と価格が表示され、同じ商品を繰り返し購入できることを確認する。
