## RELEASE_READINESS

- 「release ビルド・容量」に追記。CI の [release-audit](../../.github/workflows/release-audit.yml) で Android の AAB・ABI 別 APK と iOS の未署名アプリを生成し、容量・ネイティブライブラリ・マニフェストを点検する。初回 CI のレポートで実測値と警告を確認する。
- 「配布物へのライセンス同梱」に追記。CI の release-audit で NOTICE と第三者ライセンスのアセットを点検する。ライセンス画面での表示は別途照合する。
