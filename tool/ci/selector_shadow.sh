#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ! $1 =~ ^[1-9][0-9]*$ || ! $2 =~ ^[0-9a-f]{40}$ ]]; then
  printf 'Usage: %s PR_NUMBER HEAD_SHA < nul-delimited-paths\n' "$0" >&2
  exit 2
fi

android_only=true
ios_only=true
seen=false
while IFS= read -r -d '' path; do
  seen=true
  # Match only known platform-local UI resources. Configuration, source, and
  # unfamiliar paths all keep the full suite, including in mixed changes.
  case "$path" in
    app/android/app/src/main/res/drawable/launch_background.xml|\
    app/android/app/src/main/res/drawable-v21/launch_background.xml|\
    app/android/app/src/main/res/mipmap-*/ic_launcher.png)
      ios_only=false ;;
    app/ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png|app/ios/Runner/Assets.xcassets/LaunchImage.imageset/*.png)
      android_only=false ;;
    *)
      android_only=false
      ios_only=false ;;
  esac
done

would_skip='[]'
jobs='なし'
reason='変更なし'
if [[ $seen == true ]]; then
  reason='片側の UI リソースに限定できない'
  if [[ $android_only == true ]]; then
    would_skip='["ios","ios-integration"]'
    jobs='ios, ios-integration (iPhone, iPad)'
    reason='Android の UI リソースのみ'
  elif [[ $ios_only == true ]]; then
    would_skip='["android","android-integration"]'
    jobs='android, android-integration (phone, tablet)'
    reason='iOS の UI リソースのみ'
  fi
fi

printf 'CI_SELECTOR {"pr":%s,"sha":"%s","would_skip":%s,"reason":"%s"}\n' "$1" "$2" "$would_skip" "$reason"
{
  printf '\n### CI selector（観測のみ）\n\n'
  printf '| PR | Head SHA | 省略候補 | 判定理由 |\n'
  printf '| --- | --- | --- | --- |\n'
  printf '| #%s | `%s` | %s | %s |\n' "$1" "$2" "$jobs" "$reason"
} >> "${GITHUB_STEP_SUMMARY:?}"
