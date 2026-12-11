#!/usr/bin/env bash
set -euo pipefail

mode=$1
variant=$2
apk_dir=$3
out=$4
app_pkg="jp.pdfnoapp.app"
test_runner="jp.pdfnoapp.app.test/androidx.test.runner.AndroidJUnitRunner"
test_class="jp.pdfnoapp.app.MainActivityTest"

mkdir -p "$out"
: > "$out/windows.tsv"
: > "$out/jobscheduler-run.log"

if [[ ! -f "$apk_dir/app-debug.apk" || ! -f "$apk_dir/app-debug-androidTest.apk" ]]; then
  echo "Pre-built APKs missing in $apk_dir" >&2
  ls -la "$apk_dir" >&2 || true
  exit 1
fi

wait_for_network() {
  local expected=$1 network="" iface=""
  for _attempt in {1..30}; do
    adb shell dumpsys connectivity > "$out/network-state.txt"
    network=$(awk '/^[[:space:]]*Active default network:/ { print $NF; exit }' "$out/network-state.txt" | tr -d '\r')
    if [[ "$expected" == offline && "$network" == none ]]; then
      return 0
    fi
    if [[ "$expected" == online && "$network" =~ ^[0-9]+$ ]]; then
      # Ensure traffic routes through eth0 (QEMU slirp), which emulator -tcpdump captures.
      iface=$(python3 - "$out/network-state.txt" "$network" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
net_id = re.escape(sys.argv[2])
m = re.search(rf"NetworkAgentInfo\{{network\{{{net_id}\}}[^\n]*InterfaceName:\s*(\S+)", text)
print(m.group(1) if m else "")
PY
      )
      if [[ "$iface" == "eth0" ]]; then
        return 0
      fi
    fi
    sleep 2
  done
  echo "Unexpected Android default network for $expected: network=$network iface=$iface" >&2
  return 1
}

flush_app_jobs() {
  local phase=$1
  local dump_file="$out/jobs-${phase}.txt"
  adb shell dumpsys jobscheduler > "$dump_file" 2>&1 || true

  local job_ids
  job_ids=$(python3 - "$dump_file" "$app_pkg" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
pkg = re.escape(sys.argv[2])
seen = []
for m in re.finditer(rf"JOB #[^/\s]+/(-?\d+):\s+\S+\s+{pkg}/", text):
    jid = m.group(1)
    if jid not in seen:
        seen.append(jid)
for jid in seen:
    print(jid)
PY
  )

  {
    echo "=== phase=${phase} ts=$(date +%s.%N) ==="
    if [[ -z "$job_ids" ]]; then
      echo "(no scheduled jobs found for ${app_pkg})"
    else
      while IFS= read -r job_id; do
        [[ -z "$job_id" ]] && continue
        echo "+ adb shell cmd jobscheduler run -f ${app_pkg} ${job_id}"
        adb shell cmd jobscheduler run -f "$app_pkg" "$job_id" 2>&1 || true
      done <<< "$job_ids"
    fi
  } >> "$out/jobscheduler-run.log"
}

echo "Configuring Android network for mode=${mode} variant=${variant}"
if [[ "$mode" == offline ]]; then
  adb shell cmd connectivity airplane-mode enable
  adb shell svc wifi disable
  adb shell svc data disable
else
  # Keep Wi-Fi disabled and cellular (eth0) enabled so all guest traffic passes
  # through QEMU slirp where `emulator -tcpdump` captures every packet.
  adb shell cmd connectivity airplane-mode disable
  adb shell svc wifi disable
  adb shell svc data enable
fi
wait_for_network "$mode"

echo "Installing pre-built APKs from $apk_dir before capture windows start"
adb install -r -t "$apk_dir/app-debug.apk"
adb install -r -t "$apk_dir/app-debug-androidTest.apk"
if [[ "$mode" == online ]]; then
  # Let package-install OS broadcasts settle before starting the capture windows.
  sleep 10
