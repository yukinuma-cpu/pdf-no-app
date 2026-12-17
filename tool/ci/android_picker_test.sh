#!/usr/bin/env bash
# Opens a PDF through the real system picker (DocumentsUI) on the emulator (#257), then
# checks that edge swipes open the reader's side menus under gesture navigation (#270).
# The PDF is placed in the shared Download folder by the shell user, so the app does
# not own it, like a PDF a browser saved on a real device.
# usage (from app/): bash ../tool/ci/android_picker_test.sh
set -u
status=0
(cd android && timeout --kill-after=10s 25m ./gradlew :app:connectedDebugAndroidTest \
  -Pandroid.testInstrumentationRunnerArguments.class=jp.pdfnoapp.app.SystemPickerTest,jp.pdfnoapp.app.EdgeSwipeTest \
  --no-daemon) || status=$?
if [ "$status" -ne 0 ]; then
  out="${RUNNER_TEMP:-/tmp}/android-logs/picker-test"
  mkdir -p "$out"
  cp -r android/app/build/outputs/androidTest-results "$out/" 2>/dev/null || true
  adb logcat -d -s FileAccess:* PickerTest:* EdgeSwipeTest:* flutter:* > "$out/file-access-logcat.txt" 2>&1 || true
fi
exit "$status"