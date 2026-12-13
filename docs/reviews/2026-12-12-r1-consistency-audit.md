# R1 機能連携・操作性監査

2026-12-12、GitHub Copilot。監査対象コードは worktree の `0e93e9501339105f9dd9c9165f574c0951e1df99`。ローカルの `origin/develop` は `972600d` で、HEAD 後の差分は `docs/reviews/2026-12-12-r1-inventory.md` の追加のみ（実装コードの差分なし）。GitHub Issues で #100 が R1 必須・確認待ちであることを確認した。リモート先頭との照合、ビルド、テスト実行、端末での再現は未実施。以下の筋道は静的確認に基づく。端末・OS・ファイルプロバイダに依存する結果は推測と記した。新規 Issue の作成は今回の読み取り・レポート作成の範囲外。

## 指摘

### 1. ページ整理を戻る操作で閉じると、未保存の編集と自動保存が消える

- **重大度**　リリース阻害
- **内容**　ページ整理の戻るガードは処理中だけ有効。ページ移動・削除・回転・ページ番号・透かしを加えた状態でも、そのまま閉じられる。通常起動した編集は終了時に自動保存も削除する。注釈とフォームには未保存時の破棄確認がある。
- **根拠**　`app/lib/editor/page_organizer.dart:188–211`、`app/lib/editor/page_edit_flow.dart:305–314`、`app/lib/editor/edit_autosave.dart:389–399`、`app/lib/annotations/annotations_page.dart:317–325`、`app/lib/forms/forms_page.dart:489–515`。
- **再現の筋道**　ページ整理で複数ページを並べ替え、透かしを追加して自動保存を待つ。上書き・別名保存を行わず、戻る操作で閉じる。開き直すと元の状態で、通常の終了処理によって復元用ドラフトも消える。
- **修正の方向**　ページ整理も dirty 状態で戻る前に確認し、破棄を選んだ場合と保存成功時にドラフトを消す。

### 2. 外部 PDF では「PDFを書き出す」が表示されず、出力経路が文書種別で異なる

- **重大度**　公開後でよい
- **内容**　閲覧画面の「PDFを書き出す」は `documentKey` が `file:` の場合だけ表示される。Android の SAF 文書や iOS の外部ファイルピッカーで得た文書キーは provider URI／ブックマークキーなので、この項目が出ない。一方、ページ抽出・分割はアプリ内の一時ファイルを保存 API に渡して OS の保存先ピッカーを開く。閲覧画面からは外部文書そのものを書き出せず、出力導線が文書種別で分かれる。
- **根拠**　`app/lib/ui/workspace_view.dart:1025–1033`、`app/ios/Runner/AppDelegate.swift:770–800`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:418–430`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:665`、`app/lib/editor/page_edit_flow.dart:228–241`。
- **再現の筋道**　OS のファイルピッカーから外部ストレージ／クラウド上の PDF を開き、タブメニューの項目を確認する。次にページ抽出または分割を実行し、生成物では保存先ピッカーが開くことと比較する。
- **修正の方向**　「書き出す」を provider-backed 文書にも対応させるか、未対応なら出力先と別名保存の違いを画面で案内する。

### 3. 電子署名付き PDF に対し、実行できない操作を案内する

- **重大度**　公開前に直したい
- **内容**　ページ整理は署名が無効になる旨を示して「続ける」を出すが、直後に開く Rust エディタも署名を検出して拒否する。同じエディタを使う結合は名前入力後に拒否される。圧縮・Nアップ・冊子は加工前に明示的に拒否する。OCR は認識・コピーへ進める一方、検索可能 PDF の保存時に署名のある文書を受け付けない。原本そのものを共有できるのは内容を書き換えない操作として妥当。
- **根拠**　`app/lib/editor/page_edit_flow.dart:81–105`、`app/lib/editor/page_edit_flow.dart:390–404`、`app/rust/src/api/editor_api.rs:190–200`、`core/crates/engine_lopdf/src/lib.rs:62–88`、`app/lib/editor/pdf_processing_flow.dart:36–57`、`app/lib/ocr/ocr_save_flow.dart:36–56`、`app/rust/src/api/ocr_api.rs:38–39`、`app/lib/annotations/annotation_errors.dart:11`、`app/lib/forms/form_errors.dart:11`。
- **再現の筋道**　両方の署名検出器が検出する署名済み PDF をページ整理で開いて「続ける」を押す。圧縮の事前拒否と比較する。画像主体の署名済み PDF で OCR を実行し、検索可能 PDF の保存まで進める。
- **修正の方向**　実行前に操作別の可否を示す。OCR は認識・コピーと検索可能 PDF の可否を別々に判定し、結合は該当入力名を表示する。

