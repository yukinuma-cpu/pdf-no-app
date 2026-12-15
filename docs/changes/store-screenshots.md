# #106 日本語ストア掲載文と撮影

[掲載文案](../store/listing-ja.md) を D-015 の R1 範囲と照合した。[照合結果](../reviews/2026-12-13-listing-check.md) に実装と関連テスト、候補ビルドの確認事項を記録した。

## 実行方法

GitHub Actions の **flutter-app** で **Run workflow** を開き、対象ブランチを選択して **store_screenshots** を有効にする。GitHub CLI では `gh workflow run flutter.yml --ref <branch> -f store_screenshots=true`。入力付きの定義が対象ブランチから参照できる状態で実行する。

iOS・Android の各端末で `integration_test/store_screenshots_test.dart` を `--dart-define=SCREENSHOT_LOCALE=ja` と `en` で順に実行する。起動済みの端末とビルド中間物を再利用し、言語指定を変えて差分ビルドする。アプリキャッシュの `m1-screenshots/ja/` と `m1-screenshots/en/` に保存し、CI で言語ごとに 6 枚のファイル名とサイズを照合して RGB PNG に変換する。成果物名には端末名と言語を付ける（例 `store-ios-screenshots-iPhone-ja`、`store-android-screenshots-tablet-en`）。通常の PR・push と入力なしの手動実行では既存の統合テストを実行する。

## 撮影サイズ

4 構成を縦画面にそろえ、2 枚目の左右分割も同じ向きで撮る。

| 対象 | 撮影機種・設定 | 幅 × 高さ |
|---|---|---:|
| App Store iPhone 6.9 インチ | iPhone 16 Pro Max / 17 Pro Max | 1320 × 2868 |
| App Store iPad 13 インチ | iPad Pro 13-inch (M4 / M5) | 2064 × 2752 |
| Google Play スマートフォン | API 34 Google APIs x86_64、画面サイズ指定、420 dpi | 1080 × 1920 |
| Google Play タブレット | API 34 Google APIs x86_64、Nexus 7 プロファイルを大画面に設定、240 dpi | 1440 × 2560 |

Play は 2 構成とも縦 9:16 で、スマートフォンの各辺 320〜3840 px とタブレット向けの最小辺 1080 px を満たす。[Apple のサイズ表](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications)・[Google Play の画像要件](https://support.google.com/googleplay/android-developer/answer/9866151)

## 撮れる画像

| PNG | 内容 |
|---|---|
| `01-home` | 最近のファイル、ライブラリ、複数選択で開くボタン、「続きから」 |
| `02-split` | 棒グラフのある観察記録と日程表のある調査計画を左右で比較 |
| `03-floating` | 左右分割の上に観察ルート図を表示するフローティングウィンドウ 1 枚。タブレットでは画面幅の約 43% |
| `04-history` | 日付を選択したカレンダーと日別履歴、検索・お気に入り・タイムラインへの切り替え |
| `05-organizer` | 8 ページのサムネイルから 2 ページを選択したページ整理画面 |
| `06-annotations` | ダークテーマのツールバーを表示し、付箋・ハイライト・手書き・テキスト注釈がある 1 ページを拡大 |
| `07-purchase` | App Store のアプリ内課金審査用。未購入の広告削除と 3 種類の応援を、テスト用の日英価格で表示 |

`07-purchase.png` も同じ言語別フォルダに保存する。現行 CI のファイル名検証は各言語 6 枚を要求するため、7 枚の成果物を取得するには検証の更新が必要。

日英それぞれの見出し・本文・棒グラフを PDF 化し、付箋なども同じ言語で追加する。ホームと履歴に合成文書の閲覧履歴とお気に入りを表示し、履歴では 6 月 15 日を選んで月見出しを表示する。選択元はこの合成 PDF のみに固定する。課金ゲートウェイの fake とテスト用の購入状態で広告削除済みにし、広告リクエストが発生しないことを確認する。成果物はアプリ画面の PNG で、掲載用のキャッチコピーは画像に焼き込まない。

## 残る作業

- 手動 CI を実行して 4 構成・2 言語の 48 枚を取得し、文字、注釈、表示範囲、デバッグ表示の有無を確認する。App Store と Play Console の掲載欄への適合は画像取得後に確認する。
- 配布候補を実機で確認し、広告・課金の本番設定と候補ビルドの挙動を掲載文に反映する（#104、#108、#134、#141）。
- オーナーが掲載文・画像を承認し、ストアへのアップロードと審査提出を行う（#142）。
