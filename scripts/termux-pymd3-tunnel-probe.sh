#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
MODE="${2:-wifi}"
TIMEOUT_SECS="${3:-60}"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'
ROOT_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin PYTHONPATH=/data/data/com.termux/files/home/.local/lib/python3.12/site-packages'

run_termux() {
  adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; $1'"
}

run_root() {
  adb -s "$SERIAL" shell "su -c '$ROOT_ENV; $1'"
}

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Python + pymobiledevice3 baseline =="
run_termux "python3 --version"
run_termux "python3 -m pymobiledevice3 version"

echo "== 2) Tunnel module imports =="
set +e
for mod in opack2 pytun_pmd3 qh3; do
  out="$(run_termux "python3 -c \"import $mod\"" 2>&1)"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "$mod: OK"
  else
    echo "$mod: FAIL"
    printf '%s\n' "$out"
  fi
done
set -e

echo "== 3) Remote pairing preflight =="
PAIR_DIR_OWNERSHIP="$(run_termux "ls -ld /data/data/com.termux/files/home/.pymobiledevice3" 2>&1 || true)"
printf '%s\n' "$PAIR_DIR_OWNERSHIP"
PAIR_DIR_WRITABLE="$(run_termux "touch /data/data/com.termux/files/home/.pymobiledevice3/.write-test && rm -f /data/data/com.termux/files/home/.pymobiledevice3/.write-test && echo writable" 2>&1 || true)"
printf '%s\n' "$PAIR_DIR_WRITABLE"
PAIR_IDS_OUTPUT="$(run_termux "python3 -c \"from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers; import json; print(\\\"pair_record_home=\\\" + str(get_home_folder())); print(\\\"remote_pair_identifiers=\\\" + json.dumps(list(iter_remote_paired_identifiers())))\"" 2>&1)"
printf '%s\n' "$PAIR_IDS_OUTPUT"

set +e
RAW_BROWSE_OUTPUT="$(run_termux "python3 -c \"import asyncio, json; from pymobiledevice3.bonjour import browse_service; results = asyncio.run(browse_service(\\\"_remotepairing._tcp.local\\\", timeout=6)); payload = [{\\\"instance\\\": s.instance, \\\"host\\\": s.host, \\\"port\\\": s.port, \\\"addresses\\\": [a.ip for a in s.addresses], \\\"properties\\\": s.properties} for s in results]; print(\\\"remotepairing_services=\\\" + json.dumps(payload))\"" 2>&1)"
RAW_BROWSE_STATUS=$?
set -e
printf '%s\n' "$RAW_BROWSE_OUTPUT"

set +e
MANUAL_BROWSE_OUTPUT="$(run_termux "python3 -c \"import asyncio, json; from pymobiledevice3.bonjour import browse_service; results = asyncio.run(browse_service(\\\"_remotepairing-manual-pairing._tcp.local\\\", timeout=6)); payload = [{\\\"instance\\\": s.instance, \\\"host\\\": s.host, \\\"port\\\": s.port, \\\"addresses\\\": [a.ip for a in s.addresses], \\\"properties\\\": s.properties} for s in results]; print(\\\"remotepairing_manual_services=\\\" + json.dumps(payload))\"" 2>&1)"
MANUAL_BROWSE_STATUS=$?
set -e
printf '%s\n' "$MANUAL_BROWSE_OUTPUT"

echo "== 4) start-tunnel smoke test =="
set +e
START_OUTPUT="$(run_root "timeout $TIMEOUT_SECS python3 -m pymobiledevice3 remote start-tunnel -t $MODE --script-mode" 2>&1)"
START_STATUS=$?
set -e
printf '%s\n' "$START_OUTPUT"

echo "== 5) Interpretation =="
if printf '%s\n' "$START_OUTPUT" | grep -q 'libgcc_s\.so\.1'; then
  echo "BLOCKED: qh3 binary is not Android/Termux-compatible (missing libgcc_s.so.1)."
  exit 2
fi

if printf '%s\n' "$START_OUTPUT" | grep -q 'aws_lc_0_31_0_'; then
  echo "BLOCKED: qh3 extension loads but has unresolved aws-lc symbols."
  echo "Hint: this is a qh3 build/link issue on Android, not iPhone reachability."
  exit 3
fi

if printf '%s\n' "$START_OUTPUT" | grep -q 'ModuleNotFoundError'; then
  echo "BLOCKED: missing pymobiledevice3 dependency in Termux environment."
  exit 4
fi

if printf '%s\n' "$START_OUTPUT" | grep -qi 'device is not connected'; then
  if ! printf '%s\n' "$PAIR_DIR_WRITABLE" | grep -q '^writable$'; then
    echo "BLOCKED: ~/.pymobiledevice3 is not writable by Termux UID; remote pairing records cannot be created."
    echo "Fix: chown -R 10210:10210 /data/data/com.termux/files/home/.pymobiledevice3"
    exit 7
  fi
  if printf '%s\n' "$PAIR_IDS_OUTPUT" | grep -q 'remote_pair_identifiers=\[\]' && [ "$RAW_BROWSE_STATUS" -eq 0 ]; then
    if printf '%s\n' "$MANUAL_BROWSE_OUTPUT" | grep -q 'remotepairing_manual_services=\[\]' && [ "$MANUAL_BROWSE_STATUS" -eq 0 ]; then
      echo "INFO: no _remotepairing-manual-pairing service is currently advertised, so on-device remote pairing bootstrap may be unavailable in this state."
    fi
    echo "BLOCKED: no remote pairing records are present in ~/.pymobiledevice3 (remote_*), so start-tunnel has no identifiers to try."
    echo "Hint: raw _remotepairing mDNS visibility alone is not enough; a remote pairing record must exist first."
    exit 6
  fi
  echo "BLOCKED: tunnel stack is runnable, but RemoteXPC Wi-Fi service discovery returned no devices."
  exit 5
fi

if [ "$START_STATUS" -ne 0 ]; then
  echo "INFO: start-tunnel exited non-zero ($START_STATUS). Inspect traceback above."
  exit "$START_STATUS"
fi

echo "PASS: start-tunnel returned successfully."
