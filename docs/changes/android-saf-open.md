## ARCHITECTURE
「ファイルアクセス」の Android の読み取りを次のように改める（#257）。
- SAF の `content://` URI は `openFileDescriptor(uri, "r")` で開く。PDFium はパスで開くため、`/proc/self/fd/N` を開き直せる場合だけ、そのパスをそのまま渡す（コピーなし）。
- Android 11 以降の共有ストレージ（FUSE）では、`/proc/self/fd/N` を開き直すと、このアプリの UID で改めてアクセスを確認される。そのため、他のアプリが Download などに保存した PDF ではこれが拒否される。開き直せない場合や、クラウドのプロバイダがパイプを返した場合は、プロバイダの記述子から読み、アプリ専用の `cache/open-copies/<handleId>.pdf` にコピーしてそのパスを渡す。コピーは `close` で削除し、残ったものは 1 日経過後に起動時に削除する。
- ストレージ権限は追加しない。`documentKey` は `content://` URI のままなので、書き戻し・履歴・再起動後の再オープンは元の URI に対して行う。
- `isAccessible` は記述子を開けるかだけを確認する。

## REAL_DEVICE
- Android 実機で、ブラウザなど他のアプリが Download に保存した PDF をシステムのファイル選択画面から開き、表示・注釈の上書き保存・アプリ再起動後の再オープンを確認する。
- Google ドライブなどクラウドのプロバイダから選んだ PDF が開けることを確認する。
