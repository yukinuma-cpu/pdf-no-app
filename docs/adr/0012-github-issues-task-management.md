# ADR-0012: タスク管理の正本を GitHub Issues にする

- 状態: 承認（2026-12-12、オーナー指示「タスク管理を GitHub Issues 中心の運用に移行」「今後は原則として実装開始前に Issue を作成する」を受けて記録）
- 関連: [ADR-0002](0002-branching-and-ai-workflow.md)、[ADR-0010](0010-ci-and-parallel-development.md)、[ADR-0011](0011-shared-docs-and-generated-code.md)、[運用手順 docs/ISSUES.md](../ISSUES.md)、[引き継ぎ docs/HANDOFF.md](../HANDOFF.md)

## 背景

残作業が PROGRESS.md（次の作業・未検証・問題）、RELEASE_READINESS.md（必須／推奨／公開後／ユーザー）、DELEGATION.md（進行中のタスク表）、FEATURES.md（状態列）、docs/changes/（変更断片）に分散し、同じ作業の状態が文書ごとに食い違っていた（例: 2026-12-11 の監査時点の FEATURES はマージ済みの #75・#83 を「PR 中」「未着手」のまま）。複数の AI が並行で作業し、主担当の Claude が使用量上限で止まると、他の AI が「いま何が残っていて誰が持っているか」を正確に引き継げなかった。

## 決定

1. **残作業の正本は GitHub Issues とする。** 状態・優先度・担当・時期は Issue のラベルとマイルストーンで表す（体系は [docs/ISSUES.md](../ISSUES.md)）。
2. **実装を始める前に Issue を作る。** 機能・不具合修正・調査・CI 変更・公開準備のすべてが対象。ブランチと PR は Issue に紐づける（PR 本文に `Closes #番号` または `Refs #番号`）。誤字修正などのごく小さな docs 修正だけは Issue なしでよい。
3. **docs は「決まったこと」と「仕様」の正本として残す。** DECISIONS・ADR・REQUIREMENTS・ARCHITECTURE・REAL_DEVICE_CHECKLIST（実機項目の定義と結果）・FEATURES（機能一覧）は引き続き docs が正本。PROGRESS・RELEASE_READINESS・DELEGATION の残作業表は、Issue 番号へのリンクを主とし、状態の二重管理をしない。
4. **本人（オーナー）の対応が必要な作業は「担当: 本人」ラベルとアサインで区別する。** AI はアカウント操作・承認・申請・提出を代行しない（DECISIONS の要相談事項、AGENTS.md）。
5. **推測で確定できないことは Issue に「確認事項」ラベルと本文の「確認事項」節で残し、決まるまで実装しない。**
6. GitHub Projects は 2026-12-12 時点で作成していない（クラウドの Claude セッションからは GraphQL が使えないため）。作成は #143 で後から行う。Projects がなくても、ラベルとマイルストーンの絞り込みだけで運用できるようにする。

## 維持するもの

- AI 間の相互レビュー（実装担当とは別の AI がレビューし、最後に Claude が全 diff を確認。DELEGATION.md）。
- CI を回す PR は同時 3 本まで、CI 監視は 1 本に集約、同じ領域の PR は 1 本ずつ統合（DELEGATION.md、ADR-0010）。
- 共有 docs の変更断片（ADR-0011）。機能 PR の docs 更新は引き続き断片で出す。

## 結果

- 良い点: 引き継ぎ時に Issue の一覧（ラベル・マイルストーンで絞り込み）だけで残作業と担当が分かる。PR から Issue へ、Issue から仕様（docs）へたどれる。
- 注意点: Issue と docs の両方に状態を書くと再び食い違う。状態は Issue のラベル、決定と仕様は docs、と役割を分ける。
- 移行時の対応表は [docs/ISSUES.md](../ISSUES.md#既存のタスク一覧と-issue-の対応表)。
