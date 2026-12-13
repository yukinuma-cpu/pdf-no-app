#!/usr/bin/env bash
# Runs the offline integration test with the emulator in airplane mode (#104).
# usage (from app/): bash ../tool/ci/android_offline_test.sh
set -u
wifi_state=$(adb shell settings get global wifi_on | tr -d '\r') || exit 1

restore_network() {
  local result=$? cleanup=0
  adb shell cmd connectivity airplane-mode disable || cleanup=1
  if [ "$wifi_state" = 1 ]; then adb shell svc wifi enable || cleanup=1; fi
  if [ "$result" -ne 0 ]; then exit "$result"; fi
  exit "$cleanup"
}
trap restore_network EXIT

adb shell cmd connectivity airplane-mode enable || exit 1
adb shell svc wifi disable || exit 1
if [ "$(adb shell settings get global airplane_mode_on | tr -d '\r')" != 1 ]; then
  echo "::error::Airplane mode did not turn on"
  exit 1
fi
# ping exits 1 (no reply) or 2 (network unreachable) when offline.
adb shell 'ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1; r=$?; test "$r" -eq 1 || test "$r" -eq 2' || {
  echo "::error::Could not verify that the emulator is offline"
  exit 1
}
timeout --kill-after=10s 5m flutter test integration_test/offline_test.dart --no-uninstall --reporter expanded
