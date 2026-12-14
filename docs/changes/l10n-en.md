## OSS

- #246 で Flutter SDK 同梱の `flutter_localizations`（BSD-3-Clause）を直接依存に追加し、Material の標準文言とロケールを設定する。
- 既存の推移依存 `intl` 0.20.3（BSD-3-Clause）を直接依存に変更し、履歴の日付・曜日の整形に使う。

## REAL_DEVICE

- Android と iOS で、優先言語が日本語、英語、その他の場合のホーム画面とアプリ名を確認する。
- iOS でカメラとトラッキングの許可ダイアログを日英それぞれ確認する。
- 日英で作成した PDF のファイル名とスタンプを確認し、保存した PDF を開き直す。