### 4. 上書き確認と競合後の案内が保存画面によって違う

- **重大度**　公開前に直したい
- **内容**　ページ整理と圧縮・面付けは原本上書きを明示確認する。注釈（手書き署名を含む）とフォームは上書きボタンから保存する。フォームの必須項目確認は原本上書きの確認を兼ねない。処理結果からの上書きで `original_changed`／`read_only` が出ると、ページ整理の別名保存案内と異なり、加工失敗として扱われ、結果を置いた一時ディレクトリも片付けられる。読み取り専用が事前に分かる場合は各上書き画面が書き戻しを制限する。
- **根拠**　`app/lib/editor/page_organizer.dart:104–112`、`app/lib/editor/page_organizer.dart:219–249`、`app/lib/annotations/annotations_page.dart:1001–1009`、`app/lib/annotations/annotations_page.dart:1523–1534`、`app/lib/forms/forms_page.dart:420–484`、`app/lib/forms/forms_page.dart:925–934`、`app/lib/editor/pdf_processing_flow.dart:115–165`、`app/lib/ui/workspace_view.dart:304–322`。
- **再現の筋道**　同じ書き込み可能な PDF で注釈・フォーム・ページ整理の上書きを順に試す。さらに圧縮結果を表示中に別アプリから元 PDF を更新し、上書きを選ぶ。競合が検出されると圧縮結果から別名保存に戻れない。
- **修正の方向**　確認と書き戻しエラーの案内を共通化し、競合・権限変更時は作業結果を維持したまま別名保存を選べるようにする。

### 5. パスワード付き PDF と AES-256 保存の可否が画面ごとに伝わり方を変える

- **重大度**　公開前に直したい
- **内容**　閲覧用のパスワードは閲覧側が保持する。ページ整理・注釈・加工・画像出力・OCR は閲覧側で保護を検出して案内するが、フォームはそのガードを通らず編集フロー側のエラーに委ねる。結合も入力を読むまで判定が遅い。共有は確認後に暗号化されたバイト列を渡す。別名保存の暗号化オプションはページ整理（抽出・分割含む）と面付けにあり、圧縮・注釈・フォーム・OCR・結合では名前入力だけ。機能ごとに選択肢が変わる。
- **根拠**　`app/lib/ui/pdf_password.dart:33–57`、`app/lib/ui/workspace_view.dart:351–354`、`app/lib/ui/workspace_view.dart:383–388`、`app/lib/ui/workspace_view.dart:408–454`、`app/lib/ui/workspace_view.dart:497–523`、`app/lib/forms/form_errors.dart:10–12`、`app/lib/share/pdf_sharer.dart:181–211`、`app/lib/editor/page_edit_flow.dart:154–166`、`app/lib/editor/page_edit_flow.dart:228–274`、`app/lib/editor/page_edit_flow.dart:390–404`、`app/lib/editor/pdf_processing_flow.dart:142–156`、`app/lib/ocr/ocr_save_flow.dart:42–55`、`app/lib/annotations/annotations_page.dart:1001–1009`、`app/lib/forms/forms_page.dart:476–482`。
- **再現の筋道**　パスワード付き PDF を開き、ページ整理・フォーム・OCR・共有を比較する。続いて未暗号化 PDF の圧縮結果と Nアップ結果を別名保存し、パスワード欄の有無を比較する。
- **修正の方向**　閲覧で判明した制約をフォームや結合にも適用し、変換結果の暗号化可否を保存 UI に統一して表示する。

### 6. 未取得のクラウド文書を再取得する案内が操作間で揃わない

