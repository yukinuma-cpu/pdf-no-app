# 受入テスト（M1 / M2）

## 実行と判定

M1 は [Flutter CI](../.github/workflows/flutter.yml) の **Android phone、Android tablet、iPhone、iPad の4構成すべて**で受入テストが合格した時点で完了とする。表の「4構成」はこの組み合わせを指す。Android は API 34（tablet は Nexus 7 プロファイル）、iOS は GitHub-hosted macOS ランナーで利用可能な iPhone / iPad シミュレータを使う。追加後の4構成の結果は CI で確認する。

スクリーンショットは `android-screenshots-phone`、`android-screenshots-tablet`、`ios-screenshots-iPhone`、`ios-screenshots-iPad` に保存する。撮影はベストエフォートで、画像は UI の目視確認に使う。iOS の再試行ログは端末別の `ios-simulator-logs-*` に残る。

M1 の対象は [ROADMAP](ROADMAP.md) の閲覧・ワークスペース機能と、実装済みのフローティング・復元・ライセンス表示。OS ピッカーや端末固有の確認は [実機チェックリスト](REAL_DEVICE_CHECKLIST.md) で追跡する。「—」は該当する RD 項目なしを示す。

## M1 閲覧コア・差別化 UI

統合テストのファイル名は `app/integration_test/` からの相対パス。

| 機能 | 受入条件 | 自動テスト（ファイル名 / テスト名） | 環境 | 実機 |
|---|---|---|---|---|
| 描画・ページ移動 | 3 ページの PDF が開き、指定ページを表示する。PDFium が白背景に文字を描画する。タブを切り替えても倍率とページ位置を維持する | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | RD-01、RD-02、RD-03、RD-12 |
| 検索 | 指定テキストの一致件数が表示され、該当ページへ移動する | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | — |
| サムネイル | ページプレビューが表示され、選択したページへ移動する | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | — |
| 目次 | PDF に含まれる目次の項目から指定ページへ移動する | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | — |
| テキスト選択・コピー | ビューアの選択・コピー API で PDF テキストをクリップボードへ渡せる | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | — |
| ダーク | ビューアのテーマがダークに変わり、ページ色反転の設定が保存される | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | — |
| 全画面 | 全画面で AppBar が消え、終了操作で復帰する | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | — |
| タブ | 複数タブを切り替え、休眠後にページ・倍率を復元し、閉じた文書のハンドルを解放する | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | RD-01、RD-02 |
| 左右・上下分割 / 同一 PDF の別ページ | 分割方向どおりにペインが並び、1 つの文書を共有しながらページ 1 と 3 を同時に表示する | `viewer_test.dart` / `same PDF shows independent pages in a horizontal split`、`same PDF shows independent pages in a vertical split` | 4構成 | RD-01、RD-02 |
| フローティング | 文書をアプリ内ウィンドウに追加し、最小化・復帰後も元のペイン位置を保つ | `viewer_test.dart` / `same PDF shows independent pages in a horizontal split` | 4構成 | RD-02 |
| 履歴（時系列） | SQLite に保存した閲覧履歴がローカル日付で表示され、閲覧位置も保存される | `history_flow_test.dart` / `SQLite history renders in the timeline and calendar`、`viewer_test.dart` / `workspace renders, searches and navigates a real PDF` | 4構成 | RD-04 |
| 履歴（カレンダー） | 閲覧日の件数を表示し、その日の履歴から文書を開く処理を呼び出す | `history_flow_test.dart` / `SQLite history renders in the timeline and calendar` | 4構成 | RD-04 |
| ホームカスタマイズ | 項目の追加・削除・並べ替えを JSON に保存し、アプリを再構築してもホームの項目と順序を再現する | `home_acceptance_test.dart` / `home customization survives app rebuild`（並べ替えは UI のコールバック経由） | 4構成 | — |
| 一括オープン | 1 回の複数選択で 2 文書を開き、それぞれのタブが表示される | `viewer_test.dart` / `workspace renders, searches and navigates a real PDF`（選択結果を注入） | 4構成 | RD-04 |
| ワークスペース復元 | アプリを再構築し「続きから」でタブと表示ページを復元する。分割・フローティング・フォーカス・倍率を保存できる | `viewer_test.dart` / `restores the saved tabs and page after rebuilding the app`、`app/test/workspace_store_test.dart` / `round trips split, floating state, positions and focus` | 4構成、Widget CI | RD-02、RD-04 |
| ライセンス | ホームからライセンス画面を開き、PDFium と rusqlite が一覧に表示される | `home_acceptance_test.dart` / `license screen lists PDFium and rusqlite` | 4構成 | — |

