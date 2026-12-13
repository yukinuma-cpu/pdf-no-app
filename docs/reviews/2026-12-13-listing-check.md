# #106 ストア掲載文の照合（2026-12-13、Codex）

作業開始時の HEAD は `d71d676`。[#106](https://github.com/yukinuma-cpu/pdf-no-app/issues/106)、[D-015](../DECISIONS.md)、[FEATURES](../FEATURES.md)、[RELEASE_READINESS](../RELEASE_READINESS.md) と両 OS の実装を照合した。M1〜M3 の主要機能に加え、実装済み M4 以降の機能も D-015 上は原則 R1。掲載案には既存文案で訴求していた機能を中心に残した。基本スキャン・OCR や図形注釈の追加訴求は、搭載機能の受入後に判断する。高度な OCR、筆圧、Office 変換、既存文字の直接編集などの公開後機能は掲載案に含まれていない。

以下のテスト名はソースを確認した関連テスト。`*_test.dart` のうち「統合」は `app/integration_test/`、「単体・ウィジェット」は `app/test/` を指す。この照合では候補ビルドの実行は未実施。掲載案の【要確認】は本番広告と課金設定に関する **1 件**。

## 名前・短い説明・プロモーション

| 記述 | 実装・R1 の根拠 | 統合テスト | 候補ビルドでの確認 |
|---|---|---|---|
| 名称「PDFのアプリ」 | `app/lib/ui/app.dart`、`app/android/app/src/main/AndroidManifest.xml`、`app/ios/Runner/Info.plist` | `home_acceptance_test.dart` はホームを起動 | 登録名と配布版の表示名を照合（#133） |
| 名前候補 2、サブタイトル候補 1・2 | タブ・分割・履歴・ページ整理は R1。無料は D-016。`workspace_view.dart`、`history_page.dart`、`page_organizer.dart` | `viewer_test.dart`、`history_flow_test.dart`、`offline_test.dart` | 両 OS の画面と導線 |
| 名前候補 3 | オフラインでの閲覧とページ整理に具体化。`document_opener.dart`、`page_edit_flow.dart` | `offline_test.dart` | オフライン受入 #104 |
| Play 短文 1 文目、App Store プロモーション 2 文目 | タブ・分割・フローティング・カレンダー。`workspace_view.dart`、`history_page.dart` | `viewer_test.dart`、`history_flow_test.dart` | 両 OS の画面と導線 |
| Play 短文 2 文目、App Store プロモーション 1 文目 | ページ整理・注釈の端末内処理。`page_edit_flow.dart`、`annotation_flow.dart` | `offline_test.dart` は閲覧・ページ編集、`annotation_save_test.dart` は注釈の保存・再読込 | #104、注釈のオフライン UI 操作 |
| App Store プロモーション 3 文目 | ホームだけのバナー。`app.dart` の `HomeAdSlot`、D-017 | `offline_test.dart` は購入済みでバナー領域が消えることを確認 | #134、RD-08/09/34 |

Play 短文から価格・課金への言及を除き、操作を記述した。元の「課金は広告削除のみ」は D-016 の応援課金と食い違う。[Google Play の短い説明の要件](https://support.google.com/googleplay/android-developer/answer/9866151)

## 詳しい説明

実装パスは `app/lib/` からの相対パス。引用した見出し直下の箇条書きも記述単位で照合した。

| 記述 | 実装・R1 の根拠 | 統合テストまたは補助根拠 | 候補ビルドでの確認 |
|---|---|---|---|
| 冒頭 1 文目。Android/iOS のスマートフォン・タブレット | `ui/app.dart`、`app/android/`、`app/ios/` | `flutter.yml` の両 OS・2 画面構成 | 署名済み候補の実機起動 |
| 冒頭 2 文目。PDF 閲覧・ページ整理・注釈をオフラインで | `documents/document_opener.dart`、`editor/page_edit_flow.dart`、`annotations/annotation_flow.dart`、D-004 | `offline_test.dart`、`annotation_save_test.dart` | #104、注釈のオフライン UI 操作 |
| 料金 1。機能は無料 | D-016。`ui/app.dart`、`ui/workspace_view.dart` の利用導線、`purchase/purchase_controller.dart` の広告削除権利 | `offline_test.dart` は購入前後に閲覧・編集を確認 | 配布設定と照合 |
| 料金 2。タブ・分割・フローティングの課金制限なし | `workspace/workspace.dart`、D-003・D-016 | `viewer_test.dart` はタブ切替・分割・フロート | 多数表示時の性能 RD-01/02 |
| 料金 3。ホームバナーと閲覧・編集画面 | `ui/app.dart`、`ads/ads_controller.dart`、D-017 | `offline_test.dart`、ウィジェット `home_ads_test.dart` | 本番設定 #134、RD-08/34 |
| 料金 4。広告削除と任意の応援 | `purchase/purchase_page.dart`、`purchase/purchase_gateway.dart`、D-016 | `offline_test.dart` は保存済み権利のみ。単体 `purchase_controller_test.dart` | 本番商品、復元・返金 #99/#134、RD-09 |
| プライバシー 1。アプリ登録不要、広告・購入確認に通信 | `main.dart`、`ads/google_mobile_ads_gateway.dart`、`purchase/purchase_gateway.dart`、D-004 | `offline_test.dart` は広告取得失敗・購入済み状態を再現 | #104、#134 |
| プライバシー 2。閲覧・編集を端末内で処理、共有・印刷は選択先へ渡す | `documents/document_opener.dart`、`editor/page_edit_files.dart`、`share/pdf_sharer.dart`、`print/pdf_printer.dart`。[外部送信の監査](2026-12-13-external-transmission-audit.md) | `offline_test.dart`、ウィジェット `pdf_share_test.dart`・`print_toolbar_test.dart` | 候補の開示と共有・印刷の選択先 #101/#105、RD-17/19 |
| 複数 PDF 1。複数タブ・上限なし・非表示タブ休眠 | `workspace/workspace.dart`、`ui/workspace_view.dart`、D-003 | `viewer_test.dart` は切替でビューの解放・閲覧状態復帰を確認 | RD-01/02 |
| 複数 PDF 2。左右と上下の分割 | `workspace/workspace.dart`、`ui/workspace_view.dart` | `viewer_test.dart` の両方向の独立表示 | 実機の分割操作 |
| 複数 PDF 3。複数のフローティングウィンドウ | `workspace/workspace.dart`、`ui/workspace_view.dart` | `viewer_test.dart` は 1 枚の開閉・復元。撮影テストは 2 枚 | 実機の重ね表示 |
| 複数 PDF 4。同じ PDF の別ページ | `documents/workspace_documents.dart`、`ui/workspace_view.dart` | `viewer_test.dart` は同じ PDF で 2 ペインを個別操作 | 実機の分割操作 |
| 複数 PDF 5。タブ・分割・位置を自動保存して復元 | `ui/app.dart` の `WorkspaceAutosave`、`workspace/workspace_store.dart`。手動保存の記述を削除 | `viewer_test.dart` はアプリ再構築後にタブとページを復元。単体 `workspace_store_test.dart` | 再起動後の分割状態の復元 |
| 履歴 1。タイムラインとカレンダー | `history/history_page.dart`、`history/history_repository.dart` | `history_flow_test.dart` | 候補で両表示と日付選択 |
| 履歴 2。検索・お気に入り・削除・記録停止・保持期間 | `history/history_page.dart`、`core/crates/pdfapp_core/src/history.rs` | `history_flow_test.dart` は両表示と再オープン。ウィジェット `history_page_test.dart`、単体 `history_repository_test.dart` | 各設定の変更・再起動後の反映 |
| 履歴 3。前回ページから再開 | `history/history_repository.dart`、`documents/workspace_documents.dart` | `history_flow_test.dart` は位置を DB に照合、`viewer_test.dart` はワークスペース復元 | 履歴からの再開 |
| 履歴 4。複数選択でタブを開く | `ui/app.dart` の `_pick`・`_open` | `viewer_test.dart` は fake 選択を使用 | OS ピッカーの複数選択 RD-04/05 |
| 履歴 5。ホーム項目の追加・削除・並べ替え | `home/home_customize_page.dart`、`home/home_layout.dart` | `home_acceptance_test.dart` はカスタマイズの保持 | 実機で各編集操作 |
| 履歴 6。ライブラリのフォルダ・コピー・移動・確認付き削除 | `library/library_page.dart`、`library/library_store.dart` | `offline_test.dart` はライブラリを開く。単体・ウィジェット `library_store_test.dart`・`library_page_test.dart` | RD-16/40 |
| 閲覧 1。拡大縮小・ページ移動・縦横スクロール・番号ジャンプ | `ui/workspace_view.dart`、`ui/reader_toolbar.dart` | `viewer_test.dart` は移動・ジャンプ・倍率保持 | 両 OS のジェスチャー |
| 閲覧 2。1 ページ・見開き・表紙単独・左右綴じ | `ui/page_layout.dart`、`ui/workspace_view.dart` | 撮影テストは左綴じの見開き。単体 `page_layout_test.dart` | RD-20 |
| 閲覧 3。全文検索・テキスト選択とコピー | `ui/workspace_view.dart` | `viewer_test.dart` のテキスト付き PDF。画像だけの PDF は検索対象の文字層を必要とする | 実機クリップボードと検索 |
| 閲覧 4。目次・PDF 内リンク・サムネイル | `ui/workspace_view.dart`、`ui/reader_toolbar.dart` | `viewer_test.dart` | 実機のリンクと目次 |
| 閲覧 5。しおりの追加と一覧 | `ui/reader_toolbar.dart`、`bookmarks/bookmarks_page.dart` | 専用統合なし。ウィジェット `reader_bookmark_test.dart`・`bookmarks_page_test.dart` | 実機での追加・再表示 |
| 閲覧 6。全画面・テーマ・ページ色反転 | `ui/workspace_view.dart`、`home/settings_store.dart` | `viewer_test.dart` はダーク・色反転・全画面 | 実機で各テーマと保存 |
| 閲覧 7。OS の印刷機能 | `print/pdf_printer.dart` | 専用統合なし。ウィジェット `print_toolbar_test.dart` | 実機で印刷ダイアログと出力 |
| 整理 1。サムネイル選択・回転・削除・並べ替え・白紙挿入 | `editor/page_organizer.dart`、`editor/page_history.dart` | `offline_test.dart` は選択・削除・上書き。単体・ウィジェット `page_history_test.dart`・`page_organizer_test.dart` | RD-39 |
| 整理 2。ページ抽出・PDF 結合・リンクと目次の引き継ぎ | `editor/page_edit_flow.dart`、`ui/app.dart`、`core/crates/engine_lopdf/`。削除・抽出範囲外の参照等は調整される | 専用統合なし。Rust の抽出・結合テスト | 出力を外部ビューアで開き、残存ページへのリンクと目次を確認 |
| 整理 3。Undo / Redo | `editor/page_history.dart`、`editor/page_organizer.dart` | 専用統合なし。単体 `page_history_test.dart` | RD-39 |
| 整理 4。原本変更検知つき上書き・別名・書き出し | `editor/page_edit_files.dart`、`editor/page_edit_flow.dart`、`platform/file_access.dart` | `offline_test.dart`、`file_access_test.dart`。単体 `page_edit_safeguards_test.dart` | RD-04/05/13/39 |
| 注釈 1。付箋メモ | `annotations/annotations_page.dart`、`annotations/annotation_flow.dart` | `annotation_save_test.dart` は API 経由で作成・保存 | 外部ビューアで本文と外観 |
| 注釈 2。手書きペンの色・太さとプリセット | `annotations/pen_preset_toolbar.dart`、`annotations/pen_presets.dart`。固定 3 色の表記を更新 | `annotation_save_test.dart` は Ink 保存。単体 `pen_presets_settings_test.dart` | RD-30 |
| 注釈 3。テキスト注釈のサイズ・色指定 | `annotations/annotations_page.dart`、`core/crates/annotations/src/embedded_font.rs` | `annotation_save_test.dart` は日本語 FreeText 保存。ウィジェット `annotations_page_test.dart` | 外部ビューアで日本語・サイズ・色 |
| 注釈 4。選択テキストを行ごとにハイライト | `ui/workspace_view.dart`、`annotations/annotation_geometry.dart` | `viewer_test.dart` はテキスト選択、`annotation_save_test.dart` はハイライト保存。単体 `annotation_geometry_test.dart` | 複数行の選択から保存まで |
| 注釈 5。一覧と削除 | `annotations/annotations_page.dart` | 専用統合なし。ウィジェット `annotations_page_test.dart` | 一覧の削除、再オープン後の反映 |
| 安全保存 1。事前検証と書き戻し | `editor/page_edit_files.dart`、`platform/file_access.dart`、両 OS のネイティブ書き戻し | `file_access_test.dart` はローカルファイルの置換。単体 `page_edit_safeguards_test.dart` | RD-04/05/13、中断・競合時の復旧 |
| 安全保存 2。電子署名付き PDF の編集制限 | `editor/page_edit_flow.dart`、`annotations/annotation_flow.dart`、`core/crates/annotations/src/signature.rs`。ページ整理と注釈に表現を限定 | 専用統合なし。Rust の署名検出、単体 `page_edit_safeguards_test.dart` | 署名付き PDF で警告・編集拒否 |

## キーワードと撮影構成

| 記述 | 実装と統合テスト | 未確認 |
|---|---|---|
| ページ整理・分割表示・タブ表示・閲覧履歴 | 上の整理・複数 PDF・履歴の各行 | 候補とストア登録時の表示 |
| 手書き・ハイライト・しおり・見開き | 上の注釈・閲覧の各行 | 同上 |
| 1。複数選択とホーム | `app.dart`、`home_layout.dart`、`viewer_test.dart`、`home_acceptance_test.dart`。撮影は広告削除済み | 画像で一覧と「続きから」の視認性を確認 |
| 2。タブと左右分割 | `workspace_view.dart`、`viewer_test.dart`。同じ PDF の別ページを使用 | スマートフォン縦画面での文字サイズ |
| 3。フローティング | `workspace.dart`、`workspace_view.dart`、`viewer_test.dart` | 2 枚の重なりと背後の文書の視認性 |
| 4。履歴 | `history_page.dart`、`history_flow_test.dart`。カレンダーと日別履歴、タイムラインへの切り替えを表示 | スマートフォンでの日別履歴の見え方 |
| 5。ページの回転・並べ替え | `page_organizer.dart`、`offline_test.dart`。PDF 結合は別導線なので撮影コピーを修正 | サムネイルと操作ボタンの視認性 |
| 6。注釈と見開き | `page_layout.dart`、`workspace_view.dart`、`annotation_save_test.dart`。合成 PDF に保存した 4 種の注釈をダークテーマで表示 | 画像で注釈の外観を確認 |

## 文字数・バイト数

コードフェンスと末尾の改行を除いた掲載文字列を計測。詳しい説明の内部改行を LF として数えた。キーワードはカンマを含む UTF-8 バイト数。

| 欄 | 実測 | 上限 |
|---|---:|---:|
| Google Play 短い説明 | 58 字 | 80 字 |
| Google Play 詳しい説明 | 1,250 字 | 4,000 字 |
| App Store サブタイトル候補 1 / 2 | 20 / 20 字 | 30 字 |
| App Store 説明 | 1,250 字 | 4,000 字 |
| App Store キーワード | 100 バイト | 100 バイト |
| App Store プロモーション | 93 字 | 170 字 |
| 名前候補 1 / 2 / 3 | 7 / 29 / 22 字 | 30 字 |

[Google Play の掲載情報](https://support.google.com/googleplay/android-developer/answer/9859152)・[App Store の製品ページ](https://developer.apple.com/app-store/product-page/)・[App Store Connect のバージョン情報](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information)
