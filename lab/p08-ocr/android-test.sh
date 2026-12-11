#!/usr/bin/env bash
set -euo pipefail

mode=$1
variant=$2
apk_dir=$3
out=$4
install_apk_dir=$5
availability_apk_dir="${install_apk_dir%/*}/availability-only"
deferred_install_apk_dir="${install_apk_dir%/*}/install-offline"
app_pkg="jp.pdfnoapp.app"
test_runner="jp.pdfnoapp.app.test/androidx.test.runner.AndroidJUnitRunner"
test_class="jp.pdfnoapp.app.MainActivityTest"

mkdir -p "$out"
save_module_logcat() {
  adb logcat -d -v time -s 'PdfNoAppOcr:*' 'ModuleInstall:*' 'GmsModuleInstall:*' \
    'Finsky:*' 'ChimeraConfigurator:*' 'DynamiteModule:*' 'OcrPocPhase:*' \
    > "$out/$1-module-install-logcat.txt" 2>&1 || true
}
trap 'save_module_logcat final' EXIT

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

configure_network() {
  local expected=$1
  if [[ "$expected" == offline ]]; then
    adb shell cmd connectivity airplane-mode enable
    adb shell svc wifi disable
    adb shell svc data disable
  else
    adb shell cmd connectivity airplane-mode disable
    adb shell svc wifi disable
    adb shell svc data enable
  fi
  wait_for_network "$expected"
}

install_apks() {
  adb install -r -t "$1/app-debug.apk"
  adb install -r -t "$1/app-debug-androidTest.apk"
}

instrument() {
  local log=$1 status=0
  if [[ "${2:-}" != keep-logcat ]]; then
    # Preserve the preceding phase before clearing the buffer for instrumentation.
    save_module_logcat "before-$log"
    adb logcat -c || true
  fi
  timeout 480 adb shell am instrument -w -e class "$test_class" "$test_runner" 2>&1 |
    tee "$out/$log-instrument.log" || status=$?
  adb logcat -d -v time > "$out/$log-logcat.txt" 2>&1 || return
  cat "$out/$log-instrument.log" "$out/$log-logcat.txt" > "$out/$log.log"
  [[ "$status" == 0 ]] &&
    grep -qE '^OK \([0-9]+ tests?\)' "$out/$log-instrument.log" &&
    ! grep -qE 'FAILURES!!!|INSTRUMENTATION_FAILED|Process crashed' "$out/$log-instrument.log"
}

observe_trigger() {
  local status=0 log="$out/trigger-logcat.txt"
  save_module_logcat before-trigger
  adb logcat -c
  adb shell log -p i -t PdfNoAppOcr PHASE apkInstall START
  install_apks "$apk_dir"
  adb shell log -p i -t PdfNoAppOcr PHASE apkInstall END
  adb shell log -p i -t PdfNoAppOcr PHASE launchAndObserve START
  instrument "$variant" keep-logcat || status=$?
  adb shell log -p i -t PdfNoAppOcr PHASE launchAndObserve END
  adb logcat -d -v epoch -s 'PdfNoAppOcr:I' 'ChimeraConfigurator:V' \
    'Finsky:V' 'DynamiteModule:V' > "$log"

  {
    echo "### Japanese OCR delivery trigger ($variant)"
    echo
    echo "Instrumentation exit status: $status"
    echo
    echo '```text'
    awk '/PdfNoAppOcr: PHASE /' "$log"
    echo '```'
    echo
    awk '
      /PdfNoAppOcr: PHASE apkInstall START/ { start = $1 }
      /PdfNoAppOcr: PHASE launchAndObserve START/ { launch = $1 }
      /PdfNoAppOcr: PHASE getClient START/ { client = $1 }
      /PdfNoAppOcr: PHASE areModulesAvailable START/ { check = $1 }
      /PdfNoAppOcr: PHASE launchAndObserve END/ { end = $1 }
      start && !end && !event && /ChimeraConfigurator:|Finsky:/ {
        if ($0 ~ /urgentFeatures:.*mlkit[.]ocr[.]japanese([:,[:space:]]|$)/) {
          event = $1
          event_line = $0
        }
      }
      END {
        if (!start || !launch || !end) {
          print "Observation phase markers missing."
          exit 1
        }
        if (!event) {
          print "No Japanese OCR urgentFeatures marker observed."
          exit
        }
        printf "First Japanese OCR urgentFeatures marker at %s s (AVD epoch).\n\n", event
        printf "- APK install start: %+.3f s\n", event - start
        printf "- App launch start: %+.3f s\n", event - launch
        if (client) printf "- getClient start: %+.3f s\n", event - client
        if (check) printf "- areModulesAvailable phase start: %+.3f s\n", event - check
        printf "\n```text\n%s\n```\n", event_line
      }
    ' "$log"
  } | tee "$out/model-summary.md"
  return "$status"
}

japanese_delivery_events() {
  awk '/ChimeraConfigurator|Finsky/ && /mlkit[.]ocr[.]japanese/ &&
       /urgentFeatures|moduleDelivery/' "$@"
}

