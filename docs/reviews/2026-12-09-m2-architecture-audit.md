> 実施: Codex（読み取り専用）、レビュー: Claude。対象 develop 828f698 / feat/m2-safety f6035ed（2026-12-09）。指摘の対応状況は docs/PROGRESS.md で追跡。

# PDF のアプリ — M2 読み取り専用監査

**M2 のページ編集は Rust に実装済みです。M2 完了判定で優先すべきなのは、編集結果を PDFium で確認してから原本へ反映する経路と、Android SAF の中断復旧です。** `feat/m2-safety` は Rust の保存前検証とローカルファイルの復旧を強化します。モバイルの書き戻しと起動時の復旧 UI には追加の統合作業が必要です。

監査対象は `develop` の `828f698` と `feat/m2-safety` の `f6035ed` です。両者の merge-base は `828f698` でした。以下の `safety:` 付き根拠は後者の worktree を指します。末尾の指示を優先し、`cargo test -p engine_lopdf` は**未実行**です。Flutter の実行・ファイルの書き込みも行っていません。テスト件数はソース上の `#[test]` の集計です。工数は実装とレビュー用テストを含む概算です。

## 1. Rust Core の構成と公開 API

### 事実

| 範囲 | モジュールと公開 API | develop のテスト数 |
|---|---|---:|
| `pdfapp_core` | `editor` は `PdfEditor`、`EditError`、`BlankPageSize` を公開。`history` は SQLite の `HistoryStore` と履歴・最近の文書・検索条件型を公開。`session` は `DocumentSession`、`SessionRegistry`、`WriteGuard` による共有・単一書き込み・世代管理を提供。`storage` は `atomic_save`、`atomic_save_with`、`recover` を公開。根拠は `core/crates/pdfapp_core/src/lib.rs:6–9`、`editor.rs:8–67`、`history.rs:16–76,101–411`、`session.rs:19–166`、`storage.rs:133–236`。 | 18。`history` 8、`session` 4、`storage` 6。履歴の性能計測 1 件は既定で除外。根拠は同 crate の `history.rs:509–793`、`session.rs:175–247`、`storage.rs:241–342`。 |
| `engine_lopdf` | `lib` は `LopdfEditor::open/from_bytes` と `PdfEditor` 実装を公開。内部の `page_tree` はページツリー・継承属性・参照を検査し、`page_removal` は削除に伴う参照を整理。根拠は `core/crates/engine_lopdf/src/lib.rs:3–59,205–333`、`page_tree.rs:29–136,205–221`、`page_removal.rs:11–146`。 | 統合テスト 9。300 ページ計測 1 件は既定で除外。根拠は `core/crates/engine_lopdf/tests/page_editing.rs:96–399`。 |
| `rust_lib_pdf_no_app` | `app/rust` の FRB 用 `cdylib` / `staticlib`。`core_api` は初期化・情報・試験画像・汎用保存・復旧の公開関数 5 個。`editor_api` は opaque な `EditorSession` の公開メソッド 8 個と `merge_pdfs`。`history_api` は履歴の記録・検索・ページング・設定・保持期間などの公開関数 21 個と DTO 4 型。根拠は `app/rust/Cargo.toml:1–14`、`app/rust/src/api/mod.rs:1–3`、`core_api.rs:11–58`、`editor_api.rs:8–74`、`history_api.rs:21–226`。 | `app/rust` 内に `#[test]` 0 件。 |

### 評価

エンジン差し替えの境界は明確です。一方、M2 の `EditorSession` が使う排他はそのセッション内の `Mutex<LopdfEditor>` です。同一原本への複数セッションの保存を `SessionRegistry` の書き込みトークンで制御する設計は、M2 の呼び出し経路には接続されていません。設計書のジョブキューと共通タイルキャッシュも、現行 core の公開モジュールとは区別が必要です。根拠は `app/rust/src/api/editor_api.rs:8–18,50–56`、`core/crates/pdfapp_core/src/lib.rs:6–9`、`docs/ARCHITECTURE.md:15–24,29–39`。

### 推奨

- **中・半日〜1日** — 設計書に現行の排他と保存境界を記録する。同一原本を複数ビューから開くケースは、セッション設計の変更に先立って実際の保存経路で確認する。

## 2. M2 のページ編集と Dart 側の責務

### 事実

