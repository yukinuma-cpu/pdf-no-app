# アーキテクチャ（ARCHITECTURE）

最終更新: 2026-12-09 / 状態: **草案**。エンジン選定（ADR-0003〜0005）が確定するまで、具体ライブラリ名は「候補」。

## 1. 全体像

```
┌──────────────────────── Flutter (Dart) : app/ ────────────────────────┐
│ UI層: Home / Workspace(タブ・分割・フローティング) / Viewer / Editor   │
│ 状態層: WorkspaceState, ViewState(ページ・倍率・スクロール: ビューごと) │
│ サービス層(抽象): DocumentService, RenderService, HistoryRepository … │
│ アダプター: engine_bridge (FFI 呼び出し), platform channels          │
└───────────────┬──────────────────────────────────┬────────────────────┘
                │ FFI (flutter_rust_bridge 候補)    │ Platform channel
┌───────────────▼─────────── Rust : core/ ───┐  ┌──▼─ Kotlin / Swift ──────┐
│ pdfapp_core（公開API・ジョブ管理）           │  │ ファイル権限(SAF/        │
│  ├ session: DocumentSession レジストリ       │  │  security-scoped)        │
│  ├ jobs: 優先度付きキュー・キャンセル         │  │ スキャン・OCR(OS標準)    │
│  ├ cache: タイルキャッシュ(LRU, 一元管理)     │  │ 広告SDK・課金・印刷      │
│  ├ storage: 作業コピー・アトミック保存・復元   │  │ マルチウィンドウ         │
│  └ engine: trait PdfRenderer / PdfEditor     │  └──────────────────────────┘
│      ├ adapter_pdfium (候補)                 │
│      ├ adapter_hayro  (候補)                 │
│      └ adapter_lopdf  (候補・構造編集)        │
└──────────────────────────────────────────────┘
永続化: SQLite（履歴・設定・ワークスペース・ホーム構成）
```

## 2. 設計原則
1. **エンジンはアダプター越しにのみ使う**。アプリ・コアのロジックは `PdfRenderer` / `PdfEditor` trait に依存する。
2. **PDFium の所有者は一つ**。PDFium はスレッドセーフでないため、プロセス内で PDFium を呼ぶ経路を一つ（単一ワーカースレッド＋キュー）に限定する。A案（pdfrx 管理）を選ぶ場合、Rust 側は PDFium を直接呼ばない。B案の場合、Dart 側は PDFium を直接呼ばない。
3. **書き込みは一元化**。PDF への書き込みは `storage` を通す一経路のみ。複数エンジンが同じファイルへ同時に書くことを型で禁止する（`DocumentSession` が書き込みトークンを保持）。
4. **原本は直接書き換えない**。作業コピーで編集し、検証後にアトミック置換。
5. **unsafe / FFI は adapter と bridge に閉じ込める**。core の他モジュールは `#![forbid(unsafe_code)]`。

## 3. DocumentSession と複数ビュー
- `DocumentSession`: 1つのPDF（正規化されたファイル識別子ごと）につき1つ。エンジンハンドル、編集履歴（Undo/Redo）、変更世代番号 `revision` を持つ。参照カウントで共有。
- `ViewState`（Dart側）: タブ/分割ペイン/フローティングごと。`sessionId`, `page`, `zoom`, `scrollOffset`, `rotationOverride` を持つ。
- 編集は session の `revision` を進め、全ビューは revision 変化を購読して再描画（タイルキャッシュのキーに revision を含める）。

### P04 閲覧ビューの休眠

`Workspace.visibleViewIds` が各分割ペインと最小化されていないフローティングのアクティブタブを選ぶ。非表示ビューの `PdfViewer` をアンマウントし、ビュー固有のコントローラー、検索状態、描画キャッシュを解放する。再表示時は `ViewState` のページと倍率から復元する。

全ビューが非表示でも `DocumentOpener` の読み取り参照を保持し、最後のビューを閉じた後にファイルアクセスを解放する。アンマウントで解放されるのはビューの描画リソースで、再表示には保持中のファイルパスを使う。メモリ使用量と休眠タブの復帰時間は実機項目 RD-02 で測定する。

## 4. 描画パイプライン（案）
- ページを 256〜512px タイルに分割、可視領域＋先読み範囲のみ要求。
- ジョブキューは優先度（可視 > 先読み > サムネイル > バックグラウンド）、スクロールで不要になったジョブはキャンセル。
- ズーム中は低解像度タイルを拡大表示し、確定後に高解像度へ差し替え。
- ピクセルバッファは Rust で確保し、Dart へはゼロコピー（外部型付きバッファ）で渡すことを P03 で検証。
- キャッシュはプロセス全体で 1 つ（メモリ上限は端末 RAM から算出、OSのメモリ警告で段階的に解放）。

## 5. ファイル安全性（保存シーケンス案）
1. 開く: 原本の識別子・サイズ・mtime・ハッシュ（先頭/末尾ブロック）を記録。読み取りは原本から（必要ならアプリ領域へコピー）。
2. 編集: 操作ログ（ジャーナル）を SQLite に追記。Undo/Redo もこのログから。
3. 保存: 作業ディレクトリに新ファイルを書き出し → fsync → 再パース検証（ページ数、xref、描画1ページ） → 原本へアトミック置換（同一ボリューム rename、SAF/iCloud は書き込み後検証）。
4. クラッシュ復元: 起動時に未完了ジャーナルを検出し、復元を提案。

## 6. 悪意のあるPDFへの対策
- パース・描画はタイムアウト付きワーカーで実行。メモリ上限超過時はジョブを中止。
- JavaScript は実行しない。外部リンクは確認ダイアログ。埋め込みファイルは自動で開かない。
- 依存の脆弱性は cargo-deny advisories で CI 監視。ファジング（cargo-fuzz）を adapter 層に適用（M1 以降）。

## 7. リポジトリ構成（予定）
```
app/        Flutter アプリ（android/, ios/, lib/, test/）
core/       Rust ワークスペース（crates/pdfapp_core, crates/engine_*）
lab/        PoC・ベンチ・コーパス取得スクリプト（本番コードに依存されない）
docs/       ドキュメント・ADR・レビュー
.github/    CI
```