描画・反転の見た目は画像で確認する。テキスト選択の統合テストは API とクリップボードを検証する。長押し・選択ハンドルの操作と PDF 内リンクのタップ経路は自動化の対象外。時系列から開く操作は `app/test/history_page_test.dart` の `timeline groups by stored local date and opens a document` で確認する。

## M2 ページ編集・安全保存

「済」は対象機能の実装あり、「部分」は記載した範囲に実装あり、「未」は未実装。検証結果は各 CI と実機チェックリストで判定する。`page_editing.rs` は `core/crates/engine_lopdf/tests/`、`storage.rs` は `core/crates/pdfapp_core/src/` にある。

| 機能 | 実装 | 受入条件 | 自動テスト（ファイル名 / テスト名） | 環境 | 実機 |
|---|---|---|---|---|---|
| ページ操作一式 | 部分。回転・削除・並べ替え・白紙挿入・抽出・結合・編集セッション内の Undo/Redo あり。複製・文書分割・トリミング・サイズ変更は未実装 | 選択したページだけが意図した順・向きになり、抽出・結合でもページ内容とリソースを読める。Undo/Redo で編集状態を往復する | `viewer_test.dart` / `organizer saves and reloads a rotated, reordered PDF`、`page_editing.rs` / `rotate_reorder_and_delete_round_trip`、`insert_blank_with_explicit_and_adjacent_sizes`、`extract_and_merge_keep_order_and_isolate_resources`、`app/test/page_history_test.dart` / `undo/redo retains blank identity and branching drops redo` | 4構成（整理・上書き）、Rust CI（構造編集）、Widget CI | RD-13〜15 |
| 白紙 PDF 作成 | 未。既存文書への白紙挿入は実装済み | ホームから白紙 PDF を新規作成し、保存後に開ける | — | 未設定 | RD-13、RD-14 |
| 作業コピー・安全保存・クラッシュ復元 | 部分。別名保存、原本変更検出、上書き、保存ファイルの復旧あり。編集途中の自動保存・操作履歴の復元は未実装 | 原本を保持して編集・別名保存できる。上書き中の中断後に正常なファイルへ復旧し、編集中の作業を再開できる | `simple_test.dart` / `atomic save writes file and recover is clean`、`file_access_test.dart` / `app-local original can be reopened and replaced`、`storage.rs` / `crash_at_every_stage_is_recoverable`、`verify_failure_keeps_original` | 4構成（アプリ内ファイル）、Rust CI | RD-04、RD-05、RD-13 |
| フローティング | 済 | アプリ内のウィンドウを表示・最小化・復帰できる | `viewer_test.dart` / `same PDF shows independent pages in a horizontal split` | 4構成 | RD-02 |
| ワークスペース | 済 | 過去のタブ・ページ位置を復元し、分割・浮動ウィンドウの状態を保存できる | `viewer_test.dart` / `restores the saved tabs and page after rebuilding the app`、`app/test/workspace_store_test.dart` / `round trips split, floating state, positions and focus` | 4構成、Widget CI | RD-02、RD-04 |
| 見開き | 未 | 隣接ページを見開きで表示してページ送りできる | — | 未設定 | — |
| しおり | 未。PDF 内の目次表示は実装済み | アプリ内しおりを登録・再表示し、指定ページへ戻れる | — | 未設定 | RD-04 |
| フォルダ管理 | 未 | フォルダと PDF を一覧し、名前変更・移動・削除を反映できる | — | 未設定 | RD-04 |
| 印刷 | 未 | OS の用紙・ページ設定を適用し、プリンタに出力できる | — | 未設定 | RD-10 |
| P10 故障注入 | 済。Rust の原子的保存経路 | 保存の各段階で中断しても原本または正常な保存結果に復旧する。検証失敗でも原本を維持する | `storage.rs` / `crash_at_every_stage_is_recoverable`、`verify_failure_keeps_original`、`write_error_keeps_original` | Rust CI | RD-05、RD-13 |
| 保存後 PDF 検証 | 部分。ページ構造・内容の再読み込みあり。抽出・結合でのページ間リンク引き継ぎとページラベル再計算、他ビューアでの互換性確認が残る | 保存後に開き直してページ数・順序・向き・テキストを確認し、対象のしおり・リンク・フォーム・注釈も保持する | `viewer_test.dart` / `organizer saves and reloads a rotated, reordered PDF`、`page_editing.rs` / `rotate_reorder_and_delete_round_trip`、`in_place_edits_preserve_document_and_clean_deleted_targets`、`extract_and_merge_keep_order_and_isolate_resources` | 4構成、Rust CI | RD-13〜15 |