- 回転角の検証と `/Rotate` 更新、削除と参照整理、並べ替え、隣接ページに合わせた白紙の挿入、抽出、結合、PDF のシリアライズは Rust が行います。ページ位置は現在の順序で 0 始まりです。並べ替えは全ページ分の順列を要求し、範囲外と重複は Rust が拒否します。`core/crates/pdfapp_core/src/editor.rs:39–67`、`core/crates/engine_lopdf/src/lib.rs:60–85,205–333`
- Dart は `PageHistory` で選択・ドラッグ結果・回転プレビュー・白紙の見かけ・Undo/Redo を管理します。ここには順列の生成、削除後のリスト更新、白紙の隣接ページ選択、元の閲覧位置の再計算が実際にあります。保存時は操作列を FRB に順番に渡します。`app/lib/editor/page_history.dart:13–44,70–140`、`app/lib/editor/page_edit_files.dart:41–63`
- Dart の PDF バイト入出力は原本のストリームコピーなど、ファイルの受け渡しです。サムネイルは pdfrx で入力スナップショットを表示し、結合順は UI で決めて Rust に渡します。`app/lib/editor/page_edit_flow.dart:21–78,155–168,202–215`

### 評価

`app/lib/editor/` に PDF 辞書・xref・コンテンツストリームを変更するコードは確認できませんでした。二重化しているのは、操作後のページ順・回転・白紙サイズの**プレビュー用の計算**です。操作を積み重ねたときに、同じインデックスが Dart のプレビューと Rust の保存結果で同じページを指すことが重要です。

### 推奨

- **中・1〜2日** — 並べ替え→回転→白紙挿入→Undo/Redo→抽出を一つの操作列として試し、プレビューの順序・向き・白紙サイズと再オープンした PDF を照合する。現行の責務分担でこの一致を確認する。

## 3. Rust に移す利点がある処理

### 事実

- 編集操作の再生は Dart から 1 操作ずつ FRB を呼びます。Undo スタックは操作前後のページリストを保持します。`app/lib/editor/page_edit_files.dart:41–62`、`app/lib/editor/page_history.dart:70,110–135`
- サムネイル・選択・閲覧位置は Flutter 側にあり、ピッカー・権限・書き戻しは FileAccess が OS 側へ委譲します。ホーム設定とワークスペースも Dart で永続化されています。`app/lib/editor/page_edit_flow.dart:43–78`、`app/lib/editor/page_organizer.dart:55–94`、`app/lib/platform/file_access.dart:47–108`、`app/lib/home/settings_store.dart:90–100`、`app/lib/workspace/workspace_store.dart:76–82`

### 評価

| 処理 | 判断と理由 |
|---|---|
| 保存用の操作列の適用 | **一括化の候補。** Rust で操作列を検証してから保存する API にすると、同じ入力で失敗時の振る舞いをテストでき、将来の別フロントエンドや復旧でも再利用できます。推測として FRB 往復も減りますが、現時点の性能効果は未計測です。 |
| 復旧に必要な編集ログ | **再起動後に未保存編集まで復元する要件を採る場合に価値あり。** 操作形式・入力世代・再生ルールを Rust 側で共通化できます。選択、ドラッグ中の表示、ダイアログなどの UI 状態は Dart に置くのが自然です。 |
| ピッカー、SAF、iOS ブックマーク・調整、pdfrx 描画 | **既存の層に置く。** OS の権限・ライフサイクルと PDFium の所有経路を維持できます。 |
| ファイル名整形、閲覧位置の表示、ホーム・ワークスペース設定 | **現状維持。** この監査で、移植コストを上回る性能・正確性の利点は確認できませんでした。 |

### 推奨

- **中・2〜4日** — 復旧での再利用が必要になった時点、または大きな操作列で FRB の負荷が計測された時点で、保存用の一括 API を実装する。UI からは同じ操作列を渡せるようにする。

## 4. OSS の選択的再利用

### 事実

