# 引き継ぎメモ（Claude が開発を再開するとき）

作成: 2026-12-12 2:40 JST ごろ。PC の Claude Code セッション（開発責任者）が使用量上限（2:50 JST 解除予定）で止まっている間に、クラウドの Claude セッションがタスク管理を GitHub Issues に移行した記録。**コードには一切触れていない。**

## まず読むもの

1. この文書
2. [docs/ISSUES.md](ISSUES.md)（Issue の運用・ラベル・対応表）と [ADR-0012](adr/0012-github-issues-task-management.md)
3. [開いている Issue](https://github.com/yukinuma-cpu/pdf-no-app/issues)（「R1 必須」マイルストーンから）
4. 従来どおり [PROGRESS](PROGRESS.md) と [DECISIONS](DECISIONS.md)

## 移行でやったこと

- ラベル 21 個（種別・状態・優先度・担当・確認事項・実機確認）とマイルストーン 3 つ（R1 必須・R1 推奨・公開後）を作成。
- Issue #91〜#143（53 件）を作成。各 Issue に目的・関連決定・範囲・受入条件・テスト・依存・優先度・担当・関連 PR/ブランチ・進捗・確認事項を記載。
  - 本人の対応: #133〜#142（「担当: 本人」、`yukinuma-cpu` をアサイン）
  - GitHub Projects の作成は後回し（本人指示）: #143
- PR #87 に #91、PR #89 に #92 を紐づけるコメントを投稿（PR 本文とコードは変更していない）。
- この PR で AGENTS.md・CLAUDE.md に「実装前に Issue を作る」ルール、ADR-0012、Issue テンプレート、PR テンプレート、docs/ISSUES.md、この文書を追加。PROGRESS・RELEASE_READINESS・DELEGATION には Issue への案内だけを書き足した（表の中身は変えていない）。

## 再開時の状態（2026-12-12 2:40 JST に GitHub で確認）

| 対象 | 状態 | Issue |
|---|---|---|
| PR #87 `feat/iap` | 2:10 の push で CI 再実行中。**2:24 のレビューで Android の支払い待ち（PENDING）購入の不具合 2 件を指摘済み、マージ前に修正が必要** | #91 |
| PR #89 `feat/annot-markup` | 2:03 の push で CI 全緑（flutter-app・rust-core・annotation-compat）。統合待ち | #92 |
| `feat/ads` | PR 未作成。#87 のマージ後に PR 化し agy レビュー | #93 |
| `feat/share-in` | WIP。Dart 側と iOS のコピー処理が未レビュー。7 日キャッシュ削除が復元タブのファイルを消す懸念 | #94 |
| `ci/release-audit`・`release-audit/first` | PR 未作成 | #95 |
| ATT の判定 | agy の調査とポリシー・申告の下書きが PC の `wt-privacy` で動作中（未コミット） | #96・#101・#102 |
| develop | `20bc710`（#88 マージ後）。push CI が実行中だった | — |
| main | `0ddb975`（M1） | #109 |

CI の同時実行: 2:40 時点で PR の CI は #87 の 1 本だけ（＋develop の push）。この docs PR は CI の対象外。

## 再開後の進め方

- 各 Issue の「状態」ラベルを実態に合わせて付け替えながら進める（着手→実装中、PR→レビュー中）。
- 新しい作業は Issue を作ってから始める。委譲先 AI への指示にも Issue 番号を書く。
- PR 本文には `Closes #番号` を書く（#87 は #91、#89 は #92）。
- #97（変更断片の一括反映）では、PROGRESS・RELEASE_READINESS・DELEGATION の残作業表を Issue 番号へのリンク中心に整理する（状態の二重管理をやめる）。この PR と同じファイルを触るため、先にどちらかをマージしてからもう一方を develop に追従させる。
- Notion「PDFアプリ開発構想」への追記（D-008）は、重要事項として「タスク管理の正本を GitHub Issues に移行（ADR-0012）」を確定事項として追記するとよい。移行セッションは Notion に書いていない。

## 移行セッションが判断しなかったこと（確認事項）

- マージ済みリモートブランチの削除（#132、本人確認）
- Sandbox 確認の担当と端末（#99）
- 独自ドメインの要否（#138、費用）
- ATT の結論によっては要相談事項（#96）
