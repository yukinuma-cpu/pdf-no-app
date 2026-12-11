# ADR-0005: Flutter↔Rust 連携方式

- 状態: 承認
- 日付: 2026-12-09

## 選択肢
flutter_rust_bridge（FRB）/ rinf / 素の dart:ffi

## 根拠
- rinf は 2026-11-22 に保守モード告知（ソースで確認）→ 新規採用しない。
- FRB 2.13.0（crates.io / pub.dev の最新安定版、2026-12-09 確認）: codegen、async、Stream、opaque 型。cargokit で Android/iOS のビルドに統合。
- P03: FRB 2.13.0 で Android APK（3 ABI）・iOS シミュレータのビルドが CI で成功。`librust_lib_pdf_no_app.so` arm64 1.4MB（debug）。

## 決定
FRB 2.13.0 を採用（バージョンは `=2.13.0` で固定し、更新は意図的に行う）。Rust 側の公開 API は `app/rust/src/api/` の薄いアダプター層に限り、ロジックは `core/` に置く。

## 未検証
- 大きなバッファ（描画結果等）のコピー回数とスループット（integration_test で計測予定）
- 実機での動作（エミュレータ/シミュレータの integration_test を CI に追加済み）

## 運用補足（ADR-0011）

CI では [共通 action](../../.github/actions/frb-generate/action.yml) で、Flutter の解析・テスト・ビルド前にバインディングを生成する。生成物は Git の追跡対象外とし、`analyze-test` の `frb-generated` artifact から参照する。リリースの生成手順は [アプリの README](../../app/README.md#ciリリースビルドの準備) を参照。
