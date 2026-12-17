## ARCHITECTURE

- 「リリース」節（Play 配信）: 変更が自動で審査に送られる設定のアプリでは、内部テストのリリースだけ `changesNotSentForReview` なしでコミットする（Play Console の「内部テストとして公開」と同じ）。掲載情報の更新は従来どおり失敗で止める。WIF の信頼主体は GitHub の immutable subject（`repo:<owner>@<id>/<repo>@<id>:environment:play-publish`）。
