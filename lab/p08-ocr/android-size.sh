#!/usr/bin/env bash
set -euo pipefail

out=$1
mkdir -p "$out"
cd app
apk_dir=build/app/outputs/flutter-apk
abis=(armeabi-v7a arm64-v8a x86_64)
# Historical measured deltas from docs/research/p08-ocr-ondemand.md §1.2.
bundled_mb=(10.0 14.3 14.8)
for enabled in 0 1; do
  export PDFNOAPP_OCR_POC=$enabled
  flutter build apk --release --split-per-abi
  for abi in "${abis[@]}"; do
    stat -c '%s' "$apk_dir/app-$abi-release.apk" > "$out/$enabled-$abi.bytes"
  done
  "$ANDROID_HOME/cmdline-tools/latest/bin/apkanalyzer" manifest print "$apk_dir/app-arm64-v8a-release.apk" > "$out/manifest-$enabled.xml"
  cp build/app/outputs/logs/manifest-merger-release-report.txt "$out/manifest-merger-$enabled.txt"
done

if grep -q 'com.google.mlkit.vision.DEPENDENCIES' "$out/manifest-1.xml"; then
  echo 'Install-time ML Kit model metadata must be absent' >&2
  exit 1
fi
if ! grep -q 'android.permission.ACCESS_NETWORK_STATE' "$out/manifest-1.xml"; then
  echo 'The OCR model flow requires ACCESS_NETWORK_STATE' >&2
  exit 1
fi
(cd android && PDFNOAPP_OCR_POC=1 ./gradlew :app:dependencies \
  --configuration releaseRuntimeClasspath) > "$out/ocr-release-dependencies.txt"

set +e
diff -u "$out/manifest-0.xml" "$out/manifest-1.xml" > "$out/manifest.diff"
diff_status=$?
set -e
if (( diff_status > 1 )); then
  exit "$diff_status"
fi

{
  printf '## リリース APK サイズ（バイト）\n\n'
  printf '| ABI | ML Kit 無効 | 非バンドル版 | 増分 (B) | 前回バンドル版の増分 (MB) |\n| --- | ---: | ---: | ---: | ---: |\n'
  for i in "${!abis[@]}"; do
    abi=${abis[$i]}
    before=$(cat "$out/0-$abi.bytes")
    after=$(cat "$out/1-$abi.bytes")
    printf '| %s | %s | %s | %+d | +%s |\n' "$abi" "$before" "$after" "$((after - before))" "${bundled_mb[$i]}"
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
