# プライバシーポリシーの公開ページ（#137）

## ARCHITECTURE

「リポジトリ構成」に追記。プライバシーポリシーは `site/privacy/index.html` に置き、GitHub Pages で `site/` のみを公開する。ワークフローは `site/` に未確定項目が残っている場合にデプロイを中止する。ポリシーの文言を変更する場合は `docs/store/privacy-policy-ja.md` も更新する。

- 英語版を `site/privacy/en/index.html` に追加し、トップページと日本語版から案内する。
- 日英のサポートページと特定商取引法に基づく表記を `site/support/` と `site/legal/` に追加し、トップページから案内する。
- 日英の問い合わせフォームは `tool/support-form/` のスクリプトで作成し、発行された URL をサポートページに設定する。

## REAL_DEVICE

- 公開後に Android と iOS のブラウザーでトップからプライバシーポリシーを開き、縦向きで本文を読めること、表を横にスクロールできること、ライト・ダークの両モードで文字とリンクを読めることを確認する。
