#!/usr/bin/env bash
set -euo pipefail

# Read the NUL-delimited output of git diff --name-only -z.
{
  run=false
  printf '変更ファイル\n\n'
  while IFS= read -r -d '' path; do
    printf '    - %q\n' "$path"
    for pattern in "$@"; do
      # Bash's pattern matching here lets ** cross directory separators.
      if [[ "$path" == $pattern ]]; then
        run=true
        break
      fi
    done
  done
  printf '\nrun=%s\n' "$run"
  printf 'run=%s\n' "$run" >> "$GITHUB_OUTPUT"
} | tee -a "$GITHUB_STEP_SUMMARY"
