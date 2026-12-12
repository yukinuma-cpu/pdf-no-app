# Firebase Test Lab の実機性能計測

対象は [Issue #174](https://github.com/yukinuma-cpu/pdf-no-app/issues/174)。
目標は [REQUIREMENTS §4](../REQUIREMENTS.md#4-非機能要件初期目標値pocで検証し確定する) の暫定値を参照する。

## 計測項目と目標

| 結果のキー | 計測区間・条件 | 暫定目標 | 適用範囲・空欄の理由 |
| --- | --- | --- | --- |
| `startup_to_home_ms` | Dart の製品版 `main()` 呼び出し直前から、ホームの「PDFを開く」ボタンが表示されて有効になるまで | | ホーム単体の目標値は未定。OS のプロセス起動とテストランナーの初期化は計測区間外。 |
| `open_to_first_page_ms` | 共有受信チャネルに合成 PDF の URI を渡してから、ビューアの合成済みレイヤーに 1 ページ目の識別色が現れるまで | | PDF を開いてからの単独目標は未定。要件の 1.0 秒は中位端末での起動から一般的な 100 ページ PDF の初回表示まで。今回の区間・文書とは条件が異なる。 |
| `scroll_avg_ms` / `scroll_p90_ms` / `scroll_p99_ms` / `scroll_jank_fraction` | ビューアで 800 ms の上方向ドラッグを 5 回連続し、最後のドラッグ後の描画も含めて収集 | | 連続スクロールの数値目標は未定。要件の近傍 1 フレーム・未キャッシュ 200 ms はページ送りの目標。 |
| `ten_tabs_rss_bytes` | 異なるファイルとして開いた 10 タブを確認し、アクティブなタブの描画後に 2 秒待った時点でのプロセス RSS | 600 MB 未満 | 低位 Android 3 GB RAM 端末向け。他の端末クラスの数値上限は未定。 |

300 ページの PDF を端末内で生成する。全ページにテキストとベクター図形を配置し、1 ページ目から 1 ページおきに合成 RGB 画像を配置する。
タブ計測では同じ内容のファイルを別 URI で開く。生成・複製は起動と初回描画の計時区間外で行う。
共有受信イベントはテストから送信し、ファイルを開く処理、ビューアの描画、タブ管理には実アプリの経路を使う。
初回描画の時刻は、16 ms 待機を挟んだフレーム確認で識別色を検出したサンプルの時刻。サンプル画像の読み戻し完了時間は加算しない。

## 実行手順

1. Firebase Test Lab の Spark 実機枠に空きがあることを確認する。
2. GitHub Actions の `firebase-test-lab` を手動実行し、対象ブランチで `performance` を有効にする。
3. `platform: both` で Android スマホ・タブレットと iPhone の計 3 台を実行する。枠に合わせて `android` または `ios` も選べる。性能計測時の Android は実機の instrumentation、iOS は性能用エントリを使う。

性能計測は既定で無効。Android は既存の debug instrumentation ビルド、iOS は `watchPerformance` に必要な Dart VM サービスを利用できる Profile ビルドで測る。受入テストの iOS は Release ビルドを使う。

## 結果の読み方

- Actions の実行サマリーか、`testlab-PHONE-log`、`testlab-TABLET-log`、`testlab-ios-PHONE-log` の各アーティファクト内の `perf.json` を開く。端末モデルと OS は同じジョブのサマリーで確認する。
- Dart 側の集計は `binding.reportData['pdf_perf']` に入り、Flutter のフレーム集計は `scroll_flutter` に入る。Test Lab の端末ログでは `PDF_PERF` で検索すると `pdf_perf` と同じ JSON が見つかる。
- フレーム時間は `FrameTiming.totalSpan`（vsync 開始から raster 完了まで）のミリ秒。p90 と p99 は昇順サンプルの nearest-rank。jank の割合は固定 60 Hz 相当の予算（約 16.67 ms）を超えた件数を `scroll_frames` で割った 0〜1 の値。
- RSS はバイト単位。600 MB の比較には 600,000,000 バイトを使う。端末、OS、`build_mode` が同じ実行同士で比較し、計測条件を PR の結果記録に添える。
- Android の debug 値にはテストランナーやデバッグ実行の負荷が含まれる。要件の対象条件を満たさない実行は参考値として記録する。

## REAL_DEVICE

- Android スマホ・タブレットと iPhone で計測を実行し、各端末の結果と適用できる目標との比較を記録する。
- メモリ圧迫時の OS による終了、休眠タブの解放・復帰、発熱・電池消費は引き続き手動で確認する。
- Android の性能計測は profile ビルド（AOT）で行う。debug ビルド（JIT）の値は性能の判断に使わない。testlab/perf-* ブランチへの push でも起動できる（workflow_dispatch は main に入るまで使えないため）。

## Test Lab の無料枠

Spark プランでは、実機の 1 日の実行枠に上限がある。2026-12-13 に起動計測を 2 回続けて実行したところ、2 回目の phone が `TEST_QUOTA_EXCEEDED` で検証段階に失敗した。テストの失敗ではない。

- 実機の計測は 1 日 1 回（phone・tablet 各 1 台）を目安にする
- 枠の超過で失敗したときは、翌日に再実行する。課金を有効にして回避はしない（追加費用なし）