- **重大度**　公開前に直したい
- **内容**　iOS の共有受信は iCloud の取得状態を確認してダウンロード開始を試みる。Android の共有受信にはプロバイダのタイムアウトを扱うコードがある。通常読込を使う編集・結合・OCR は、アクセス失効・未取得・seek 不可などを操作固有の失敗にまとめる経路がある。共有送信のエラー分類とも一致しない。未取得時に待機、失敗、ローカル取得のどれになるかはプロバイダ依存（推測）。
- **根拠**　`app/ios/Runner/AppDelegate.swift:423–430`、`app/ios/Runner/AppDelegate.swift:956–982`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:622`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:676–688`、`app/lib/editor/page_edit_files.dart:162–171`、`app/lib/editor/page_edit_flow.dart:395–404`、`app/lib/ui/workspace_view.dart:304–320`、`app/lib/share/pdf_sharer.dart:148–161`、`app/lib/ui/app.dart:417–434`。
- **再現の筋道**　クラウド文書を開いたあと提供元でローカルコピーを解放し、オフラインで編集・OCR・共有を個別に試す。同じ文書を選び直す場合と共有で送り直す場合も比較する。再現には各 OS で取得状態を制御できる提供元が必要。
- **修正の方向**　取得待ち・読込権限の失効・書込不可を判別できる共通エラーを設け、再取得・再選択・別名保存を案内する。

### 7. 巨大 PDF の制限が処理内容に応じて違い、利用者に事前に伝わらない

- **重大度**　公開前に直したい
- **内容**　ドラフトは元 PDF・出力のいずれも既定 32 MiB、最大 4 件で、制限時に手動保存を案内する。一方、圧縮は入力を全量読み込み、展開に別の上限を設ける。共有でもサイズ既知のファイルは全長のバッファを確保し、サイズ不明のストリームには上限がある。全ページ OCR はページごとの認識結果をメモリに蓄積する。閲覧が可能でも後続操作が失敗・終了する可能性がある（低メモリ実機での挙動は推測）。
- **根拠**　`app/lib/editor/edit_autosave.dart:35–36`、`app/lib/editor/edit_autosave.dart:211–256`、`app/lib/editor/edit_autosave.dart:434–445`、`app/rust/src/api/compress_api.rs:76`、`core/crates/pdf_optimize/src/lib.rs:34–36`、`app/lib/share/pdf_sharer.dart:74–89`、`app/lib/print/pdf_printer.dart:109–123`、`app/lib/print/pdf_printer.dart:149–189`、`app/lib/ocr/ocr_page.dart:148–161`。
- **再現の筋道**　32 MiB 超の PDF でページ整理の自動保存、圧縮、全ページ OCR、共有を比較する。既知サイズの大きな通常ファイルと長さを取得できない入力で共有を試す。
- **修正の方向**　読み込み前に操作ごとの上限と必要容量を判定し、まとめて処理できない場合は範囲指定を案内する。共有はファイルベースの受け渡しを検討する。

### 8. OCR 結果と一時加工結果には統一した離脱・再開の扱いがない

- **重大度**　公開前に直したい
- **内容**　OCR の認識結果はメモリにあり、保存中以外は戻れるため認識済みでも確認なしで離脱できる。圧縮・面付けの結果は一時ファイルで、結果画面を閉じると削除される。いずれも OS がバックグラウンド中にプロセスを終了すると復元対象外。透かしとページ番号はページ整理の履歴に追加するため、自動保存対象に入る（指摘 1 の通常離脱は別）。圧縮・面付けのキャンセルは計算を完走させて結果を捨てる。画像書き出しはレンダリングのキャンセルトークンを使い、OCR はページ境界で停止を確認する。
- **根拠**　`app/lib/ocr/ocr_page.dart:92–103`、`app/lib/ocr/ocr_page.dart:150–163`、`app/lib/ocr/ocr_page.dart:255–276`、`app/lib/editor/pdf_processing_flow.dart:84–117`、`app/lib/editor/pdf_processing_flow.dart:163–166`、`app/lib/editor/pdf_processing_flow.dart:205–240`、`app/lib/conversion/image_export_dialog.dart:26–32`、`app/lib/conversion/image_export_dialog.dart:95–110`、`app/lib/editor/page_organizer.dart:188–200`、`app/lib/editor/page_edit_flow.dart:122–140`、`app/lib/editor/edit_autosave.dart:11`、`app/lib/editor/edit_autosave.dart:383–386`。
- **再現の筋道**　全ページ OCR 完了後に戻る。圧縮中にキャンセルし、復帰までの時間を画像書き出しのキャンセルと比較する。OCR か圧縮の結果表示中にバックグラウンドへ移し、OS にプロセスを終了させてから再起動する。
- **修正の方向**　未保存の結果がある場合の離脱確認を揃え、処理を止められない区間では結果の破棄を待つことを表示する。

