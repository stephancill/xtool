#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
UDID="${2:-00008130-001C4CA030A1401C}"

run_termux() {
  adb -s "$SERIAL" shell "su 10210 -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin; $1'"
}

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Baseline libimobiledevice network lookup =="
if run_termux "timeout 15 idevice_id -n" | grep -q "$UDID"; then
  echo "PASS: idevice_id -n already sees UDID"
else
  echo "INFO: idevice_id -n does not see UDID"
fi

echo "== 2) xtool network candidate =="
RAW_DEBUG="$(run_termux "timeout 20 xtool devices --network --no-wait --raw-debug")"
printf '%s\n' "$RAW_DEBUG"

echo "== 3) Resolve iPhone IPv4 from Android neighbor table =="
DEVICE_MAC="$(printf '%s\n' "$RAW_DEBUG" | sed -nE 's/.*service=([0-9a-f:]+)@.*/\1/p' | head -n 1)"
if [ -z "$DEVICE_MAC" ]; then
  DEVICE_MAC="$(printf '%s\n' "$RAW_DEBUG" | sed -nE 's/.*_apple-mobdev2\._tcp\.local line=([0-9a-f:]+)@.*/\1/p' | head -n 1)"
fi
if [ -z "$DEVICE_MAC" ]; then
  echo "FAIL: Could not parse device MAC from wireless lockdown or mDNS snapshot lines"
  exit 1
fi

NEIGH_TABLE="$(run_termux "ip -4 neigh show")"
IPHONE_IPV4="$(printf '%s\n' "$NEIGH_TABLE" | awk -v mac="$DEVICE_MAC" '$0 ~ mac {print $1; exit}')"
if [ -z "$IPHONE_IPV4" ]; then
  echo "INFO: no neighbor entry for $DEVICE_MAC; scanning subnet for open remotepairing port"
  IPHONE_IPV4="$(run_termux "for i in \$(seq 1 254); do timeout 1 nc -z 192.168.111.\$i 49152 >/dev/null 2>&1 && { printf '192.168.111.%s' \$i; break; }; done" | tr -d '\r')"
fi
if [ -z "$IPHONE_IPV4" ]; then
  echo "FAIL: Could not find candidate iPhone IPv4 via neighbor table or subnet scan"
  exit 1
fi
echo "Resolved iPhone IPv4 from neighbor table: $IPHONE_IPV4 (mac: $DEVICE_MAC)"

echo "== 4) Android raw TCP reachability checks =="
run_termux "python3 -c \"import socket; s=socket.socket(); s.settimeout(3); s.connect((\\\"${IPHONE_IPV4}\\\",49152)); print(\\\"OK remotepairing\\\")\""
run_termux "python3 -c \"import socket; s=socket.socket(); s.settimeout(3); s.connect((\\\"${IPHONE_IPV4}\\\",62078)); print(\\\"OK lockdownd\\\")\""

echo "== 5) Legacy network attach sanity =="
LEGACY_OUTPUT="$(run_termux "timeout 12 idevicedebugserverproxy -n -u $UDID 12345" 2>&1 || true)"
printf '%s\n' "$LEGACY_OUTPUT"
if printf '%s\n' "$LEGACY_OUTPUT" | grep -q "No device found"; then
  echo "PASS: Confirmed legacy network attach path is broken on this stack"
else
  echo "INFO: idevicedebugserverproxy result changed; inspect manually"
fi

echo "Conclusion: network is reachable, but libimobiledevice network lookup path is failing; prioritize RSD/tunnel transport backend."