fi

adb shell ip -j address show > "$out/interfaces.json"
cp "$out/network-state.txt" "$out/network-before.txt"
adb shell dumpsys jobscheduler > "$out/jobs-before.txt" 2>&1 || true

if [[ "$mode" == online ]]; then
  start=$(date +%s.%N)
  {
    adb shell ping -c 1 -W 2 probe-start.example.invalid 2>&1 || true
    adb shell ping -c 1 -W 2 8.8.8.8 2>&1 || true
  } > "$out/capture-probe-start.txt"
  sleep 2
  printf 'capture-probe-start\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"

  start=$(date +%s.%N)
  sleep 45
  printf 'idle\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
fi

adb logcat -c || true
start=$(date +%s.%N)
status=0
adb shell am instrument -w -e class "$test_class" "$test_runner" 2>&1 | tee "$out/instrument.log" || status=$?
end=$(date +%s.%N)
printf 'ocr-test\t%s\t%s\n' "$start" "$end" >> "$out/windows.tsv"

adb logcat -d -v time > "$out/logcat-ocr.txt" 2>&1 || true
cat "$out/instrument.log" "$out/logcat-ocr.txt" > "$out/test.log"

if ! grep -qE '^OK \([0-9]+ tests?\)' "$out/instrument.log" || \
   grep -qE 'FAILURES!!!|INSTRUMENTATION_FAILED|Process crashed' "$out/instrument.log"; then
  echo "Android instrumentation test failed; see $out/instrument.log" >&2
  status=1
fi
if [[ "$variant" == "baseline" ]]; then
  if ! grep -q 'OCR_POC_BASELINE_SAMPLE ' "$out/test.log"; then
    echo "Expected OCR_POC_BASELINE_SAMPLE in $out/test.log (dart-define check failed)" >&2
    status=1
  fi
else
  if ! grep -qE 'OCR_POC_SAMPLE(_CHUNK)? ' "$out/test.log"; then
    echo "Expected OCR_POC_SAMPLE in $out/test.log (dart-define check failed)" >&2
    status=1
  fi
fi

if [[ "$mode" == online ]]; then
  start=$(date +%s.%N)
  sleep 15
  printf 'post-ocr-pre-flush\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"

  start=$(date +%s.%N)
  flush_app_jobs after-ocr
  sleep 30
  printf 'jobscheduler-flush\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"

  start=$(date +%s.%N)
  sleep 120
  flush_app_jobs after-wait
  sleep 15
  printf 'post-flush-wait\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"

  start=$(date +%s.%N)
  adb shell am force-stop "$app_pkg"
  sleep 60
  printf 'post-force-stop\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"

  # Separate end probe from post-force-stop so emulator clock skew (~1-2s)
  # does not attribute probe packets to post-force-stop.
  sleep 3
  start=$(date +%s.%N)
  {
    adb shell ping -c 1 -W 2 probe-end.example.invalid 2>&1 || true
    adb shell ping -c 1 -W 2 8.8.8.8 2>&1 || true
  } > "$out/capture-probe-end.txt"
  sleep 2
  printf 'capture-probe-end\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
else
  start=$(date +%s.%N)
  flush_app_jobs after-ocr
  sleep 10
  printf 'jobscheduler-flush\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"

  start=$(date +%s.%N)
  adb shell am force-stop "$app_pkg"
  sleep 10
  printf 'post-force-stop\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
fi

adb shell dumpsys jobscheduler > "$out/jobs-final.txt" 2>&1 || true
adb logcat -d -v time > "$out/logcat-final.txt" 2>&1 || true
grep -Ei 'TransportRuntime|datatransport|mlkit|JobInfoScheduler|pdfnoapp|OCR_POC_' "$out/logcat-final.txt" > "$out/mlkit-logcat.txt" || true

wait_for_network "$mode"
exit "$status"
