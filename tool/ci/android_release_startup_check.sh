#!/usr/bin/env bash
# Install a release APK on the running emulator, launch it, and fail if the
# process is gone after 15 s or a FATAL EXCEPTION was logged (#207).
# usage: android_release_startup_check.sh <apk> [package] [activity]
set -u
apk="$1"
package="${2:-jp.pdfnoapp.app}"
activity="${3:-.MainActivity}"

fail() {
  local message="$1"
  message="${message//'%'/%25}"
  message="${message//$'\r'/%0D}"
  message="${message//$'\n'/%0A}"
  printf '::error::%s\n' "$message"
  exit 1
}

adb install -r "$apk" || fail "adb install failed for $apk"
adb logcat -b crash -c || true

start_status=0
start_output=$(adb shell am start -W -n "$package/$activity" 2>&1) || start_status=$?
printf '%s\n' "$start_output"
sleep 15

pid_status=0
pid=$(adb shell pidof "$package") || pid_status=$?
crash_log=$(adb logcat -b crash -d -v threadtime 2>&1) || fail "adb logcat failed: $crash_log"

if [[ "$start_status" != 0 || "$start_output" != *"Status: ok"* ||
      "$pid_status" != 0 || -z "$pid" || "$crash_log" == *"FATAL EXCEPTION"* ]]; then
  if [[ -z "$crash_log" ]]; then
    crash_log=$(adb logcat -d -v threadtime -t 100 2>&1) || true
  fi
  fail "$(printf 'Release startup failed (am=%s, pidof=%s, PID=%s)\n%s\n%s' \
    "$start_status" "$pid_status" "$pid" "$start_output" "$crash_log")"
fi
printf 'Release app is running (PID %s) with no FATAL EXCEPTION.\n' "$pid"
