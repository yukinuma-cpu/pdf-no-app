# #245 アプリアイコンとストア用グラフィック

オーナーが採用したデザイン（白背景に濃紺の P・D・F を左上から右下へ配置）を、正式なアプリアイコンとして各 OS に組み込んだ。元画像は [`docs/store/assets/app-icon-source.png`](../store/assets/app-icon-source.png)。

## 作り方

元画像の外側にある黒い枠は使わず、文字の部分だけを取り出した。文字の濃淡から透明度のマスクを作り、濃紺（`#0D1725`）で塗り直してから、各サイズに縮小している。配置と比率は元のデザインのまま変えていない。

| 対象 | ファイル | 内容 |
|---|---|---|
| iOS | `AppIcon.appiconset/Icon-App-*.png`（15 サイズ） | 白の全面背景。文字の幅は一辺の 74%。透過なし |
| Android 8.0 以降 | `mipmap-anydpi-v26/ic_launcher.xml` と `ic_launcher_foreground` / `ic_launcher_monochrome` | アダプティブアイコン。背景は白（`@color/ic_launcher_background`）。円形マスクでも欠けないよう、文字を 108dp キャンバスの 45% に収めた。テーマアイコン用のモノクロ版も入れた |
| Android 7.1 以前 | `mipmap-*/ic_launcher.png` | 角丸の白いタイル |
| Google Play | `docs/store/assets/play-icon-512.png` | 512 × 512。透過なし |
| Google Play | `docs/store/assets/feature-graphic-ja.png`、`feature-graphic-en.png` | 1024 × 500 のフィーチャーグラフィック（日本語版と英語版） |

## 残る作業

- CI のビルド成果物と実機で、ホーム画面・設定画面・通知でのアイコン表示を確認する
- Play Console にアイコン 512 とフィーチャーグラフィックを登録する（オーナーの最終確認後）
