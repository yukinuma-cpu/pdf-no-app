# 機能一覧と優先度（FEATURES）

最終更新: 2026-12-11

スコープは**機能の削除ではなく優先度とリリース時期で管理する**。長期目標の全機能をここに保持する。

凡例
- 時期: `M1`〜`M6` は [ROADMAP.md](ROADMAP.md) のマイルストーン。`L` = 長期（時期未定・技術検証次第）
- 状態: 実装済みは監査時点の develop（353b36b）に搭載済み。一部実装・PR 中・調査のみは残作業を明記する。実機の合否は [公開準備](RELEASE_READINESS.md#実機検証) を参照。
- ★ = 差別化の中核機能

## 閲覧・表示
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| 高速閲覧（タイル描画・遅延読み込み） | M1 | 実装済み（CI 緑・実機性能未計測）。pdfrx/PDFium で描画、非表示タブは休眠 | P01 | #14、`app/lib/ui/workspace_view.dart`、`app/pubspec.yaml` |
| 拡大縮小・ページ移動・縦横スクロール | M1 | 実装済み | P01 | `app/lib/ui/workspace_view.dart`、`app/lib/ui/reader_toolbar.dart` |
| 全文検索 | M1 | 実装済み | P01 | `app/lib/ui/reader_toolbar.dart` |
| サムネイル | M1 | 実装済み | P01 | `app/lib/ui/reader_toolbar.dart` |
| 目次（アウトライン）・PDF内リンク移動 | M1 | 実装済み | P01 | `app/lib/ui/reader_toolbar.dart`、`app/lib/ui/workspace_view.dart` |
| テキスト選択・コピー | M1 | 実装済み | P01 | `app/lib/ui/workspace_view.dart`、`app/lib/ui/reader_toolbar.dart` |
| 閲覧位置記憶 | M1 | 実装済み | P11 | `app/lib/documents/workspace_documents.dart`、`core/crates/pdfapp_core/src/history.rs` |
| ダークモード（UI＋ページ反転表示） | M1 | 実装済み | — | `app/lib/ui/app.dart`、`app/lib/ui/workspace_view.dart` |
| 全画面 | M1 | 実装済み | — | `app/lib/ui/workspace_view.dart` |
| 見開き | M2 | 実装済み。単ページ・見開き（表紙単独を含む）、左右綴じの手動切替と PDF の `/ViewerPreferences /Direction` による自動判定 | — | #21、#29、#36、`app/lib/ui/page_layout.dart` |
| しおり（アプリ内ブックマーク） | M2 | 実装済み | P11 | #5、#15 |

## ファイル管理・閲覧履歴
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| ファイル読み込み（OSのピッカー / 共有から開く） | M1 | 一部実装。Android SAF／iOS ファイルピッカーあり。OS の「共有から開く」受信導線は未確認 | P11 | `app/lib/platform/file_access.dart`、`app/android/app/src/main/AndroidManifest.xml`、`app/ios/Runner/Info.plist` |
| 複数ファイル一括オープン ★ | M1 | 実装済み | P11 | `app/lib/ui/app.dart`、`app/lib/platform/file_access.dart` |
| 最近開いたファイル | M1 | 実装済み | P11 | `app/lib/ui/app.dart`、`core/crates/pdfapp_core/src/history.rs` |
| 時系列履歴 ★ / カレンダー履歴 ★ | M1 | 実装済み | P11 | `app/lib/history/history_page.dart`、`core/crates/pdfapp_core/src/history.rs` |
| 履歴検索・絞り込み・削除・記録設定 ★ | M1 | 実装済み | P11 | `app/lib/history/history_page.dart`、`core/crates/pdfapp_core/src/history.rs` |
| お気に入り | M1 | 実装済み | — | `app/lib/history/history_page.dart`、`core/crates/pdfapp_core/src/history.rs` |
| 共有（OSの共有シート） | M1 | 実装済み | — | #45、`app/lib/share/pdf_sharer.dart` |
| ページ編集の別名保存・上書きと再読込 | M2 | 実装済み。別名保存はアプリ内に新規作成し、ワークスペースから書き出せる。書き込み可能な原本は確認後に書き戻す | P10/P11 | `app/lib/editor/page_edit_flow.dart`、`app/lib/editor/page_edit_files.dart` |
| 安全保存・中断した保存の復元 | M2 | 一部実装。原子的保存・書き戻しの復旧・編集開始前チェックあり。起動時の復元確認 UI と編集中の自動保存は未実装 | P10 | #2、#16、`core/crates/pdfapp_core/src/recovery.rs` |
| フォルダ管理・名前変更・移動・削除 | M2 | 一部実装。アプリ専用領域の管理画面・操作とホーム用ボタンあり。アプリのホームから管理画面への接続は未実装 | P11 | #9、`app/lib/home/library_button.dart`、`app/lib/ui/app.dart` |
| クラウド連携（OSファイルプロバイダ経由） | M2 | 実装済み。Android SAF / iOS ファイルプロバイダ経由で実装済み（プロバイダ実機確認 RD-04/05 は未了） | P11 | `app/lib/platform/file_access.dart`、`app/ios/Runner/AppDelegate.swift`、RD-04/05 |
| クラウド個別API連携 | L | 未着手 | 要相談（認証・規約） | `app/lib/platform/file_access.dart`、`app/pubspec.yaml` |

## マルチタスク ★
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| 複数タブ ★ | M1 | 実装済み | P04 | `app/lib/workspace/workspace.dart`、`app/lib/ui/workspace_view.dart` |
| 左右・上下分割 ★ | M1 | 実装済み | P04 | `app/lib/workspace/workspace.dart`、`app/lib/ui/workspace_view.dart` |
| 同一PDFの別ページ表示（DocumentSession共有） ★ | M1 | 実装済み | P04 | `app/lib/documents/workspace_documents.dart`、`core/crates/pdfapp_core/src/session.rs` |
| 複数のアプリ内フローティングウィンドウ ★ | M2 | 実装済み | P04 | `app/lib/workspace/workspace.dart`、`app/lib/ui/workspace_view.dart` |
| ワークスペース保存・復元 ★ | M1 | 実装済み | P04/P11 | `app/lib/workspace/workspace_store.dart`、`app/lib/ui/app.dart` |
| OSが許容するマルチウィンドウ（iPadOS Stage Manager、Android 分割/フリーフォーム） | M3 | 一部対応。320 pt の狭幅対策を統合。Stage Manager・Android 分割／フリーフォームの実機対応は未確認（RD-11） | P12 | #53、#59、#72、`app/ios/Runner/Info.plist` |

## カスタマイズ
| 機能 | 時期 | 状態 | 根拠 |
|---|---|---|---|
| ホーム画面項目の追加・削除・並べ替え ★ | M1 | 実装済み | `app/lib/home/home_customize_page.dart`、`app/lib/ui/app.dart` |
| テーマ・表示設定 | M1 | 実装済み | `app/lib/home/settings_store.dart`、`app/lib/ui/app.dart` |
| ツールバーのカスタマイズ | M3 | 未着手 | `app/lib/ui/reader_toolbar.dart`、`app/lib/home/settings_store.dart` |
| ペン・ツールのプリセット | M3 | PR 中（#75）。対象はペン・ハイライト | [#75](https://github.com/yukinuma-cpu/pdf-no-app/pull/75) |

## ページ編集
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| ページ整理（サムネイル・複数選択・回転・削除・並べ替え・抽出） | M2 | 実装済み。文書内の編集ではメタデータ、しおり、フォーム、残存ページの注釈を保持する。抽出結果は OS の保存先ピッカーで書き出せる | P02/P10 | `app/lib/editor/page_organizer.dart`、`core/crates/engine_lopdf/src/lib.rs` |
| ページ複製 | M2 | 実装済み | ページ整理で選択ページの直後に複製 | #41 |
| PDF結合 | M2 | 実装済み。ホームとワークスペースから入力 PDF と順序を選び、アプリ内に新規作成する。抽出・結合ではページ内容・リソース・リンク・名前付き宛先・アウトラインを保持し、PageLabels を調整する | P02 | #3、`app/lib/editor/page_edit_flow.dart`、`core/crates/engine_lopdf/src/navigation.rs` |
| PDF分割 | M2 | 実装済み | 範囲・固定ページ数・選択ページごとに書き出し | #41 |
| 白紙ページ追加 | M2 | 実装済み | P02 | `app/lib/editor/page_organizer.dart`、`core/crates/engine_lopdf/src/lib.rs` |
| Undo・Redo（ページ整理のセッション内） | M2 | 実装済み | P10 | `app/lib/editor/page_history.dart`、`app/lib/editor/page_organizer.dart` |
| トリミング（CropBox）・サイズ変更 | M2 | 実装済み | 回転を考慮したトリミング、用紙サイズ指定と内容の中央配置 | #41 |

## 注釈・手書き
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| 蛍光ペン・下線・取り消し線 | M3 | 一部実装。ハイライトと注釈画面の拡大・パンあり。下線・取り消し線は Rust コアと FRB API まで、作成 UI は未接続 | P05 | #10、#17、#25、#32、`app/lib/annotations/annotations_page.dart` |
| 手書き・筆圧・消しゴム・パームリジェクション | M3 | 一部実装。固定線幅の手書きと一覧からの削除あり。注釈ペンの筆圧・消しゴム・パームリジェクションは未実装 | P06 | #20、`app/lib/annotations/annotations_page.dart` |
| 付箋・コメント・図形・矢印・スタンプ | M3 | 一部実装。本文付き付箋（テキスト注釈）あり。独立したコメント機能、図形・矢印・スタンプの作成 UI は未実装 | P05 | #20、#40、`app/lib/annotations/annotations_page.dart` |
| 注釈一覧 | M3 | 実装済み | P05 | #20、#25 |
| Undo・Redo（注釈） | M3 | 実装済み。注釈セッション内の履歴、ツールバー操作とキーボードショートカット（RD-17） | P10 | #33、#42、`core/crates/annotations/src/history.rs` |

## セキュリティ・署名
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| パスワード付きPDFを開く | M1 | 実装済み（閲覧）。iPhone 実機の自動入力テストに未解決の失敗があり、手入力の確認が必要 | P01 | #38、`app/lib/ui/pdf_password.dart` |
| フォーム入力（AcroForm） | M4 | 実装済み。テキスト・チェックボックス・ラジオ・選択欄、必須欄の確認、上書き・別名保存 | [P07](research/p07-forms.md) | #37、#39、#43 |
| 手書き署名（画像/インク署名。電子証明書署名ではない） | M4 | 実装済み（RD-23）。署名の作成・保存・配置・移動・拡縮、外観付き Ink 注釈として保存 | P05 | #49、`app/lib/signature/` |
| デジタル署名付き PDF の検出と編集保護 | M2 | 実装済み。ページ編集・注釈編集の開始前および Rust 層で署名付き PDF を検出し、編集を拒否・警告する | P10 | #16、#20、`app/lib/editor/page_edit_flow.dart`、`core/crates/annotations/src/signature.rs` |
| パスワード保護（暗号化して保存） | M4 | 実装済み。別名保存・書き出しで AES-256（PDF 2.0 R6）保護。外部ビューアと権限の実機確認は RD-24 | P02 | #57、`app/lib/editor/pdf_password_protection.dart`、`core/crates/engine_lopdf/src/password_protection.rs` |
| 完全な墨消し | L | 未着手 | 墨消し検証（後続）。安全性を確保できるまで公開しない | `app/lib/ui/workspace_view.dart`、`core/crates/annotations/src/model.rs` |

## 印刷・作成
| 機能 | 時期 | 状態 | 根拠 |
|---|---|---|---|
| 白紙PDF作成 | M2 | 実装済み。ホームから用紙（A4・A5・JIS B5・レター・カスタム mm）、向き、1〜1,000ページを指定し、ライブラリに保存してタブで開く | #73、`app/lib/conversion/blank_pdf_dialog.dart` |
| 印刷・用紙設定（OS印刷） | M2 | 実装済み | #1、`app/lib/print/pdf_printer.dart` |
| ページ番号・透かし | M4 | 実装済み。ページ番号・テキスト透かし。外部ビューア互換 CI あり、実機は RD-21 | #46、#48、`core/crates/page_overlays/` |
| 複数ページ集約（Nアップ）・冊子・余白調整 | M4 | 実装済み。ページ集約・中綴じ冊子・余白調整（RD-25/27） | #50、#68、`app/lib/editor/pdf_processing_flow.dart` |

## 変換・圧縮
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| 画像からPDF・PDFから画像 | M4 | 実装済み。画像から PDF を作成し、PDF ページを PNG に書き出せる（RD-22） | — | #55、`app/lib/conversion/image_pdf_page.dart`、`app/lib/conversion/image_export_dialog.dart`、`core/crates/image_pdf/` |
| 圧縮・画質調整（ファイルサイズ削減） | M4 | 実装済み。可逆最適化と画質別の非可逆 JPEG 圧縮（RD-26/27） | P02 | #58、#60、#68、`core/crates/pdf_optimize/` |
| Office→PDF / PDF→Office | L | 未着手 | P09 | `app/lib/conversion/`、`app/pubspec.yaml` |

## スキャン・OCR
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| カメラスキャン・自動トリミング・傾き補正・影/ノイズ除去 | M5 | 未着手 | P08 | `app/lib/conversion/image_pdf_page.dart`、`app/pubspec.yaml` |
| 日本語OCR・検索可能PDF化（初期: Android ML Kit / iOS Vision、日本語・英語の横書き、検索可能 PDF とテキストのコピー。D-014） | M5 | PoC 済み・本体未実装（D-014） | P08 | #64、#70（PoC 結果）、`app/pubspec.yaml` |
| 高度な縦書き・表構造・領収書の項目抽出・歴史的文書（D-014 で初期対象外。研究成果は保存） | L | 保留 | P08 | #77（D-014）、`app/pubspec.yaml` |

## 内容編集
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| 文字追加（FreeText / 新規テキスト） | M4 | 実装済み。FreeText 注釈としてドラッグ枠・既定枠への日本語・英数字・補助面漢字入力、文字サイズ・色変更を実装済み | P07 | #24、#25、`core/crates/annotations/src/embedded_font.rs` |
| 画像追加・変更 | M4 | 未着手。画像からの新規 PDF 作成は別機能 | P02 | `app/lib/annotations/annotations_page.dart`、`core/crates/engine_lopdf/src/lib.rs` |
| 書式変更 | L | 未着手（既存コンテンツの書式変更）。新規 FreeText のサイズ・色指定は実装済み | P07 | `app/lib/annotations/annotations_page.dart`、`core/crates/engine_lopdf/src/lib.rs` |
| 既存文字の直接編集 | L | 未着手 | P07（高難度。品質確保まで公開しない） | `app/lib/annotations/annotations_page.dart`、`core/crates/engine_lopdf/src/lib.rs` |

## 一括処理・自動化
| 機能 | 時期 | 状態 | 根拠 |
|---|---|---|---|
| 複数ファイル一括処理（ページ編集・圧縮・変換） | M4 | 未着手 | `app/lib/editor/pdf_processing_flow.dart`、`app/lib/ui/workspace_view.dart` |
| 処理手順の保存・再実行 | M5 | 未着手 | `app/lib/editor/pdf_processing_flow.dart`、`app/lib/home/settings_store.dart` |

## 広告・課金
| 機能 | 時期 | 状態 | 依存PoC | 根拠 |
|---|---|---|---|---|
| ホーム画面バナー広告のみ | 公開準備 | 調査済み・本体未実装 | P13 | `app/pubspec.yaml`、`app/lib/ui/app.dart`、[P13 調査](research/2026-12-09-ads-policy-agy.md) |
| 広告削除の課金 | 公開準備 | 調査済み・本体未実装 | P13 | `app/pubspec.yaml`、`app/lib/home/settings_store.dart`、[P13 調査](research/2026-12-09-ads-policy-agy.md) |
