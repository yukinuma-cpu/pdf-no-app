# iOS Runner の Privacy Manifest（#182）

Runner ターゲットの Copy Bundle Resources に `PrivacyInfo.xcprivacy` を登録した。アプリ本体の `NSPrivacyTracking` は `false`、`NSPrivacyTrackingDomains` と `NSPrivacyCollectedDataTypes` は空配列とした。広告 SDK の申告は SDK 同梱のマニフェストに含まれる。

## Required Reason API の根拠

| 区分 | 理由コード | 呼び出し箇所と用途 |
| --- | --- | --- |
| User Defaults | `CA92.1` | [AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift) の ATT 要求処理（65–85 行）は `UserDefaults.standard` に要求済みフラグを保存する。同ファイルのファイルアクセス処理（261 行、`incomingDocument`、`documentPicker(_:didPickDocumentsAt:)`、`acquire`、`persistedDocumentKeys`、`forget`）はアプリ内で利用する `bm:` の書類ブックマークを保存・参照・削除する。 |
| File Timestamp | `C617.1` | [AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift) の `cleanupSharedCache` はアプリの `Caches/shared-in` 内の更新日時を `contentModificationDate` で読み、期限を過ぎたキャッシュを削除する。 `appFile` の `lstat` と `checkLocalFile` の `stat` はコンテナ内のパスや通常ファイルかどうかを検査する。Rust では [ocr_api.rs の `save_searchable_pdf`](../../app/rust/src/api/ocr_api.rs#L26) が `symlink_metadata` で OCR の出力先を検査し、[recovery.rs の `exists` と `scan`](../../core/crates/pdfapp_core/src/recovery.rs) が作業・復旧ファイルのメタデータを参照する。 |
| File Timestamp | `3B52.1` | [AppDelegate.swift](../../app/ios/Runner/AppDelegate.swift) の `documentPicker(_:didPickDocumentsAt:)` は利用者が選んだ PDF のサイズを取得し、`incomingDocument` と `copyIncoming` は利用者が共有した PDF のサイズを取得する。ブックマーク経由では `acquire` が security-scoped access を開始し、`checkedRead` が `checkFile` で通常ファイルか確認する。 `open` はアクセスを保持したままファイルパスを返し、Rust 側でも [annotations の `open_in`](../../core/crates/annotations/src/lib.rs#L71) が元ファイルを `fs::canonicalize` する。 |
| Disk Space | `E174.1` | [AppDelegate.swift の `ensureCacheSpace`](../../app/ios/Runner/AppDelegate.swift#L477) は `volumeAvailableCapacityForImportantUsage` または `attributesOfFileSystem` の `systemFreeSize` で容量を確認する。 `copyIncoming` が共有 PDF のキャッシュ作成前と各書き込み前に呼び、容量不足時は保存を中断して `insufficient_storage` を返す。 |

[Apple の Required Reason API の説明](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)と[理由コードの定義](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons)に照合した。

[Rust の iOS podspec](../../app/rust_builder/ios/rust_lib_pdf_no_app.podspec) が静的アーカイブをリンクするため、Rust のファイルメタデータ参照も確認した。[core_api.rs の `safe_write_file`](../../app/rust/src/api/core_api.rs#L40) は `std::fs::metadata` で保存後のファイルサイズを検証し、[storage.rs](../../core/crates/pdfapp_core/src/storage.rs) の `atomic_save` と `recover` は保存先と復旧用ファイルの存在を検査する。 `Runner/*.swift` と Rust の製品コード（`app/rust`、`core/crates`）で、システム起動時間とアクティブなキーボードの対象 API の使用は確認されなかった。

## 配布時の確認

- リリース点検で `Runner.app/PrivacyInfo.xcprivacy` の同梱と上記 3 区分を照合する。
- 配布アーカイブに含まれる SDK のマニフェストと Xcode Privacy Report をストア開示案と照合する。
