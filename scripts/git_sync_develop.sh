#!/usr/bin/env bash
# develop（または指定ブランチ）を取得し、リモートの最新コミットと一致することを確かめてから SHA を出力する。
# 失敗したら非 0 で終わり、後続のマージ等は実行しないこと。標準エラーは捨てずに表示・保存する。
#
#   sha=$(bash scripts/git_sync_develop.sh) || exit 1
#   git merge "$sha"
#
# 引数: [remote=origin] [branch=develop]
set -euo pipefail
remote=${1:-origin}
branch=${2:-develop}
log_dir=${GIT_SYNC_LOG_DIR:-"$(git rev-parse --git-common-dir)/sync-logs"}
mkdir -p "$log_dir"
log="$log_dir/$(date +%Y%m%d-%H%M%S)-$branch.log"

fail() {
  echo "git_sync_develop: $*" >&2
  echo "git_sync_develop: log: $log" >&2
  exit 1
}

# 1. ref の破損（"develop (1)" のような同期ソフト由来の複製など）を先に検出する
if ! git for-each-ref --format='%(refname)' >/dev/null 2>>"$log"; then
  cat "$log" >&2
  fail "git for-each-ref failed: broken refs"
fi
bad_refs=$(find "$(git rev-parse --git-common-dir)/refs" -name '* *' 2>/dev/null || true)
if [ -n "$bad_refs" ]; then
  printf '%s\n' "$bad_refs" | tee -a "$log" >&2
  fail "ref files with spaces found (likely copies made by a sync tool). Move them out of .git/refs and retry"
fi

# 2. fetch。終了コードで判定し、出力は全部残す
if ! git fetch --prune "$remote" "+refs/heads/$branch:refs/remotes/$remote/$branch" >>"$log" 2>&1; then
  cat "$log" >&2
  fail "git fetch $remote $branch failed"
fi
# 終了コード 0 でも出る警告（例: 古い worktree 管理ディレクトリの削除失敗）は隠さず表示する
if grep -qiE '^(error|fatal|warning):' "$log"; then
  echo "git_sync_develop: fetch succeeded with messages:" >&2
  grep -iE '^(error|fatal|warning):' "$log" >&2
fi

# 3. リモートの実際の先頭とローカルの追跡ブランチが一致するか
remote_sha=$(git ls-remote --exit-code "$remote" "refs/heads/$branch" 2>>"$log" | cut -f1) \
  || fail "git ls-remote $remote refs/heads/$branch failed"
local_sha=$(git rev-parse --verify "refs/remotes/$remote/$branch^{commit}" 2>>"$log") \
  || fail "refs/remotes/$remote/$branch is missing after fetch"
if [ "$remote_sha" != "$local_sha" ]; then
  fail "stale: $remote/$branch is $local_sha locally but $remote_sha on the remote"
fi

echo "git_sync_develop: $remote/$branch = $local_sha (matches remote)" | tee -a "$log" >&2
echo "$local_sha"
