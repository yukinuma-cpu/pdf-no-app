# ADR-0010: CI の重複削減と、CI 待ちで止まらない並行開発

- 状態: 承認（オーナー指示 2026-12-11 に基づき Claude 決定）
- 日付: 2026-12-11

## 背景（2026-12-08〜12-10 の直近 200 実行を集計）

| 項目 | 実測 |
|---|---|
| flutter-app の所要時間（成功時の中央値） | pull_request 43 分、push 37 分（最大 149 分） |
| ジョブ別の中央値 | analyze-test 1.7 分、android 6 分、android-integration 10 分、ios 17 分、ios-integration 16 分（iPad の p90 は 32 分） |
| 重複実行 | 同じコミットが push と pull_request の両方で走ったもの 41 件（158 コミット中）。feat/** への push でも flutter-app が起動していたため |
| 取り消し | flutter-app で 32 件（同一 ref の後続 push による取り消し。PR 側の古い実行は push 側と別グループのため残っていた） |
| 再実行 | 10 件。原因は Gradle/Maven のネットワークエラー、iOS シミュレータの起動・待機ハング（コード起因ではない） |
| 失敗の内訳（直近 30 実行） | analyze-test 5（lint・テストの不備。コード起因）、android 2、ios 1、ios-integration (iPad) 2（基盤起因） |

クリティカルパスは `ios`（17 分）→ `ios-integration`（16 分）の直列だった。統合テストのジョブはビルドジョブの成果物を使っておらず、`needs` は待ち時間を生むだけだった。

## 決定

1. **トリガーの重複をなくす**: flutter-app の push は main と develop だけにする。作業ブランチは pull_request だけで検証する。
2. **古いコミットと最新コミットを分ける**: concurrency のグループを PR 番号（PR 以外は ref）単位にし、PR では新しいコミットが来たら古いコミットの実行を取り消す。main と develop では取り消さず、統合のたびに全件を検証する。rust-core も同じ設定にする。
3. **直列をやめる**: `ios-integration` と `android-integration` の `needs` を外し、ビルドジョブと同時に走らせる。品質ゲート（すべてのジョブの成功）は変えない。
4. **キャッシュ**: Rust のキャッシュ（Swatinem/rust-cache）は main と develop の実行でだけ保存し、PR はそれを読むだけにする（PR ごとの保存によるキャッシュ容量の消費と追い出しを防ぐ）。Flutter・Gradle のキャッシュは既存のまま。pdfium_dart のビルドフックが GitHub Releases から取得する PDFium（取得時に sha256 検証済み）を `app/.dart_tool/hooks_runner/shared` ごと pubspec.lock 単位でキャッシュする（Linux ジョブ。2026-12-11 に取得の HTTP 504 で失敗したため）。
5. **省略しない**: 変更範囲に応じた絞り込みは、既存のワークフロー単位の paths（docs だけの変更では flutter-app・rust-core を起動しない）に留める。ジョブ単位で統合テストを省く絞り込みは、保存の安全性を確かめる統合テストが外れる危険があるため採用しない。必要な CI チェックがすべて成功するまで統合しない（基盤起因の失敗は再実行で確認し、コード起因の失敗は修正する）。
6. **FRB 生成との順序**: frb-codegen の生成コミットは GITHUB_TOKEN で push されるため CI を起動しない。`app/rust/src/api/**` を変える PR は、生成コミットがブランチに入ってから PR を作る（すでに PR がある場合は、生成後に空でない追加コミットか再実行で最新コミットを検証させる）。

## 並行開発の運用（DELEGATION.md に詳細）

- 1 タスク 1 worktree 1 ブランチ。触るファイルが重ならないタスクは同時に Codex（並行可）と Antigravity（逐次）に割り当てる。
- PR を出したら CI を待つ間に、次の独立タスクの割り当て、レビュー、設計、テスト追加、実機確認の準備を進める。CI 待ちを理由に作業を止めない。
- CI 結果は PR の最新コミット（`gh pr checks` は head のみを表示）で判断する。古いコミットの取り消し・失敗は判断材料にしない。

## 効果の見込み（未検証。次の 1 週間の実測で確認する）

- 1 コミットあたりの flutter-app 実行回数: 作業ブランチで約 2 回 → 1 回
- PR の CI 所要時間: 約 40 分 → 約 20 分（ios 単独と ios-integration の長い方）
- 同時に走る macOS ジョブが 1 → 3 に増える（パブリックリポジトリの標準ランナーは無料。同時実行の上限に当たる場合は待ち時間が延びる）

## 運用補足（ADR-0011）

決定 6 の生成コミット方式は廃止した。PR の各 Flutter ジョブで [共通 action](../../.github/actions/frb-generate/action.yml) を使って生成する。
