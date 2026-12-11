#!/usr/bin/env bash
set -euo pipefail

mode=$1
out=$2
mkdir -p "$out"
# Save guest addresses before losing connectivity so late packets are still counted.
adb shell ip -j address show > "$out/interfaces.json"

wait_for_network() {
  local expected=$1 network
  for attempt in {1..30}; do
    adb shell dumpsys connectivity > "$out/network-state.txt"
    network=$(awk '/^[[:space:]]*Active default network:/ { print $NF; exit }' "$out/network-state.txt" | tr -d '\r')
    if [[ "$expected" == offline && "$network" == none ]] ||
       [[ "$expected" == online && "$network" =~ ^[0-9]+$ ]]; then
      return
    fi
    sleep 2
  done
  echo "Unexpected Android default network for $expected: $network" >&2
  return 1
}

if [[ "$mode" == offline ]]; then
  adb shell cmd connectivity airplane-mode enable
  adb shell svc wifi disable
  adb shell svc data disable
else
  adb shell cmd connectivity airplane-mode disable
  adb shell svc wifi enable
  adb shell svc data enable
fi
wait_for_network "$mode"
if [[ "$mode" == online ]]; then
  adb shell ip -j address show > "$out/interfaces.json"
  start=$(date +%s.%N)
  adb shell ping -c 1 -W 2 10.0.2.2 > "$out/capture-probe.txt" 2>&1 || true
  printf 'capture-probe\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
  start=$(date +%s.%N)
  sleep 45
  printf 'idle\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
fi

start=$(date +%s.%N)
status=0
(
  cd app
  PDFNOAPP_OCR_POC=1 flutter test integration_test/ocr_poc_test.dart \
    -d "$ANDROID_SERIAL" --dart-define=OCR_POC=true --no-uninstall --reporter expanded
) 2>&1 | tee "$out/test.log" || status=$?
printf 'ocr-test\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"

if [[ "$mode" == online ]]; then
  start=$(date +%s.%N)
  sleep 60
  printf 'post-test\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
fi
cp "$out/network-state.txt" "$out/network-before.txt"
wait_for_network "$mode"
exit "$status"
