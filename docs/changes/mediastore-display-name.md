## ARCHITECTURE
「ファイルアクセス（Android）」に追記。外部アプリから受け取った content URI の表示名は `OpenableColumns.DISPLAY_NAME` を使う。MediaStore の URI でそれが空のとき（Android 9 でスキャナが登録したファイル）は `title` 列に MIME 型の拡張子を付けた名前を使う。

## REAL_DEVICE
- Android 9 の端末で、ファイルマネージャーから Download 内の PDF を開いたとき、タブ名とファイル名が数字の ID ではなく元のファイル名になることを確認する。