| OSS | 採用範囲と文書の一致 |
|---|---|
| pdfrx / PDFium | `pdfrx 3.5.0` を Flutter に固定。ページ整理のプレビューも pdfrx 経由です。PDFium の所有者を pdfrx に限定する ADR-0003 と本番の依存方向が一致します。`app/pubspec.yaml:40–41`、`app/lib/editor/page_edit_flow.dart:43–68`、`docs/adr/0003-render-engine.md:20–21` |
| lopdf | `0.48.0` を既定 feature 無効で `engine_lopdf` に限定し、アプリは `PdfEditor` 境界を使います。再利用台帳 R2 と ADR-0004 に一致します。`core/crates/engine_lopdf/Cargo.toml:13–15`、`app/rust/src/api/editor_api.rs:4–5,20–47`、`docs/OSS_RESEARCH.md:74–82`、`docs/adr/0004-structure-editing-library.md:20–24` |
| rusqlite | `0.41` を `bundled` / `functions` 付きで SQLite 閲覧履歴に採用。進捗には記載済みですが、OSS 再利用台帳には項目がありません。`core/crates/pdfapp_core/Cargo.toml:13–15`、`core/crates/pdfapp_core/src/history.rs:63–98,433–482`、`docs/PROGRESS.md:23`、`docs/OSS_RESEARCH.md:74–86` |
| flutter_rust_bridge | Rust/Dart とも `2.13.0`。公開 API を `app/rust/src/api/` に置く方針と一致します。台帳 R1/R5 の「未検証」は、進捗文書に記録された P01/P03 の実施状況とずれています。今回 CI を再実行していません。`app/rust/Cargo.toml:11–14`、`app/pubspec.yaml:40–41`、`docs/adr/0005-flutter-rust-bridge.md:14–15`、`docs/OSS_RESEARCH.md:78–82`、`docs/PROGRESS.md:18–21` |

ライセンス方針は Apache-2.0、依存・同梱物の通知、部分取り込み時の出典記録を要求します。リポジトリに `cargo-deny` 設定、同梱一覧生成、CI の最新性検査があります。Android/iOS の PDFium 配布アーカイブと同梱ライセンス原文の照合は進捗上の残件です。`docs/LICENSE_POLICY.md:5–35`、`core/deny.toml:7–29`、`tool/gen_third_party_licenses.py:5–7,97–112`、`.github/workflows/flutter.yml:35`、`docs/PROGRESS.md:45`

### 評価

既存の構成を使って、しおり・宛先・注釈の構造処理は lopdf アダプターで拡張でき、描画の互換性は pdfrx で確認できます。独立した構造検査は qpdf の CI 利用が比較候補です。フォームの値・外観生成は `pdf_oxide` の API と `pdfcraft` の実装が調査候補です。いずれもリポジトリの調査記録に基づく候補で、今回の監査では上流ソースやモバイル適合性を再検証していません。`docs/OSS_RESEARCH.md:55–71`、`docs/adr/0004-structure-editing-library.md:20–29`

### 推奨

- **中・1〜2日** — CI で qpdf による独立検査を小規模な生成コーパスに適用し、lopdf と pdfrx で得られる結果との差を確認する。
- **中・2〜4日** — M3 でフォーム・注釈を扱う前に、しおりと宛先の再マップは既存アダプターで試し、フォーム外観生成だけを候補 OSS と比較する。部分取り込み時は出典とライセンスを記録する。
- **低・半日〜1日** — 台帳に rusqlite と P01/P03 の証跡を追記し、配布用 PDFium の通知を照合する。

## 5. 保存後の PDF 構造検証と原本保護

### 事実

