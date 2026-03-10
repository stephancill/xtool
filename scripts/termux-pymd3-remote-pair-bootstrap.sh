#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
TIMEOUT_SECS="${2:-120}"
AUTO_FIX_OWNERSHIP="${3:-1}"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'

run_termux() {
  adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; $1'"
}

run_root() {
  adb -s "$SERIAL" shell "su -c '$1'"
}

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Existing remote pair identifiers =="
PAIR_DIR_OWNERSHIP="$(run_termux "ls -ld /data/data/com.termux/files/home/.pymobiledevice3" 2>&1 || true)"
printf '%s\n' "$PAIR_DIR_OWNERSHIP"
PAIR_DIR_WRITABLE="$(run_termux "touch /data/data/com.termux/files/home/.pymobiledevice3/.write-test && rm -f /data/data/com.termux/files/home/.pymobiledevice3/.write-test && echo writable" 2>&1 || true)"
printf '%s\n' "$PAIR_DIR_WRITABLE"

if ! printf '%s\n' "$PAIR_DIR_WRITABLE" | grep -q '^writable$'; then
  if [ "$AUTO_FIX_OWNERSHIP" = "1" ]; then
    echo "INFO: fixing ~/.pymobiledevice3 ownership for Termux UID"
    run_root "chown -R 10210:10210 /data/data/com.termux/files/home/.pymobiledevice3 && chmod 700 /data/data/com.termux/files/home/.pymobiledevice3"
    PAIR_DIR_WRITABLE="$(run_termux "touch /data/data/com.termux/files/home/.pymobiledevice3/.write-test && rm -f /data/data/com.termux/files/home/.pymobiledevice3/.write-test && echo writable" 2>&1 || true)"
    printf '%s\n' "$PAIR_DIR_WRITABLE"
  fi
fi

if ! printf '%s\n' "$PAIR_DIR_WRITABLE" | grep -q '^writable$'; then
  echo "BLOCKED: ~/.pymobiledevice3 is not writable by Termux UID; cannot create remote_* records."
  echo "Fix manually: chown -R 10210:10210 /data/data/com.termux/files/home/.pymobiledevice3"
  exit 4
fi

run_termux "python3 -c \"from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers; import json; print(\\\"pair_record_home=\\\" + str(get_home_folder())); print(\\\"remote_pair_identifiers=\\\" + json.dumps(list(iter_remote_paired_identifiers())))\""

echo "== 2) Discover manual-pairing endpoint =="
set +e
MANUAL_COUNT="$(run_termux "python3 -c \"import asyncio; from pymobiledevice3.bonjour import browse_service; services=asyncio.run(browse_service(\\\"_remotepairing-manual-pairing._tcp.local\\\", timeout=8)); print(len(services))\"" 2>&1)"
MANUAL_COUNT_STATUS=$?
set -e
printf '%s\n' "$MANUAL_COUNT"

if [ "$MANUAL_COUNT_STATUS" -ne 0 ]; then
  echo "FAIL: manual-pairing browse command failed"
  exit "$MANUAL_COUNT_STATUS"
fi

if [ "$MANUAL_COUNT" = "0" ]; then
  echo "manual_pair_service=none"
  echo "BLOCKED: _remotepairing-manual-pairing is not advertised right now; cannot bootstrap remote_* record non-interactively."
  exit 3
fi

DISCOVERY_OUTPUT="$(run_termux "python3 -c \"import asyncio; from pymobiledevice3.bonjour import browse_service; services=asyncio.run(browse_service(\\\"_remotepairing-manual-pairing._tcp.local\\\", timeout=8)); s=services[0]; ident=s.properties.get(\\\"identifier\\\") or s.properties.get(b\\\"identifier\\\"); ident=ident.decode() if isinstance(ident, bytes) else ident; ipv4=next((a.ip for a in s.addresses if \\\".\\\" in a.ip), (s.addresses[0].ip if s.addresses else \\\"\\\")); print(f\\\"manual_pair_service=found identifier={ident} host={ipv4} port={s.port}\\\")\"" 2>&1)"
printf '%s\n' "$DISCOVERY_OUTPUT"

IDENTIFIER="$(printf '%s\n' "$DISCOVERY_OUTPUT" | sed -nE 's/.*identifier=([^ ]+).*/\1/p')"
HOST="$(printf '%s\n' "$DISCOVERY_OUTPUT" | sed -nE 's/.*host=([^ ]+).*/\1/p')"
PORT="$(printf '%s\n' "$DISCOVERY_OUTPUT" | sed -nE 's/.*port=([0-9]+).*/\1/p')"

if [ -z "$IDENTIFIER" ] || [ -z "$HOST" ] || [ -z "$PORT" ]; then
  echo "FAIL: could not parse manual pairing endpoint details"
  exit 1
fi

echo "== 3) Attempt manual pair bootstrap =="
set +e
PAIR_OUTPUT="$(run_termux "timeout $TIMEOUT_SECS python3 -c \"import asyncio; from pymobiledevice3.remote.tunnel_service import create_core_device_service_using_remotepairing_manual_pairing as pair; ident=\\\"${IDENTIFIER}\\\"; host=\\\"${HOST}\\\"; port=${PORT}; svc=asyncio.run(pair(ident, host, port)); print(\\\"pair_bootstrap=ok identifier=\\\" + svc.remote_identifier)\"" 2>&1)"
PAIR_STATUS=$?
set -e
printf '%s\n' "$PAIR_OUTPUT"

if [ "$PAIR_STATUS" -ne 0 ]; then
  echo "FAIL: manual pairing bootstrap failed"
  exit "$PAIR_STATUS"
fi

echo "== 4) Verify remote pair records =="
run_termux "python3 -c \"from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers; import json; print(\\\"pair_record_home=\\\" + str(get_home_folder())); print(\\\"remote_pair_identifiers=\\\" + json.dumps(list(iter_remote_paired_identifiers())))\""

echo "PASS: remote pairing bootstrap completed"
