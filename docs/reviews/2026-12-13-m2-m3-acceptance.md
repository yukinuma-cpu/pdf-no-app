# M2・M3 完了判定の下書き

2026-12-13、[Issue #109](https://github.com/yukinuma-cpu/pdf-no-app/issues/109)。調査対象は worktree の `d71d676` と、以下に示す各 CI 実行時点のコード。最終判定は Claude が行う。[ROADMAP](../ROADMAP.md) の各条件と機能について、「部分」は一部の動作に確認結果があり、「未確認」は該当する結果を確認できていないことを示す。公開後の範囲は [D-015](../DECISIONS.md) と [RELEASE_READINESS](../RELEASE_READINESS.md) に従う。

## 確認した CI と実機結果

- [Rust run 49020636717](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/49020636717)（develop `ebed9df`）は成功。3 OS の `test` ログで P10 の 2 テストと 1 万点 Ink の往復が `ok`、Ubuntu の `core-perf` で 1 万点 Ink の保存性能テストが `ok`。
- [Flutter run 49038533521](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/49038533521)（develop `d71d676`）は `analyze-test`、Android/iOS のビルド・ネイティブテスト、Android phone/tablet・iPhone/iPad の統合ジョブが成功。Android はエミュレータ、iOS はシミュレータ。Android phone にはオフライン統合テストも含む。
- [互換 CI run 49002682005](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/49002682005)（develop `f44a51f`）は `compatibility` の注釈・フォーム・オーバーレイ・パスワード保護の検証ステップが成功。PR のチェックでも [#89](https://github.com/yukinuma-cpu/pdf-no-app/pull/89) の互換 CI、[#157](https://github.com/yukinuma-cpu/pdf-no-app/pull/157) の Flutter CI、[#168](https://github.com/yukinuma-cpu/pdf-no-app/pull/168) の Rust 3 OS・Flutter CI、[#171](https://github.com/yukinuma-cpu/pdf-no-app/pull/171) の Flutter CI と clean-build が成功。
- [Test Lab run 48604186789](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48604186789)（`40bd97f`）の Android スマホ・タブレット、iPhone の実機ジョブはすべて成功。注釈 4 種のアプリ内保存・再オープンを確認した記録がある。iOS の [run 48364812243](https://github.com/yukinuma-cpu/pdf-no-app/actions/runs/48364812243) での原子的保存の成功は [Test Lab の記録](../FIREBASE_TEST_LAB.md#実行記録) による。候補ビルドでの手動確認は [実機チェックリスト](../REAL_DEVICE_CHECKLIST.md) を参照。

## M2 ページ編集・安全保存

| 条件・機能 | 根拠 | 判定 | 残り |
| --- | --- | --- | --- |
| P10 故障注入テスト合格 | `storage.rs` の `crash_at_every_stage_is_recoverable`、`recovery.rs` の `p10_recovers_1000_random_save_interruptions` が Rust 3 OS で成功。中断点は下記 | 部分 | デスクトップでプロセスを実際に強制終了した試験の実行記録、RD-04/05/13 の端末・プロバイダでの結果 |
| 保存後 PDF 検証合格 | `viewer_test.dart` の `organizer saves and reloads a rotated, reordered PDF`、Rust 構造検証と経路別テストは下記 | 部分 | RD-13〜15。結合結果の実アプリ経路での PDFium 再オープン／描画の証跡 |
| ページ操作一式 | `page_editing.rs` の `rotate_reorder_and_delete_round_trip`、`insert_blank_with_explicit_and_adjacent_sizes`、`extract_and_merge_keep_order_and_isolate_resources`、`split_preserves_existing_outputs_and_validates_every_part`。ページ整理の UI と履歴は `page_organizer_test.dart`、`page_history_test.dart` | 部分 | RD-13〜15、RD-39/41。端末での抽出・分割・結合の出力と中止時の保護 |
| 白紙 PDF | `blank_pdf_dialog_test.dart` のカスタム横向きの作成呼び出し、`page_editing.rs` の `blank_document_has_requested_dimensions_and_count`。作成フローは PDFium で出力のページ数を照合 | 部分 | RD-28 |
| 作業コピー・安全保存・クラッシュ復元 | `simple_test.dart` の `atomic save writes file and recover is clean`、`file_access_test.dart` の `app-local original can be reopened and replaced`、`edit_autosave_test.dart` の `debounces edits and flushes background generations in order`、`edit_recovery_panel_test.dart` | 部分 | RD-04/05/13、起動時の作業コピー復元は RD-38 |
| フローティング | `viewer_test.dart` の `same PDF shows independent pages in a horizontal split` で最小化・復帰と表示位置を確認。[ACCEPTANCE](../ACCEPTANCE.md) | 部分 | RD-02 の実メモリ制約下 |
| ワークスペース | `viewer_test.dart` の `restores the saved tabs and page after rebuilding the app`、`workspace_store_test.dart` の `round trips split, floating state, positions and focus` | 部分 | RD-02/04 のプロセス終了・外部文書の再オープン |
| 見開き | `page_layout_test.dart` のページの組み合わせと `right binding preserves page order and mixed-size geometry`、`reading_direction.rs` の PDF 綴じ方向のテスト | 部分 | RD-42 の表示設定と端末上の見開き表示 |
| しおり | `reader_bookmark_test.dart` の `adds a named bookmark for the current document and page`、`bookmarks_page_test.dart` の `all bookmarks are ordered and open the selected page` | 部分 | 端末での永続化後の再オープンと指定ページへの移動の結果 |
| フォルダ管理 | `library_page_test.dart` の `renames, duplicates, moves and deletes via individual menus`、`library_store_test.dart` の `renamed and moved PDFs reopen from history and workspace` | 部分 | RD-16/40/41 |
| 印刷 | `print_validator_test.dart` の `blocks invalid PDFs before invoking adapter`、`print_toolbar_test.dart` のメニュー・処理状態テスト | 部分 | RD-10 の OS 印刷ダイアログ、用紙設定と実プリンタ |

### P10 の中断点と実行範囲

- [storage.rs](../../core/crates/pdfapp_core/src/storage.rs) の `CrashAt` は、一時ファイル書き込み、同期、検証、原本バックアップ、原本置換、バックアップ削除の直前を指定する。既存原本あり・新規保存を試し、置換前は旧版、置換後の整理前は新版が残ること、新規の未確定保存は出力なしまたは完全な新版であること、復旧後に一時物が残らないことを確認する。`verify_failure_keeps_original`、`write_error_keeps_original`、`recover_restores_backup_when_target_missing` も同じ通常テスト群にある。
- [recovery.rs](../../core/crates/pdfapp_core/src/recovery.rs) は現行のジャーナル保存を対象に、部分書き込み、同期前後、`prepared` 前後、置換前、rename 直後、置換後、`complete` 前後の 10 点を扱う。保存先なし・原本あり・前回保存済みの 3 状態を固定シードで組み合わせて 1,000 回試す。復旧前に不完全な版が保存先に出ないこと、`complete` 前は直前の確定状態、後は新版に戻ること、復旧を再度呼んでも結果が変わらないことを照合する。[rust.yml](../../.github/workflows/rust.yml) の `test` が `cargo test --locked` で実行し、上記 run の Linux・macOS・Windows のログで成功を確認した。
- この 1,000 回はフックがエラーを返してディスク状態を模擬した結果。[POC_PLAN の P10](../POC_PLAN.md#p10-安全な保存クラッシュ復元) にある実プロセスの強制終了の実績は未確認。Flutter CI は Android の `WriteBackRecoveryTest` と iOS の `WriteBackRecoveryTests` で復旧判断・置換失敗処理を確認する。Android SAF の切り詰め直後・転送途中・close 前後・復元途中や、iOS File Provider の置換中断後の挙動は RD-04/05 に残る。

### 保存後に再読込する経路

[page_edit_files.dart](../../app/lib/editor/page_edit_files.dart) の `validateSavedPdf` は pdfrx/PDFium で候補を開き、期待ページ数を照合する。共通検証の範囲は再オープンとページ数。描画や内容の照合は下記の個別テストで確認する。原本への書き戻しでは `writeBackVerifiedPdf` が候補を検証してからネイティブ処理に渡し、ネイティブ側は原本の変更検知と書き戻したデータの照合を行う。[ARCHITECTURE §5](../ARCHITECTURE.md#5-ファイル安全性)

| 経路 | 再読込・検証箇所 | テストと残り |
| --- | --- | --- |
| ページ整理の上書き・別名保存・抽出・分割 | `LopdfEditor::save` は一時出力を再パースしてページ木・内部参照・ページ数を検証。`page_edit_flow.dart` は上書き候補、別名、抽出、分割の各候補を PDFium で開いてから反映 | Rust の `rotate_reorder_and_delete_round_trip`、`semantic_validation_blocks_save_before_replacing_original`、`split_preserves_existing_outputs_and_validates_every_part` と Flutter の `organizer saves and reloads a rotated, reordered PDF` あり。最終保存先での再オープンと出力確認は RD-13/14/41 |
| 結合 | `page_edit_flow.dart` の `createPdf → mergePdfs` は `editor_api.rs` 経由で `LopdfEditor::save` の構造・ページ数検証を使う。このコールバックに保存時の PDFium 検証呼び出しは見当たらない | Rust の `extract_and_merge_keep_order_and_isolate_resources` と `navigation_and_labels.rs` の再パースあり。結合フローの描画までを照合する統合テストは未確認。RD-15 |
| 白紙 PDF | `blank_pdf_dialog.dart` で生成後に PDFium でページ数照合 | Rust の寸法・ページ数テストと Widget の作成呼び出しテストあり。ホームからライブラリ保存・タブで再表示する手順は RD-28 |
| 注釈 | `annotation_flow.dart` で候補保存後、別名は `requireValidSavedPdf`、上書きは `writeBackVerifiedPdf` | `annotation_save_test.dart` の `four annotation types survive save and reopen` は付箋・Ink・FreeText・ハイライトの件数・種別・本文とページ数を照合し、先頭ページを描画。Test Lab でも実行済み。実 UI・外部ビューア・上書きは RD-17/18/32/33 |
| フォーム | `form_flow.dart` で `editing.save` 後に別名・上書きの両経路で PDFium によるページ数照合 | `forms_test.dart` の `AcroForm input survives saving and reopening`、Rust の `save_preserves_preexisting_dangling_references_and_validated_bytes`、互換 CI の `Verify forms` あり。外部ビューアで各欄へのフォーカスと表示を確認する RD-19 |
| 基本 OCR の検索可能 PDF（関連経路） | `ocr_api.rs` が `LopdfEditor::save` で新規出力を構造検証し、`ocr_save_flow.dart` が PDFium で元と同じページ数を照合 | `overlays.rs` の `searchable_text_round_trips_without_changing_original_streams` などが Rust CI で成功。Linux で Poppler の文字抽出もテスト。`ocr_page_test.dart` は保存コールバックへの座標受け渡し・進捗・キャンセル。実認識から保存・再オープン・外部検索までの実機結果は RD-36/37（#112） |

## M3 注釈・手書き

| 条件・機能 | 根拠 | 判定 | 残り |
| --- | --- | --- | --- |
| P05 注釈・フォーム互換性合格 | Rust の `round_trip_all_supported_annotation_kinds`、`adding_annotations_preserves_existing_annots_forms_outlines_and_links`、互換 CI の注釈・フォーム。P05 は各種の AP、主要ビューアでの表示一致、既存注釈の保持を要求 | 部分 | RD-17/18/19/32/33 の結果、外部ビューア間の表示一致 |
| P06 手書き性能合格 | `annotations.rs` の `huge_ink_10000_points_round_trips` が 3 OS で成功。Ubuntu `core-perf` の `huge_ink_10000_points_saves_within_one_second` は追加＋保存の中央値 1 秒未満を確認 | 部分 | 固定線幅でも残る入力→描画遅延（1〜2 フレーム、120 Hz で 16 ms 目標）、平滑化の確認と 1 万点の再描画時間。対応する計測結果は未確認 |
| 他アプリで注釈が表示される | `annotation-compat` が非 PDFium の複数実装で構造・外観を確認（下記）。Test Lab ではアプリ自身での 4 種の保存・描画 | 部分 | Acrobat・Preview・Chrome の直接確認は未確認。RD-17/18/32/33 |
| 注釈一式 | `round_trip_all_supported_annotation_kinds`、`shapes_and_stamps_round_trip_and_edit_on_rotated_crop_box`、`annotations_page_test.dart` の UI テスト。下線・取り消し線は PR #89、図形・矢印・定型スタンプは PR #157 | 部分 | RD-17/18/32/33。特殊な注釈・独立したコメントは公開後 |
| 手書き（固定線幅） | Test Lab で Ink の保存・再読込。1 万点の保存・往復は P06 行の Rust テスト | 部分 | RD-17 の描画・配置と P06 の実測 |
| 筆圧・パームリジェクション | [RELEASE_READINESS](../RELEASE_READINESS.md#公開後のアップデート) の #117 | R1 対象外（D-015） | 公開後に RD-07 |
| 特殊な注釈・独立コメント・高度な消しゴム | 同公開後一覧の #118/#119 | R1 対象外（D-015） | 各 Issue で追跡 |
| 注釈一覧 | `annotations_page_test.dart` の `deletes a listed annotation and protects unsupported ones`、Test Lab の API 経由の件数・種別・本文照合 | 部分 | RD-17/32/33 の一覧・削除操作 |
| Undo/Redo | `annotations.rs` の `undo_after_save_changes_only_memory_until_next_save`、`annotations_page_test.dart` の `updates store, display, preview, and buttons on undo and redo`、`supports keyboard shortcuts for undo and redo` | 部分 | RD-17 の端末操作と外付けキーボード、RD-32/33 |
| ツールバー／ペンプリセット | `reader_toolbar_customize_test.dart` の `toolbar order and visibility persist through JSON settings`、`pen_presets_settings_test.dart`、`annotations_page_test.dart` の `applies the selected highlight preset to the saved quad` | 部分 | RD-30/31 の再起動後の保持、保存結果 |
| OS マルチウィンドウ | [P12 調査](../research/p12-multiwindow.md) と [FEATURES](../FEATURES.md) に狭幅対応の記録。 `narrow_width_test.dart`、`narrow_width_b_test.dart` が 320 幅で UI を確認 | 部分 | RD-11 の Stage Manager・分割表示・Android フリーフォーム／DeX（#113、R1 推奨） |

### 外部ビューアの自動確認と手動確認

[compat.yml](../../.github/workflows/compat.yml) の `compatibility` は [compat_samples.rs](../../core/crates/annotations/examples/compat_samples.rs) で通常・CropBox 原点ずれ・90° 回転の合成 PDF を生成する。現行の生成コードには Highlight、Underline、StrikeOut、Ink、Text、FreeText、Square、Circle、Line（矢印）に加えて定型 Stamp がある。[COMPAT](../COMPAT.md) 冒頭の 9 種・27 件は初期の検証記録。

[`tool/compat/check.py`](../../tool/compat/check.py) は Poppler のオープン・描画、MuPDF の注釈情報・描画、pdf.js の注釈情報と描画命令を使う。qpdf の構造検査は同じワークフローのフォーム・オーバーレイ・パスワード保護の検証に含まれる。pdf.js では `getAnnotations()` と描画命令を照合し、ピクセル差分は Poppler と MuPDF で確認する。この検証で使うのはコアが作る合成 PDF。アプリの UI で保存した PDF を実際の Acrobat・Preview・Chrome で開いた結果は RD-17（基本 4 種）、RD-18（日本語 FreeText の表示・検索・コピー）、RD-32（下線・取り消し線）、RD-33（図形・矢印・定型スタンプ）で記録する必要がある。

## Claude への判定案と統合前の残り

- **M2 は完了保留を提案。** Rust の模擬中断 1,000 回と主要なアプリ内再読込には成功の根拠がある。P10 の実プロセス強制終了と RD-04/05 の原本保護・復旧、RD-13〜15 の保存先での再オープン・描画結果を揃え、P10 の PoC 基準と照合する。自動保存の復元は搭載機能の受入として RD-38 で追跡する。
- **M3 は完了保留を提案。** P05 の互換 CI と P06 の Ink 保存性能には成功の根拠がある。外部ビューアでの RD-17/18/19/32 と、搭載済み図形等の RD-33 を記録する。P06 は D-015 で延期した入力機能を除き、固定線幅の入力・描画性能の測定結果を揃える。P05 の pdf.js 描画比較について、現状の描画命令照合と別エンジンでのピクセル比較で受入条件を満たすかは Claude の判断事項。
- **develop → main の前に**、#109 の依存である R1 必須の機能 Issue と [#108](https://github.com/yukinuma-cpu/pdf-no-app/issues/108) の関連 RD を候補 SHA と照合し、端末・OS・ビューアと結果を記録する。Claude が受入判定を [PROGRESS](../PROGRESS.md) に記録し、develop → main の PR で対象差分をレビューし、全 CI が緑になってから統合する。[DELEGATION](../DELEGATION.md)・[D-021](../DECISIONS.md)

調査にはリポジトリの読み取り、`gh issue view`・`gh pr view`・`gh run list/view` と既存ログを使用した。ローカルのビルド・テストや新規 CI、実機試験は未実施。
