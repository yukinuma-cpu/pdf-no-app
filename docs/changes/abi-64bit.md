# 配布 ABI を 64 bit に限定する（D-019、#115）

- **release のビルド:** `--target-platform android-arm64,android-x64` を付けて行う。この指定で、armeabi-v7a の Dart AOT と Rust のライブラリを作らない。
  - 例: `flutter build appbundle --release --target-platform android-arm64,android-x64`
- **ndk.abiFilters を使わない理由:** Flutter の Gradle プラグインは、ビルド対象の ABI ごとに自分で `ndk.abiFilters` を追加する。そのため、アプリ側で `abiFilters` を指定しても armeabi-v7a が残る（release の点検 run 48976625252 で確認）。また、`--split-per-abi` と同時に使うとビルドが失敗する。
- **安全策:** `packaging.jniLibs.excludes` で `lib/armeabi-v7a/**` を除外する。指定を忘れてビルドしても、32 bit のライブラリは配布物に入らない。
- **点検:** release の点検（`tool/release_audit.py`）は、次のどちらかに当てはまるとエラーにする。
  - arm64-v8a・x86_64 以外の ABI のライブラリが入っている
  - 配布する ABI に、必要なライブラリのどれかが無い。AAB では 2 つの ABI すべて、分割 APK ではその APK の ABI を調べる。必要なライブラリは次の 6 つ:
    - `libapp.so`（Dart の AOT）
    - `libflutter.so`
    - `librust_lib_pdf_no_app.so`（Rust のコア）
    - `libpdfium.so`
    - `libpdfrx_pdfium_gate.so`
    - `libdartjni.so`
  - 依存の変更でライブラリ名が変わったときは、`REQUIRED_LIBRARIES` を意図して更新する。

反映先: リリース手順（#97 のドキュメント一括更新）、ARCHITECTURE のビルド構成。
