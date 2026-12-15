# アプリの翻訳

1. `app_ja.arb` を参照し、`app_<言語コード>.arb` を追加する。地域別の翻訳が必要なら `app_<言語コード>_<地域コード>.arb` とする。`@@locale` をファイル名と一致させ、メッセージを翻訳する。
2. Android の `res/values-<言語コード>/strings.xml` と `locales_config.xml`、iOS の `<言語コード>.lproj/InfoPlist.strings` と Xcode のローカライズ設定にアプリ名を追加する。
3. `app/` で `flutter gen-l10n` を実行する。対応言語は生成された `AppLocalizations.supportedLocales` から取得する。端末の言語設定を優先順に照合し、対応する言語がなければ英語を表示する。

キーは用途が分かる lowerCamelCase にする。同じ表記でも意味や用途が異なる場合は別のキーにする。短いラベルや変数を含むメッセージには、テンプレートの `@キー` に表示箇所・用途と各プレースホルダーの意味・型を書く。語順や複数形を翻訳側で決められるように、文全体を ICU メッセージにし、必要に応じて `plural` や `select` を使う。日付と表示用の数値はロケールに合わせて整形する。
