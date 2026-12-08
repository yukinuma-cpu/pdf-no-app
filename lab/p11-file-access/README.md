# P11: 閲覧履歴とファイルアクセス権限 — 調査メモと方針（2026-12-09）

状態: **調査・設計段階（実機未検証）**

## 問題
履歴から「以前のPDFをすぐ開く」には、アプリ再起動後もそのファイルにアクセスできる必要がある。
P03 の試作は file_picker の既定（Android: アプリのキャッシュへコピーしたパスを返す）を使っており、
- キャッシュは OS に消されうる
- 原本ではなくコピーを編集・保存してしまう（原本保護の意味が変わる）
ため、履歴・上書き保存の要件を満たさない。

## ソースで確認したこと
- file_picker 13.6.0 の Android 実装（android_file_picker 2.4.0）に `AndroidSAFOptions(grant: lifetime, accessMode: readWrite, persistGrant: true, copyToCache: false)` があり、`takePersistableUriPermission` を呼ぶ（`FileUtils.kt`）。`copyToCache: false` では `content://` URI が返り、`path` は null。プラグインは URI を読まないため、読み書きは ContentResolver 経由で自前実装が必要（`file_picker_android_options.dart` のドキュメントコメント）。
- iOS（file_picker_darwin 2.7.0）のセキュリティスコープ付きブックマーク保存 API は確認できなかった → 自前の Swift 実装が必要（未確認事項として継続調査）。

## 方針（案）
| OS | 開く | 履歴キー（documentKey） | 再オープン | 保存 |
|---|---|---|---|---|
| Android | SAF `ACTION_OPEN_DOCUMENT`、永続 URI 権限（lifetime, readWrite） | `content://` URI 文字列 | Kotlin で `openFileDescriptor(uri, "r")` → `/proc/self/fd/N` パスを pdfrx / Rust に渡す（コピー不要） | 作業ファイル（アプリ領域）に書き出し→検証→`"wt"` で URI へ書き戻し→再読込で検証。書き戻し前の原本はアプリ領域にバックアップを残し、失敗時に復元（content URI はアトミック rename 不可のため） |
| iOS | `UIDocumentPickerViewController`（asCopy: false） | security-scoped bookmark の識別子（bookmark データは SQLite に保存） | bookmark を解決→`startAccessingSecurityScopedResource`→パスを渡す | NSFileCoordinator 経由で同一ボリューム一時ファイル→`replaceItemAt`（アトミック） |
| 共通 | — | — | 権限喪失・ファイル移動時は「再選択」を促す UI | Rust `pdfapp_core::storage` を使える経路（デスクトップ・iOS）では共用 |

## 合格基準（POC_PLAN P11 より）
- 再起動後に履歴から再オープンできる（Android/iOS 実機）
- 権限喪失時に分かりやすく再選択を促す
- 1万件の履歴でカレンダー/時系列表示 ≤ 100ms（Rust 側ストアは `feat/history` で実装・計測中）

## 次の作業
1. Kotlin: `openFd(uri)`、`persistedUris()`、`writeBack(uri, workPath)` の platform channel
2. Swift: bookmark 作成・解決・アクセス開始/終了、coordinated replace
3. CI のエミュレータ/シミュレータでの自動テスト（ピッカー UI は自動化しにくいため、テスト用に既知 URI を作る経路を用意）
4. 実機での再起動後再オープン確認（オーナーの実機操作が必要）
