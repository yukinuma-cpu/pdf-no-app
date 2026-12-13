#!/usr/bin/env bash
set -euo pipefail

date_pattern='^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
if [[ $# -lt 2 || $# -gt 3 || ! $1 =~ $date_pattern || ! $2 =~ $date_pattern || $1 > $2 ]]; then
  printf 'Usage: %s FROM_YYYY-MM-DD TO_YYYY-MM-DD [OWNER/REPO]\n' "$0" >&2
  exit 2
fi
repo=${3:-yukinuma-cpu/pdf-no-app}

# GitHub caps filtered run searches at 1,000 results.
runs=$(gh run list -R "$repo" --workflow flutter.yml --event pull_request \
  --created "$1..$2" --limit 1000 --json databaseId,attempt,headSha)
if [[ $(jq 'length' <<< "$runs") == 1000 ]]; then
  printf 'Run search reached 1,000 results. Use a shorter date range.\n' >&2
  exit 1
fi
run_rows=$(jq -r '.[] | [.databaseId, .attempt, .headSha] | @tsv' <<< "$runs")

printf '## CI selector (%s to %s, UTC)\n\n' "$1" "$2"
printf '| Run / attempt | PR | Head SHA | Would skip | Actual conclusion |\n'
printf '| --- | --- | --- | --- | --- |\n'
missed=0
observed=0
unknown=0
while IFS=$'\t' read -r run attempts sha; do
  [[ -n $run ]] || continue
  previous_record=''
  for ((attempt = 1; attempt <= attempts; attempt++)); do
    label="[$run/$attempt](https://github.com/$repo/actions/runs/$run/attempts/$attempt)"
    jobs=$(gh api --paginate "repos/$repo/actions/runs/$run/attempts/$attempt/jobs?per_page=100" |
      jq -sc '[.[].jobs[]]')
    changes_job=$(jq -r '.[] | select(.name == "changes") | .id' <<< "$jobs")
    record=''
    if [[ -z $changes_job ]]; then
      # A partial rerun can reuse the successful changes job from a prior
      # attempt. GitHub uses the same workflow and commit for the rerun.
      record=$previous_record
    elif log=$(gh run view -R "$repo" "$run" --job "$changes_job" --log); then
      record=$(sed -nE 's/^(.*[[:space:]])?CI_SELECTOR (\{.*\})\r?$/\2/p' <<< "$log")
    fi

    if ! decision=$(jq -ce -s --arg sha "$sha" '
      select(length == 1) | .[0]
      | select(.sha == $sha and (.pr | type == "number" and . > 0 and floor == .))
      | select(.would_skip == [] or .would_skip == ["ios","ios-integration"]
          or .would_skip == ["android","android-integration"])
    ' <<< "$record"); then
      previous_record=''
      printf '| %s | — | `%s` | — | Selector record unavailable |\n' "$label" "$sha"
      unknown=$((unknown + 1))
      continue
    fi
    previous_record=$decision
    observed=$((observed + 1))
    pr=$(jq -r '.pr' <<< "$decision")
    if [[ $(jq '.would_skip | length' <<< "$decision") == 0 ]]; then
      printf '| %s | #%s | `%s` | None | — |\n' "$label" "$pr" "$sha"
      continue
    fi

    # Match the current matrix names explicitly so a missing matrix member is visible.
    candidates=$(jq -r '.would_skip[] | if . == "ios-integration" then
      "ios-integration (iPhone)", "ios-integration (iPad)"
      elif . == "android-integration" then
      "android-integration (phone)", "android-integration (tablet)" else . end' <<< "$decision")
    while IFS= read -r job; do
      conclusion=$(jq -r --arg job "$job" '
        [.[] | select(.name == $job)] |
        if length == 1 then (.[0].conclusion // "pending") else "unavailable" end
      ' <<< "$jobs")
      case "$conclusion" in
        failure|timed_out|startup_failure) missed=$((missed + 1)) ;;
        success) ;;
        *) unknown=$((unknown + 1)) ;;
      esac
      printf '| %s | #%s | `%s` | %s | %s |\n' "$label" "$pr" "$sha" "$job" "$conclusion"
    done <<< "$candidates"
  done
done <<< "$run_rows"

printf '\n| Attempts with selector records | Missed failures | Unverified rows |\n'
printf '| ---: | ---: | ---: |\n'
printf '| %s | %s | %s |\n' "$observed" "$missed" "$unknown"