observe_availability_only() {
  local result=OCR_POC_AVAILABILITY_ONLY_NO_DOWNLOAD
  instrument availability-only
  grep -q 'OCR_POC_AVAILABILITY_ONLY_STATE ' "$out/availability-only.log"
  japanese_delivery_events "$out/availability-only-logcat.txt" > "$out/availability-only-delivery.txt"
  if grep -q 'OCR_POC_AVAILABILITY_ONLY_STATE ready' "$out/availability-only.log" ||
      [[ -s "$out/availability-only-delivery.txt" ]]; then
    result=OCR_POC_AVAILABILITY_ONLY_DOWNLOADED
  fi
  {
    echo "### Availability only (3 minutes online)"
    echo
    echo "$result"
    echo
    grep -oE 'OCR_POC_AVAILABILITY_ONLY_STATE (notDownloaded|ready)' \
      "$out/availability-only.log" | sort -u | sed 's/^/- /'
    echo
    echo 'Japanese OCR delivery events in logcat (a request can appear before the model is ready):'
    echo
    if [[ -s "$out/availability-only-delivery.txt" ]]; then
      echo '```text'
      cat "$out/availability-only-delivery.txt"
      echo '```'
    else
      echo 'None observed.'
    fi
    echo
  } | tee -a "$out/model-summary.md"
}

report_offline_model_timeline() {
  {
    echo '### Offline OCR request and model readiness (AVD logcat timestamps)'
    echo
    if grep -q 'OCR_POC_MODEL_DEFERRED_READY' "$out/model-install.log"; then
      echo 'OCR_POC_MODEL_DEFERRED_READY — ready at the first model-install availability check.'
    elif grep -q 'OCR_POC_MODEL_READY' "$out/model-install.log"; then
      echo 'Model reached ready during model-install.'
    else
      echo 'No model readiness marker was recorded.'
    fi
    echo
    echo '```text'
    grep -E 'OCR_POC_MODEL_OFFLINE(_REQUEST)?[[:space:]]*$' "$out/offline-no-model-logcat.txt" || true
    # The pre-install snapshot spans network restoration, before instrument clears logcat.
    awk '/OCR_POC_RESTORE_NETWORK|OCR_POC_NETWORK_ONLINE|OCR_POC_MODEL_DEFERRED_READY|OCR_POC_MODEL_READY/ ||
         (/ChimeraConfigurator/ && /mlkit[.]ocr[.]japanese/ && /urgentFeatures/) ||
         (/Finsky/ && /moduleDelivery/)' \
      "$out/before-model-install-module-install-logcat.txt" "$out/model-install-logcat.txt"
    echo '```'
    echo
    echo 'Finsky events without a model name are shown for context. The ready timestamp is when the app observed readiness.'
    echo
  } | tee -a "$out/model-summary.md"
}

snapshot_uid_stats() {
  local phase=$1
  adb shell dumpsys netstats --poll > "$out/netstats-$phase-poll.txt"
  adb shell dumpsys netstats detail > "$out/netstats-$phase.txt"
}

# Play ストア付きイメージは起動直後に Google Play 開発者サービスを自己更新し、その間に
# GMS のコードを読み込んだアプリを巻き添えで終了させる（2026-12-11 run 48751392736、signal 9）。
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

if [[ "$variant" == install ]]; then
  adb shell pm list packages > "$out/packages.txt"
  if grep -q '^package:com\.google\.android\.gms[[:space:]]*$' "$out/packages.txt"; then
    echo "Expected a default AVD without Google Play services" >&2
    exit 1
  fi
  install_apks "$apk_dir"
  instrument no-gms
  grep -q 'OCR_POC_NO_PLAY_SERVICES' "$out/no-gms.log"
  exit 0
fi

configure_network online
wait_for_gms_settled
if [[ "$variant" == trigger-* ]]; then
  observe_trigger
  exit 0
fi
if [[ "$variant" == baseline ]]; then
  install_apks "$apk_dir"
else
  if [[ "$variant" == mlkit && "$mode" == online ]]; then
    install_apks "$availability_apk_dir"
    observe_availability_only
  fi
  install_apks "$install_apk_dir"
fi
if [[ "$mode" == offline ]]; then
  configure_network offline
  instrument offline-no-model
  grep -qE 'OCR_POC_MODEL_OFFLINE[[:space:]]*$' "$out/offline-no-model.log"
  adb shell log -t OcrPocPhase OCR_POC_RESTORE_NETWORK
  configure_network online
  adb shell log -t OcrPocPhase OCR_POC_NETWORK_ONLINE
  install_apks "$deferred_install_apk_dir"
fi
sleep 10

adb shell ip -j address show > "$out/interfaces.json"
cp "$out/network-state.txt" "$out/network-before.txt"
adb shell dumpsys jobscheduler > "$out/jobs-before.txt" 2>&1 || true

{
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
}

if [[ "$variant" != baseline ]]; then
  adb shell pm list packages -U > "$out/package-uids.txt"
  snapshot_uid_stats before
  start=$(date +%s.%N)
  install_status=0
  instrument model-install || install_status=$?
  printf 'model-install\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
  snapshot_uid_stats after
  if [[ "$mode" == offline ]]; then
    report_offline_model_timeline
  fi
  [[ "$install_status" == 0 ]]
  grep -q 'OCR_POC_MODEL_READY' "$out/model-install.log"
  adb shell am force-stop "$app_pkg"
  configure_network "$mode"
  install_apks "$apk_dir"
fi
cp "$out/network-state.txt" "$out/network-before-ocr.txt"

start=$(date +%s.%N)
status=0
instrument test || status=$?
printf 'ocr-test\t%s\t%s\n' "$start" "$(date +%s.%N)" >> "$out/windows.tsv"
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
if [[ "$mode" == offline ]]; then
  cp "$out/network-state.txt" "$out/network-after-offline.txt"
  configure_network online
fi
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
exit "$status"
