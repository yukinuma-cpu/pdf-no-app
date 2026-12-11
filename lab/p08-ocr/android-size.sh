#!/usr/bin/env bash
set -euo pipefail

out=$1
mkdir -p "$out"
cd app
apk_dir=build/app/outputs/flutter-apk
abis=(armeabi-v7a arm64-v8a x86_64)
for enabled in 0 1; do
  export PDFNOAPP_OCR_POC=$enabled
  flutter build apk --release --split-per-abi
  for abi in "${abis[@]}"; do
    stat -c '%s' "$apk_dir/app-$abi-release.apk" > "$out/$enabled-$abi.bytes"
  done
  "$ANDROID_HOME/cmdline-tools/latest/bin/apkanalyzer" manifest print "$apk_dir/app-arm64-v8a-release.apk" > "$out/manifest-$enabled.xml"
  cp build/app/outputs/logs/manifest-merger-release-report.txt "$out/manifest-merger-$enabled.txt"
done

set +e
diff -u "$out/manifest-0.xml" "$out/manifest-1.xml" > "$out/manifest.diff"
diff_status=$?
set -e
if (( diff_status > 1 )); then
  exit "$diff_status"
fi

{
  printf '## リリース APK サイズ（バイト）\n\n'
  printf '| ABI | ML Kit 無効 | ML Kit 有効 | 増分 |\n| --- | ---: | ---: | ---: |\n'
  for abi in "${abis[@]}"; do
    before=$(cat "$out/0-$abi.bytes")
    after=$(cat "$out/1-$abi.bytes")
    printf '| %s | %s | %s | %+d |\n' "$abi" "$before" "$after" "$((after - before))"
  done
  printf '\n## リリース APK のマージ済みマニフェスト\n\n'
  for enabled in 0 1; do
    if grep -q 'android.permission.INTERNET' "$out/manifest-$enabled.xml"; then
      printf -- '- ML Kit=%s: INTERNET あり\n' "$enabled"
    else
      printf -- '- ML Kit=%s: INTERNET なし\n' "$enabled"
    fi
  done
  printf '\n```diff\n'
  cat "$out/manifest.diff"
  printf '\n```\n'
} | tee "$out/size-and-manifest.md" >> "$GITHUB_STEP_SUMMARY"