| 経路 | develop 時点 | feat/m2-safety 統合後 |
|---|---|---|
| Rust のファイル保存 | `storage::atomic_save` は同じディレクトリに書き出して同期・検証し、原本を `.pdfapp-bak` へ退避してから出力を原本名に変更します。2 回の rename の間は原本名が一時的に消えます。`recover(target)` は原本が欠けている場合にバックアップを戻せます。`core/crates/pdfapp_core/src/storage.rs:142–235` | `LopdfEditor::save` は `recovery::save` に切り替わります。同じディレクトリのステージを同期・検証し、候補と既存ファイルのバックアップを記録してから直接置換します。`prepared` / `complete` を使い、未完了置換では現在値が候補と一致する場合にロールバックします。`safety: core/crates/engine_lopdf/src/lib.rs:365–385`、`core/crates/pdfapp_core/src/recovery.rs:125–155,271–346` |
| 構造検証 | 出力の再読込は lopdf の strict モード。暗号化と xref 修復を要する文書を拒否し、ページツリー・件数・トレーラーから到達可能な参照を検査します。`core/crates/engine_lopdf/src/lib.rs:316–351`、`page_tree.rs:29–136,205–221` | xref の通常エントリのオフセット・番号・世代、ロード済みオブジェクトの存在、到達不能オブジェクトを含む参照を検査。しおり、リンク、名前付き宛先、ローカル `GoTo`、AcroForm の意味検査を追加します。`safety: core/crates/engine_lopdf/src/lib.rs:404–457`、`page_tree.rs:205–225`、`validation.rs:57–278` |
| 作業コピーと復旧 | Dart が整理開始時の一時スナップショットを作り、Undo/Redo はメモリに保持。上書きは Rust で `edited.pdf` を作った後、スナップショットを `expectedOriginal` として FileAccess に渡します。`app/lib/editor/page_edit_flow.dart:21–40,80–93,130–139`、`app/lib/editor/page_history.dart:110–135` | Rust でも独立コピーを作成しますが、読み込み後に削除します。永続ジャーナルが保持するのは**保存処理の候補と直前状態**です。復旧・破棄 API は追加済みで、差分には Dart 呼び出し、起動時スキャン、生成済み FRB バインディングの更新がありません。`safety: core/crates/pdfapp_core/src/recovery.rs:9–29,51–63,195–244`、`app/rust/src/api/editor_api.rs:100–166` |
| Android FileAccess | `file://` は原本照合後、同期・SHA-256 と長さの確認を済ませたステージを rename。SAF は URI ごとのアプリ内バックアップを作り、原本スナップショットと照合してから `wt` で書き込み、プロバイダから再読込して SHA-256 と長さを確認。失敗時や次の復旧呼び出しでバックアップを書き戻します。`app/android/app/src/main/kotlin/jp/pdfnoapp/app/FileAccessChannel.kt:102–107,325–424` | FileAccess のコードは同一です。Rust ジャーナルの対象は Rust に渡した出力パスで、SAF URI の書き戻しはその外側にあります。`app/lib/editor/page_edit_flow.dart:80–93` |
| iOS FileAccess | ブックマークからアクセスし、原本 SHA-256 を照合。スコープ付き URL では `NSFileCoordinator` の `.forReplacing` 内で `replaceItemAt`、ローカルでは rename。同期後に SHA-256 を照合する対象はステージです。置換後の再読込と、アプリ独自のバックアップ復旧はありません。`app/ios/Runner/AppDelegate.swift:118–127,267–296,335–412` | iOS コードも同一です。Rust の復旧 API はブックマーク先への置換を管理しません。 |

### 評価

- **PDFium による公開前検証がない。** 整理画面の pdfrx オープンは入力のプレビューです。出力を原本へ反映する前の PDFium オープン・描画は両ブランチの本番経路にありません。safety の Windows 専用テストは別プロセスで白紙 PDF を開いてページ数を確認するもので、既定で除外され、描画も行いません。`app/lib/editor/page_edit_flow.dart:43–50,80–120`、`safety: core/crates/engine_lopdf/tests/page_editing.rs:710–766`
- **Android SAF 復旧が後続の編集を上書きし得る。** `recover` はバックアップがあれば現在の URI 内容を照合せずに復元します。コードからの推測として、書き込み成功後・バックアップ削除前に終了した場合は成功結果を巻き戻し、その間に他アプリが保存した場合は外部更新も上書きし得ます。原本照合から `wt` 開始までの競合窓も残ります。safety の Rust 側の候補比較は、この経路に適用されません。`FileAccessChannel.kt:341–375,405–411`
- **iOS と Android ローカル経路の検証は置換前まで。** ステージの一致は確認できます。置換後にプロバイダが返す内容や実機での強制終了耐性は未検証です。`AppDelegate.swift:379–412`、`FileAccessChannel.kt:333–339,386–399`、`docs/REAL_DEVICE_CHECKLIST.md:10–11`
- **safety の復旧対象は保存段階に限られる。** `prepared` より前の中断では候補を返さず、保存前の Undo/Redo ログも残りません。モバイルの保存パスから推定する作業領域と `recover_pdf_saves(None)` の一時領域は異なる場合があるため、起動時に同じ領域を明示してスキャンする必要があります。また、Rust の保存前に編集開始時のハッシュで対象を比較する処理はなく、Rust のロールバック時の比較と FileAccess の原本変更検知は別の保護です。`safety: core/crates/pdfapp_core/src/recovery.rs:125–155,271–346`、`app/rust/src/api/editor_api.rs:105–165`
- **全書き出しは継続します。** develop では署名済み PDF を明示的に拒否する処理がなく、全書き出しで元の署名対象バイト列を維持できません。safety は `/Type /Sig` と `/ByteRange` を持つ辞書を検出して編集用オープンを拒否します。これは暗号学的検証、認証署名の権限制約判定、増分保存による署名維持を含みません。`core/crates/engine_lopdf/src/lib.rs:27–58,316–330`、`safety: core/crates/engine_lopdf/src/lib.rs:51–55,365–378`、`validation.rs:47–55`
- **構造検査と描画・機能の同等性には差がある。** safety でも圧縮 xref はロード済みオブジェクトの存在確認が中心です。到達可能性や宛先が正しくても、コンテンツの描画、フォーム外観、タグの読み順まで一致する保証はありません。`safety: core/crates/engine_lopdf/src/lib.rs:423–457`、`validation.rs:57–135,228–278`

