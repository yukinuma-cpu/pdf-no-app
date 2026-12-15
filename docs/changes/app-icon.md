# #245 アプリアイコンとストア用グラフィック

オーナーが作成したデザイン（白背景に黒の P・D・F を左上から右下へ配置）を、正式なアプリアイコンとして各 OS に組み込んだ。元画像は [`docs/store/assets/app-icon-source.png`](../store/assets/app-icon-source.png)（2000 × 2000）。以前のデザインはこの元画像に置き換え、旧アイコン由来のファイルは残していない。

## 作り方

iOS と Google Play 用は、元画像の構図をそのまま縮小した。Android のアダプティブアイコンとモノクロ版は、元画像の文字の濃淡から透明度のマスクを作り、黒で塗って各サイズに縮小している。文字の色・配置・比率は元のデザインのまま変えていない。

| 対象 | ファイル | 内容 |
|---|---|---|
| iOS | `AppIcon.appiconset/Icon-App-*.png`（15 サイズ） | 元画像の縮小。白背景。透過なし |
| Android 8.0 以降 | `mipmap-anydpi-v26/ic_launcher.xml` と `ic_launcher_foreground` / `ic_launcher_monochrome` | アダプティブアイコン。背景は白（`@color/ic_launcher_background`）。円形マスクでも欠けないよう、文字を 108dp キャンバスの 45% に収めた。テーマアイコン用のモノクロ版も入れた |
| Android 7.1 以前 | `mipmap-*/ic_launcher.png` | 角丸の白いタイル |
| Google Play | `docs/store/assets/play-icon-512.png` | 512 × 512。透過なし |
| Google Play | `docs/store/assets/feature-graphic-ja.png`、`feature-graphic-en.png` | 1024 × 500 のフィーチャーグラフィック（日本語版と英語版）。左上のブランドマークは新しいアイコン |

## 残る作業

- CI のビルド成果物と実機で、ホーム画面・設定画面・通知でのアイコン表示を確認する
