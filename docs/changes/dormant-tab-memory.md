# 非表示タブのメモリ解放（#185、D-019 (3)(4)）

## 調査

アプリと、ロックファイルで固定した [pdfrx 3.5.0](https://pub.dev/packages/pdfrx/versions/3.5.0) / [pdfrx_engine 0.10.6](https://pub.dev/packages/pdfrx_engine/versions/0.10.6) のソースを確認した。

| リソース | 変更前の休眠で解放されるもの・残るもの | #185 の変更 |
| --- | --- | --- |
| `PdfViewer` のページ画像 | `Workspace.visibleViewIds` から外れたビューはアンマウントされる。pdfrx の `_PdfViewerState.dispose` は処理中の描画をキャンセルし、ページ全体・部分描画・拡大鏡の画像を破棄する。表示が続く分割・フローティングの先読み画像は残る。 | 休眠フレームの終了後、表示を続けるビューでも可視領域外の画像などを `releaseCachedResources` で解放する。OS のメモリ警告でも同じ処理を行う。 |
| `PdfDocument` と PDFium | 同じファイルパス・パスワード管理オブジェクト・リビジョンのビューは `PdfDocumentRefKey` を共有する。最後のリスナーと `useDocument` などの追加参照が外れると `PdfDocumentListenable._releaseIfNoRefs` がキャッシュを除去して自動破棄する。ネイティブ側の `_PdfDocumentPdfium.dispose` はワーカーで `FPDF_CloseDocument` を実行する。他のビューが使用中なら文書・PDFium ハンドルは残る。 | 共有ローダーが個別ビューの State を参照しないようにする。文書の寿命は pdfrx の共有参照に委ねる。 |
| テキスト検索・選択 | `_DocumentViewState.dispose` → `_PdfReader.dispose` → `PdfTextSearcher.dispose` で進行中の検索、結果、検索用キャッシュを破棄する。ビュー固有の選択用データも破棄される。閲覧中の兄弟ビューは独立して検索できる。 | キャッシュ整理では残ったビューの可視領域と選択に必要なテキストを保ち、不要な選択索引・セマンティクス・リンクのキャッシュを整理する。 |
| サムネイル | ワークスペースのタブにはサムネイルがない。ページ整理などの `PdfPageView` は個別に `RawImage` を持ち、アンマウント時に破棄する。ページ整理のプレビュー文書は編集フローが所有し、フローの終了時に破棄する。 | 編集画面とそのプレビューは休眠対象外。 |
| Rust の `DocumentSession` と編集状態 | `core` の `SessionRegistry` は弱参照で `DocumentSession` を索引し、最後の `Arc` がなくなるまで共有する。現在の Flutter 閲覧経路はこの型を FRB 経由で生成せず、`WorkspaceDocuments` / `DocumentOpener` でファイルアクセスを共有し、pdfrx が描画文書を共有する。注釈・フォームの Rust セッション、ページ履歴、自動保存は各編集フローが所有する。 | タブの休眠では編集ルート、セッション、ファイルアクセス、自動保存を維持する。 |
| Flutter の `PaintingBinding.imageCache` | Flutter の `ImageProvider` 用のグローバルキャッシュ。タブを隠しても個別にはクリアされない。pdfrx のページビットマップや `PdfPageView` の `RawImage` は別管理。Flutter はメモリ警告時に通常のキャッシュをクリアする。 | ワークスペースの `didHaveMemoryPressure` でライブ画像の追跡もクリアする。マウント中の画像ストリームは自身の参照を保持する。 |

## ARCHITECTURE

§3「P04 閲覧ビューの休眠」に反映する。ビューのアンマウント前に最終位置を取り込み、`ViewState` にページ・倍率・ページ基準の表示領域原点を保存する。従来の保存データはページと倍率から復元する。タブの順序、分割、フローティング、選択中のタブはワークスペースモデルで保持する。編集フローと自動保存はビューアのキャッシュ整理とは独立して動作する。

## REAL_DEVICE

- 300 ページの合成 PDF を 10 タブで開き、従来の `ten_tabs_rss_bytes` と、休眠確認後の `ten_tabs_dormant_rss_bytes` を記録する。追加指標は、マウント済みビューアが 1 個で、最初に表示した別文書のリスナー参照が解放された後の RSS。従来の指標の時点でも休眠は起こり得るため、効果は同等条件の変更前ビルドと比較する。端末・ビルド種別・測定回ごとの値を記録する。
- Android と iOS で OS のメモリ警告後も閲覧位置、分割・フローティング、編集中の内容が保たれ、保存できることを確認する。