### 推奨

- **高・2〜4日** — 上書き・別名保存・抽出・結合で、公開前の候補を pdfrx で開き、ページ数と少なくとも 1 ページの描画を確認する。失敗時は原本への反映を止める。
- **高・3〜5日** — SAF の復旧に元データ・候補の指紋と完了状態を記録し、現在値が異なる場合は自動復元を避ける。強制終了と他アプリ更新を実機で確認する。
- **高・2〜4日** — safety の FRB を再生成し、アプリ専用の永続作業領域を明示して起動時スキャンと復旧候補の提示・破棄を接続する。署名検出時の説明も UI に出す。

## 6. ページ編集での文書機能の保持とテスト範囲

### 事実

回転・削除・並べ替え・白紙挿入は既存文書を更新します。抽出・結合は新しい Catalog とページツリーを作り、ページと参照リソースをコピーする際に `Annots`、`StructParents`、`B`、`AA` を落とします。safety はこの投影方式を継続します。`core/crates/engine_lopdf/src/lib.rs:88–169,205–313`、`safety: core/crates/engine_lopdf/src/lib.rs:112–203,349–362`

| 項目 | develop のテスト・実装で確認できる範囲 | safety 統合後の追加保証と残る未検証 |
|---|---|---|
| しおり | Catalog の `Outlines` と残存ページ宛先を保持し、削除先へのアクションを除去。抽出ではアウトラインを落とすテストあり。`page_editing.rs:367–395,545–556` | 不在の宛先を持つしおりを拒否。深い階層での `Count` や前後リンクの整合、抽出・結合での保持は未検証。`safety: validation.rs:74–97`、`page_editing.rs:653–663,686–705` |
| 注釈 | 残存ページ上のリンク・Widget を検査するフィクスチャあり。削除ページの注釈を整理し、抽出・結合では `Annots` を落とす。`page_removal.rs:16–52`、`lib.rs:136–146`、`page_editing.rs:550–589` | 注釈配列の辞書と Link 宛先を検査。コメント、返信、外観、座標、回転後の表示は未検証。`safety: validation.rs:98–112` |
| フォーム | `AcroForm` 参照、残存 `Fields` / `Kids` / Widget の `/P` を確認。削除した Widget とフィールドを除去。抽出・結合ではフォームを引き継がない。`page_editing.rs:546–549,573–589`、`lib.rs:88–146` | フィールドツリーの多重参照・循環、`Parent`、`/P`、`CO` を検査。値、外観、入力・計算の動作、XFA は未検証。`safety: validation.rs:228–278`、`page_editing.rs:675–705` |
| リンク | 生存先は維持し、削除先の宛先を除去する例を検査。抽出ではページ間リンクも落とす。`page_editing.rs:367–395,550–559` | 不正なローカルリンクを拒否。実際のビューアでのクリック、外部リンクの動作、抽出・結合時の再マップは未検証。`safety: validation.rs:98–130`、`page_editing.rs:664–669,686–705` |
| 名前付き宛先 | `Names/Dests` と旧式 `Dests` の削除先除去・生存先保持を確認。新規 Catalog へは移植しない。`page_editing.rs:560–572`、`lib.rs:88–109` | 名前解決とページツリー所属を検査。複雑な名前ツリーの動作、結合時の名前衝突・再マップは未検証。`safety: validation.rs:144–224`、`page_editing.rs:671–673` |
| ページラベル | ページ位置の変更に伴う再計算は未実装。並べ替え・削除・挿入後にラベルが意図したページを指す保証はない。`docs/ARCHITECTURE.md:64` | 安全保存の検査対象にラベルの意味検証はなく、表紙・ローマ数字・番号の振り直しは未検証。`safety: validation.rs:57–135` |
| 構造タグ | `StructTreeRoot` の参照保持だけをアサート。`ParentTree`、MCID、読み順は未検証。抽出・結合では `StructParents` を削除する。`page_editing.rs:548`、`lib.rs:136–146` | 構造タグの意味検証の追加はありません。タグのポインタが解決できても、支援技術で正しい順に読めるかは未検証です。`safety: validation.rs:57–135` |
| デジタル署名 | 増分更新履歴のある入力を全書き出しして、編集後のページ属性を確認するテストあり。署名維持のテストはありません。`page_editing.rs:345–363`、`lib.rs:316–333` | 模擬署名辞書の検出、構造検査での読み込み、編集拒否を確認するテストを追加。実署名の検証、DocMDP、署名の維持は未検証。`safety: page_editing.rs:619–641`、`validation.rs:47–55` |
| 埋め込みファイル | 専用テストなし。通常編集は既存 Catalog を使う一方、抽出・結合は元の `EmbeddedFiles` 名前ツリーを新 Catalog へ移植しない。`lib.rs:31–58,88–169`、`page_editing.rs:399–591` | 添付バイトの同一性、ファイル添付注釈や `/AF` の関連は未検証。`safety: validation.rs:57–135` |
| オプショナルコンテンツ | 専用テストなし。ページの参照リソースはコピーする一方、新 Catalog に元の `/OCProperties` は移植しない。推測として、抽出・結合後にレイヤーの既定表示が変わり得る。`lib.rs:88–109,132–168` | OCG の設定、表示状態、ビューアでの切替は未検証。`safety: validation.rs:57–135` |

