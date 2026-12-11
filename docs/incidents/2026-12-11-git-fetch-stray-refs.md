# 2026-12-11 git fetch の失敗が隠れ、古い develop と同期しかけた

## 何が起きたか

- `.git/refs/heads/feat/handwritten-signature (1)` と `.git/refs/remotes/origin/develop (1)` という、名前に空白を含む ref ファイルがローカルに紛れ込んでいた（ファイル同期ソフト等による複製と推定。作成経路は未特定）。
- このため `git fetch` が ref の読み取りで失敗していたが、司令塔（Claude）が `git fetch -q 2>/dev/null` の形で実行していたためエラーが表示されず、失敗に気づかないまま `origin/develop` が古い状態で PR ブランチとの同期作業を続けていた。
- 実害: 同期のやり直しと CI の再実行。古い develop を取り込んだ状態でのマージは発生していない（PR の CI と GitHub 側のマージ判定で検出）。

## 対処

- 2 つの ref ファイルを `.git/refs` の外へ退避し、`git fetch` が成功し `origin/develop` が `git ls-remote` の結果と一致することを確認した。

## 再発防止（AGENTS.md に規則化）

1. Git 操作が失敗したら、その結果に依存する後続処理（マージ、push、PR 作成、CI 起動）を実行しない。`&&` でつなぐか、終了コードを確認する。
2. develop との同期は `scripts/git_sync_develop.sh` を使う。fetch の成功と、ローカルの `origin/develop` がリモートの先頭（`git ls-remote`）と一致することを確かめ、その SHA を明示してマージする。
3. エラー出力を `2>/dev/null` や `-q` で捨てない。失敗した場合は原因をこのディレクトリ（`docs/incidents/`）か PR に記録する。
4. 参考: fetch 時に出る `failed to delete '.git/worktrees/wt-…': Permission denied` は、削除済み worktree の管理ディレクトリを自動 prune が消せないという警告で、fetch 自体は成功している（終了コード 0、SHA 一致を確認済み）。スクリプトはこれも隠さず表示する。残骸は後日まとめて片付ける。
