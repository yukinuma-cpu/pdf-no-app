#!/usr/bin/env bash
set -euo pipefail

eval_apk_dir=$1
install_apk_dir=$2
dataset_dir=$3
out=$4
app_pkg="jp.pdfnoapp.app"
test_runner="jp.pdfnoapp.app.test/androidx.test.runner.AndroidJUnitRunner"
test_class="jp.pdfnoapp.app.MainActivityTest"

mkdir -p "$out"
logcat_pid=""
dataset_tar=""

save_module_logcat() {
  adb logcat -d -v time -s 'PdfNoAppOcr:*' 'ModuleInstall:*' 'GmsModuleInstall:*' 'Finsky:*' \
    > "$out/$1-module-install-logcat.txt" 2>&1 || true
}

cleanup() {
  if [[ -n "$logcat_pid" ]]; then
    kill "$logcat_pid" 2>/dev/null || true
    wait "$logcat_pid" 2>/dev/null || true
  fi
  if [[ -n "$dataset_tar" && -f "$dataset_tar" ]]; then
    rm -f "$dataset_tar"
  fi
  save_module_logcat final
}
trap cleanup EXIT

for dir in "$eval_apk_dir" "$install_apk_dir"; do
  if [[ ! -f "$dir/app-debug.apk" || ! -f "$dir/app-debug-androidTest.apk" ]]; then
    echo "Pre-built APKs missing in $dir" >&2
    ls -la "$dir" >&2 || true
    exit 1
  fi
done

if [[ ! -f "$dataset_dir/manifest.json" ]]; then
  echo "Dataset manifest missing in $dataset_dir" >&2
  ls -la "$dataset_dir" >&2 || true
  exit 1
fi

wait_for_network_online() {
  local network=""
  for _attempt in {1..30}; do
    adb shell dumpsys connectivity > "$out/network-state.txt"
    network=$(awk '/^[[:space:]]*Active default network:/ { print $NF; exit }' "$out/network-state.txt" | tr -d '\r')
    if [[ "$network" =~ ^[0-9]+$ ]]; then
      return 0
    fi
    sleep 2
  done
  echo "Expected online Android default network, got: network=$network" >&2
  return 1
}

configure_network_online() {
  adb shell cmd connectivity airplane-mode disable
  adb shell svc wifi enable || true
  adb shell svc data enable
  wait_for_network_online
}

install_apks() {
  adb install -r -t "$1/app-debug.apk"
  adb install -r -t "$1/app-debug-androidTest.apk"
}

# Play ストア付きイメージは起動直後に Google Play 開発者サービスを自己更新し、その間に
# GMS のコードを読み込んだアプリを巻き添えで終了させる（android-test.sh と同じ対策）。
# versionCode が 90 秒変わらず chimera プロバイダが公開されるまで待つ（最大 15 分）。
wait_for_gms_settled() {
  local deadline=$(( $(date +%s) + 900 )) last="" stable_since now version
  while :; do
    now=$(date +%s)
    version=$(adb shell dumpsys package com.google.android.gms | grep -m1 -o 'versionCode=[0-9]*' || true)
    if adb shell dumpsys activity providers 2>/dev/null | grep -q 'com.google.android.gms.chimera'; then
      version="$version chimera"
    fi
    if [[ "$version" != "$last" ]]; then
      printf '%s\t%s\n' "$now" "$version" >> "$out/gms-settle.tsv"
      last=$version
      stable_since=$now
    fi
    if [[ "$version" == *chimera && $(( now - stable_since )) -ge 90 ]]; then
      return 0
    fi
    if (( now > deadline )); then
      echo "Google Play services did not settle within 15 minutes" >&2
      return 1
    fi
    sleep 10
  done
}

instrument_once() {
  local log=$1 timeout_sec=$2 status=0
  save_module_logcat "before-$log"
  adb logcat -c || true
  timeout "$timeout_sec" adb shell am instrument -w -e class "$test_class" "$test_runner" 2>&1 |
    tee "$out/$log-instrument.log" || status=$?
  adb logcat -d -v time > "$out/$log-logcat.txt" 2>&1 || true
  cat "$out/$log-instrument.log" "$out/$log-logcat.txt" > "$out/$log.log"
  [[ "$status" == 0 ]] &&
    grep -qE '^OK \([0-9]+ tests?\)' "$out/$log-instrument.log" &&
    ! grep -qE 'FAILURES!!!|INSTRUMENTATION_FAILED|Process crashed' "$out/$log-instrument.log"
}

instrument_eval() {
  local status=0
  save_module_logcat before-eval
  adb logcat -G 16M || true
  adb logcat -c || true
  adb logcat -v time > "$out/eval-logcat.txt" 2>&1 &
  logcat_pid=$!
  timeout 900 adb shell am instrument -w -e class "$test_class" "$test_runner" 2>&1 |
    tee "$out/eval-instrument.log" || status=$?
  sleep 2
  kill "$logcat_pid" 2>/dev/null || true
  wait "$logcat_pid" 2>/dev/null || true
  logcat_pid=""
  cat "$out/eval-instrument.log" "$out/eval-logcat.txt" > "$out/test.log"
  [[ "$status" == 0 ]] &&
    grep -qE '^OK \([0-9]+ tests?\)' "$out/eval-instrument.log" &&
    ! grep -qE 'FAILURES!!!|INSTRUMENTATION_FAILED|Process crashed' "$out/eval-instrument.log"
}

push_dataset() {
  dataset_tar=$(mktemp)
  tar --format=ustar -cf "$dataset_tar" -C "$dataset_dir" .
  adb push "$dataset_tar" /data/local/tmp/ocr-eval-dataset.tar
  rm -f "$dataset_tar"
  dataset_tar=""
  adb shell "run-as $app_pkg sh -c 'rm -rf cache/ocr-eval && mkdir -p cache/ocr-eval'"
  adb shell "cat /data/local/tmp/ocr-eval-dataset.tar | run-as $app_pkg tar -xf - -C cache/ocr-eval"
  adb shell rm -f /data/local/tmp/ocr-eval-dataset.tar
  adb shell "run-as $app_pkg test -f cache/ocr-eval/manifest.json"
}

configure_network_online
wait_for_gms_settled

install_apks "$install_apk_dir"
sleep 10
instrument_once model-install 480
grep -q 'OCR_POC_MODEL_READY' "$out/model-install.log"
adb shell am force-stop "$app_pkg"

install_apks "$eval_apk_dir"
push_dataset

status=0
instrument_eval || status=$?
if ! grep -qE 'OCR_POC_SAMPLE(_CHUNK)? ' "$out/test.log"; then
  echo "Expected OCR_POC_SAMPLE records in $out/test.log" >&2
  status=1
fi
exit "$status"