表の `lib.rs`、`page_tree.rs`、`page_removal.rs`、`validation.rs` は `core/crates/engine_lopdf/src/`、`page_editing.rs` は同 crate の `tests/` 配下です。

**`cargo test -p engine_lopdf` の結果は未実行です。** ソース上では develop に 9 件、うち既定で除外 1 件。safety は Windows で 13 件、うち除外 2 件、非 Windows で 12 件、うち除外 1 件です。主な追加は白紙 PDF の寸法・件数、署名検出と編集拒否、不正な宛先・フォーム・参照の拒否、Windows の PDFium オープンです。`safety: core/crates/engine_lopdf/tests/page_editing.rs:320–322,594–766`

safety の `pdfapp_core` には保存中断 1,000 ケースと外部更新を保護するテストが追加され、ソース上は計 20 件です。中断はチェックポイントのエラー注入で模擬しており、実プロセス終了や実機プロバイダの復旧は未検証です。`safety: core/crates/pdfapp_core/src/recovery.rs:379–506`

### 評価

生成フィクスチャは、ページ順・回転・幾何情報、結合時のリソース分離、代表的な宛先とフォーム参照の整理を確認できる構成です。抽出・結合での情報欠落は実装から確定でき、保存後も同じ意味・見た目で使えるかは文書機能ごとに追加検証が必要です。特に、参照が有効なまま意味が変わるページラベル・構造タグ・レイヤーは、一般的な参照検査では判定できません。

### 推奨

- **高・2〜4日** — 通常編集・抽出・結合ごとの保持仕様を明文化し、失われる情報を保存前に伝える。署名 PDF の拒否と原本のバイト同一性を CI で確認する。
- **中・3〜6日** — 残存ページへの内部リンクと名前付き宛先の再マップ、ページラベルの再計算を実装する。フォーム、タグ、添付、OCG はそれぞれ独立した生成フィクスチャで保持範囲を確認する。

## M2 完了・M3 着手前の優先項目

1. **高・3〜5日** — Android SAF の復旧を現在値と完了状態に基づく処理に変更し、成功直後の強制終了と外部更新をまたぐケースを実機で検証する。
2. **高・2〜4日** — 出力を公開する前に、既存の pdfrx 経路で開き、ページ数と描画を確認する。
3. **高・2〜4日** — safety を統合し、FRB を再生成する。永続作業領域の指定、起動時スキャン、復旧候補の提示・破棄、署名エラー表示を接続する。
4. **高・2〜4日** — 署名・フォーム・添付などの保持仕様を操作別に決め、情報が落ちる出力は事前に案内する。
5. **高・2〜4日** — CI で `cargo test -p engine_lopdf` と core の復旧テストを実行する。実機ではピッカー、再起動、原本変更、書き戻し、強制終了を Android/iOS の対象プロバイダで確認する。
6. **中・3〜6日** — 抽出・結合の内部リンクと名前付き宛先、ページ編集後のページラベルを実装・検証する。
7. **中・1〜2日** — Dart のプレビューと Rust の保存結果を、Undo/Redo を含む混合操作列で照合する。
8. **中・1〜2日** — 独立した構造検査を CI で比較し、タグ・フォーム外観・添付・OCG のフィクスチャを整備する順序を決める。