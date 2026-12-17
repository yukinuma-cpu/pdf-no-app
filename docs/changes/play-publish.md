## ARCHITECTURE

- 「リリース」節: Google Play への配信は `play-publish` ワークフローと `tool/play/publish.mjs` で行う。Workload Identity Federation で配信専用サービスアカウント `play-publisher@` を借用し、鍵ファイルは使わない。書き込むのは内部テストトラックと掲載情報（審査には送らない）だけ。`release-candidate` の `release_play_internal` で署名から内部テスト配信までつながる。手順は [PLAY_PUBLISHING.md](../PLAY_PUBLISHING.md)。

## REAL_DEVICE

- 内部テストのリンクから Android 実機に API で配信したビルドを入れ、バージョンとリリースノートを確認する。