### 9. 別名保存・書き出し・ライブラリ登録の行き先が見えにくい

- **重大度**　公開前に直したい
- **内容**　別名保存はアプリ内 `pdf-outputs` へ生成し、結果を開くと履歴にも載る。ライブラリは別のディレクトリを一覧し、登録には取り込み操作が必要。抽出・分割は OS の保存先に出すだけで、タブや履歴には追加されない。分割はファイルごとに書き出すので、途中のキャンセルで既出力分だけが残り、完了件数を案内する処理がない。Android の外部書き出しは作成ピッカーの URI に直接検証付きで書き込む。新規出力に #100 の既存原本用のバックアップは適用されず、中断時に出力が残るかはプロバイダ依存（推測）。
- **根拠**　`app/lib/editor/page_edit_files.dart:69–85`、`app/lib/ui/workspace_view.dart:333–342`、`app/lib/documents/workspace_documents.dart:118–146`、`app/lib/library/library_page.dart:38–44`、`app/lib/library/library_page.dart:148–168`、`app/lib/editor/page_edit_flow.dart:228–279`、`app/lib/editor/page_organizer.dart:104–112`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:300–311`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:396–405`。
- **再現の筋道**　ライブラリから開いた PDF を別名保存し、新規タブ・最近のファイル・ライブラリを確認する。次に 3 分割し、最初だけ保存して 2 件目のピッカーをキャンセルする。
- **修正の方向**　保存先の種類を画面で明示し、ライブラリへの保存を選べるようにする。分割は保存済み件数と残りを表示する。

### 10. ライブラリのファイル操作や共有受信の一時コピー寿命が、タブ・履歴の参照に反映されない

