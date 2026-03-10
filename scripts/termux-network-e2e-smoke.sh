#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
UDID="${2:-00008130-001C4CA030A1401C}"
PROJ="${3:-/data/data/com.termux/files/home/projects/hello-world-ios-xtool}"

run_termux() {
  adb -s "$SERIAL" shell "su 10210 -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin; $1'"
}

echo "== 0) Ensure adb link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) USB bootstrap (trust prompt may appear) =="
./scripts/termux-ios-usb-pair-retry.sh -s "$SERIAL" -u "$UDID" -a 6 -w 2

echo "== 2) Prime network cache via USB lockdown =="
run_termux "timeout 40 xtool devices --network --no-wait --raw-debug"

echo "== 3) IMPORTANT: unplug iPhone from Android now; waiting 5 seconds =="
sleep 5

usb_after_wait="$(run_termux "timeout 10 idevice_id -l || true")"
if printf '%s' "$usb_after_wait" | grep -q "$UDID"; then
  echo "ERROR: iPhone still appears over USB after unplug wait."
  echo "Unplug the iPhone and rerun to validate true wireless-only behavior."
  exit 1
fi

echo "== 4) Cached network discovery without USB =="
run_termux "timeout 30 xtool devices --network --no-wait --raw-debug"
run_termux "timeout 30 xtool devices --network --no-wait"

echo "== 5) End-to-end wireless dev run =="
run_termux "cd $PROJ && timeout 240 xtool dev run --network -u $UDID --no-attach --no-logs"
