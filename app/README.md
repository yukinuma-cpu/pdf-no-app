# pdf_no_app

PDFのアプリ

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## CI・リリースビルドの準備

Flutter と Rust のセットアップ後に [共通 action](../.github/actions/frb-generate/action.yml) を実行します。GitHub Actions でリリースをビルドする場合も `generate-licenses: 'true'` を指定します。シェルからリリースする場合は、ビルド環境でリポジトリルートから次を実行してから、対象プラットフォームのリリースビルドに進みます。

```sh
cd app
cargo install flutter_rust_bridge_codegen --version 2.13.0 --locked
flutter pub get
touch rust/src/frb_generated.rs
flutter_rust_bridge_codegen generate
dart format lib/src/rust
python3 ../tool/gen_third_party_licenses.py
```

CI の生成結果は `flutter-app` の `analyze-test` ジョブが `frb-generated` artifact に保存します。