- **重大度**　公開前に直したい
- **内容**　ライブラリ文書のキーはファイルパス。名前変更・移動はファイルシステム上で行い、既存タブや履歴のキーを更新する連携が見当たらない。共有受信の読み取り専用コピーも file キーで開き、最後のビューを閉じると履歴を閉じてからネイティブの `forget` を呼ぶ。Android の共有キャッシュはこの時点で削除される。履歴からの再オープンや、パス変更後のワークスペース復元は失敗し得る（開いたままのビューの表示継続は OS 依存）。
- **根拠**　`app/lib/library/library_page.dart:142–173`、`app/lib/library/library_store.dart:247–254`、`app/lib/library/library_store.dart:279–292`、`app/lib/documents/workspace_documents.dart:63–77`、`app/lib/documents/workspace_documents.dart:198–215`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:706–715`。
- **再現の筋道**　ライブラリの PDF を開き、ホームから名前変更または移動して、既存の履歴から開き直す。Android では共有受信した読み取り専用コピーを開き、最後のタブを閉じ、履歴から同じ項目を開く。
- **修正の方向**　ライブラリの文書 ID とパスを分けるか移動時に参照先を更新する。一時コピーの履歴には寿命を反映し、必要な場合は永続コピーを保存できるようにする。

### 11. Undo/Redo と補助技術で操作できる範囲が機能によって異なる

- **重大度**　公開後でよい
- **内容**　ページ整理と注釈に文書編集の Undo/Redo があり、署名パッドの履歴はストローク単位。フォームには編集画面全体の Undo/Redo がない。閲覧ツールバーには狭幅時のメニューと Semantics がある一方、署名描画面と注釈キャンバスの直接操作はポインタイベント中心で、読み上げ利用者が編集位置を選ぶ同等の経路は確認できなかった。アプリのテーマ切替を共有するが、紙面や署名パッドの白背景は固定。白背景自体に問題は確認していない。コントラスト、フォーカス順、タブレットの分割・フローティング時の実際の操作性は未検証。
- **根拠**　`app/lib/editor/page_organizer.dart:280–303`、`app/lib/annotations/annotations_page.dart:1411–1418`、`app/lib/annotations/annotations_page.dart:1565–1576`、`app/lib/forms/forms_page.dart:914–945`、`app/lib/signature/signature_pad.dart:262–279`、`app/lib/signature/signature_pad.dart:332–342`、`app/lib/ui/reader_toolbar.dart:369–393`、`app/lib/ui/reader_toolbar.dart:775–835`、`app/lib/ui/app.dart:75–87`。
- **再現の筋道**　フォーム入力後の操作をページ整理・注釈・署名の Undo/Redo と比較する。ダークモード・文字 200%・読み上げを有効にし、320dp で閲覧から注釈や署名操作へ進む。タブレットでは分割・フローティングでもフォーカス移動を比較する。
- **修正の方向**　履歴の単位を操作ラベルで示す。キャンバスの目的・現在状態を読み上げられるようにし、位置指定など直接操作に依存する機能には操作可能な代替を設ける。

## 問題なしと確認できた観点

- **既存原本の上書き**　ページ整理、注釈（下線・取り消し線・付箋・FreeText・図形・矢印・スタンプ・手書き署名を含む）、フォーム、圧縮・面付けは候補 PDF を検証してから同じ `writeBackVerifiedPdf` を通り、元スナップショットを渡す。Android のアプリ内ファイルは同一ディレクトリで原子的置換、SAF はバックアップとジャーナルを使って書き戻す。iOS は事前復旧、原本照合、バックアップ、置換を通る。OCR と AES-256 の処理先は新規出力または一時ファイル。#100 の強制終了受入は別途実機で確認が必要。根拠 `app/lib/editor/page_edit_files.dart:44–53`、`app/lib/editor/page_edit_flow.dart:198–210`、`app/lib/annotations/annotation_flow.dart:225–249`、`app/lib/forms/form_flow.dart:148–172`、`app/lib/editor/pdf_processing_flow.dart:118–159`、`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:763–833`、`app/ios/Runner/AppDelegate.swift:1061–1132`、`app/ios/Runner/AppDelegate.swift:1220–1230`、`app/rust/src/api/ocr_api.rs:24–39`、`app/lib/editor/pdf_password_protection.dart:24–40`。
- **同じ文書キーの複数ビュー**　上書き後に共有読込を更新し、同じキーを持つ全ビューの参照・描画世代を更新する。ページ整理は各ビューのページ位置を編集履歴から補正し、Nアップ・冊子の結果は先頭へ戻す。別名保存は新しいタブを開く。別 URI やコピーで同内容を開くケースはキーが異なる。根拠 `app/lib/documents/workspace_documents.dart:33–45`、`app/lib/ui/workspace_view.dart:367–405`、`app/lib/ui/workspace_view.dart:456–485`、`app/lib/ui/workspace_view.dart:1054–1075`。
- **ドラフトの原本保護**　ページ整理・注釈・フォームのドラフトはバックグラウンド移行時の flush を試みる。ホームに復元導線があり、復元時は元ファイルへの上書きを無効にする。根拠 `app/lib/editor/edit_autosave.dart:383–386`、`app/lib/ui/app.dart:932–939`、`app/lib/editor/page_edit_flow.dart:62–64`、`app/lib/annotations/annotation_flow.dart:43–46`、`app/lib/forms/form_flow.dart:35–38`。
- **新規作成とスキャン**　白紙 PDF、画像→PDF（カメラスキャンを含む）、結合は作成結果を開く導線を持つ。スキャンは画像変換画面へ合流し、iOS のカメラ権限拒否には設定導線がある。PDF→画像はキャンセル可能な書き出し処理を持つ。根拠 `app/lib/ui/app.dart:290–324`、`app/lib/conversion/image_pdf_page.dart:40–94`、`app/lib/conversion/blank_pdf_dialog.dart:153–159`、`app/lib/conversion/image_export_dialog.dart:95–142`。
- **広告・購入と閲覧、画面設定**　広告スロットはホームの階層に置き、購入状態が広告削除になると領域を外す。確認した閲覧・編集経路に購入条件はない。ホーム・閲覧ツールバーは設定経由でカスタマイズでき、閲覧ツールバーには狭幅時のメニューがある。320dp・文字 200% のホーム・閲覧・履歴・ライブラリ・購入・カスタマイズのウィジェットテスト定義を確認した。根拠 `app/lib/ui/app.dart:793–831`、`app/lib/ui/app.dart:999–1014`、`app/lib/purchase/purchase_controller.dart:348–377`、`app/lib/ui/reader_toolbar.dart:775–835`、`app/test/accessibility_test.dart:96–284`。
