#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
tmp=$(mktemp -d)
trap 'rm -f -- "$tmp/output" "$tmp/summary"; rmdir -- "$tmp"' EXIT
export GITHUB_STEP_SUMMARY="$tmp/summary"
export GITHUB_OUTPUT="$tmp/output"
sha=0123456789abcdef0123456789abcdef01234567

assert_selector() {
  local jobs=$1 reason=$2 summary_jobs=$3 actual
  : > "$GITHUB_STEP_SUMMARY"
  actual=$(bash "$script_dir/selector_shadow.sh" 200 "$sha")
  if [[ $actual != "CI_SELECTOR {\"pr\":200,\"sha\":\"$sha\",\"would_skip\":$jobs,\"reason\":\"$reason\"}" ]]; then
    printf 'Unexpected selector record: %s\n' "$actual" >&2
    return 1
  fi
  grep -Fx "$(printf '| #200 | `%s` | %s | %s |' "$sha" "$summary_jobs" "$reason")" "$GITHUB_STEP_SUMMARY" > /dev/null
  [[ ! -e $GITHUB_OUTPUT ]]
}

android=app/android/app/src/main/res/drawable/launch_background.xml
ios=app/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png
printf '%s\0' "$android" app/android/app/src/main/res/mipmap-hdpi/ic_launcher.png |
  assert_selector '["ios","ios-integration"]' 'Android の UI リソースのみ' 'ios, ios-integration (iPhone, iPad)'
printf '%s\0' "$ios" |
  assert_selector '["android","android-integration"]' 'iOS の UI リソースのみ' 'android, android-integration (phone, tablet)'
assert_selector '[]' '変更なし' 'なし' < /dev/null

for path in "$ios" app/rust/src/api/save.rs core/Cargo.lock Cargo.toml \
  .github/actions/frb-generate/action.yml .github/workflows/other.yml \
  app/pubspec.yaml app/pubspec.lock app/android/app/build.gradle.kts \
  app/android/gradle/wrapper/gradle-wrapper.properties app/ios/Podfile.lock \
  app/ios/Runner/WriteBackRecovery.swift app/lib/file.dart docs/README.md \
  $'app/android/app/src/main/res/drawable/名前 with spaces\nand a newline.txt'; do
  printf '%s\0' "$android" "$path" | assert_selector '[]' '片側の UI リソースに限定できない' 'なし'
done

printf '%s\0' "$ios" app/ios/Podfile |
  assert_selector '[]' '片側の UI リソースに限定できない' 'なし'
printf 'selector_shadow tests passed\n'
