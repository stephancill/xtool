#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
UDID="${2:-00008130-001C4CA030A1401C}"
MODE="${3:-termux}"
REMOTE_SCRIPT="/data/local/tmp/termux-pymd3-usb-force-remote-pair.py"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'
ROOT_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin PYTHONPATH=/data/data/com.termux/files/home/.local/lib/python3.12/site-packages'

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Push runner =="
adb -s "$SERIAL" push "scripts/termux-pymd3-usb-force-remote-pair.py" "$REMOTE_SCRIPT" >/dev/null
adb -s "$SERIAL" shell "chmod 755 '$REMOTE_SCRIPT'"

echo "== 2) Execute as Termux UID =="
if [ "$MODE" = "root" ]; then
  adb -s "$SERIAL" shell "su -c '$ROOT_ENV; python3 $REMOTE_SCRIPT --udid $UDID'"
else
  adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; python3 $REMOTE_SCRIPT --udid $UDID'"
fi

echo "== 3) Cleanup =="
adb -s "$SERIAL" shell "rm -f '$REMOTE_SCRIPT'" >/dev/null || true
