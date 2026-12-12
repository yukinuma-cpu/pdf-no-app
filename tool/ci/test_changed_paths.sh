#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
tmp=$(mktemp -d)
trap 'rm -f -- "$tmp/output" "$tmp/summary" "$tmp/log"; rmdir -- "$tmp"' EXIT
export GITHUB_OUTPUT="$tmp/output"
export GITHUB_STEP_SUMMARY="$tmp/summary"

flutter_patterns=('app/**' 'core/**' 'tool/**' 'third_party/**' LICENSE NOTICE
  '.github/workflows/flutter.yml' '.github/actions/frb-generate/**')
rust_patterns=('core/**' '.github/workflows/rust.yml')

assert_run() {
  local expected=$1
  shift
  : > "$GITHUB_OUTPUT"
  : > "$GITHUB_STEP_SUMMARY"
  bash "$script_dir/changed_paths.sh" "$@" > "$tmp/log"
  if [[ $(cat "$GITHUB_OUTPUT") != "run=$expected" ]]; then
    printf 'Expected run=%s for patterns %s\n' "$expected" "$*" >&2
    cat "$tmp/log" >&2
    return 1
  fi
  grep -Fx "run=$expected" "$GITHUB_STEP_SUMMARY" > /dev/null
  cmp "$tmp/log" "$GITHUB_STEP_SUMMARY"
}

for path in app/file.dart core/src/lib.rs tool/ci/script.sh third_party/lib/file \
  LICENSE NOTICE .github/workflows/flutter.yml .github/actions/frb-generate/action.yml; do
  printf '%s\0' "$path" | assert_run true "${flutter_patterns[@]}"
done
for path in core/src/lib.rs .github/workflows/rust.yml; do
  printf '%s\0' "$path" | assert_run true "${rust_patterns[@]}"
done

printf '%s\0' docs/README.md app-old/file nested/core/file LICENSE.txt NOTICE.md \
  .github/actions/frb-generate-old/action.yml .github/workflows/flutter.yml.bak |
  assert_run false "${flutter_patterns[@]}"
printf '%s\0' docs/README.md app/file.dart core-old/file .github/workflows/rust.yml.bak |
  assert_run false "${rust_patterns[@]}"
assert_run false "${rust_patterns[@]}" < /dev/null

printf '%s\0' docs/README.md $'core/名前 with spaces\nand a newline.rs' docs/last.md |
  assert_run true "${rust_patterns[@]}"
grep -Fx '    - docs/last.md' "$GITHUB_STEP_SUMMARY" > /dev/null
printf 'changed_paths tests passed\n'
