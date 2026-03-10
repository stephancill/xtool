#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
OUT_FILE="${2:-/tmp/termux-pymd3-validate-pairing-inspect-$(date +%Y%m%d-%H%M%S).json}"
REMOTE_SCRIPT="/data/local/tmp/termux-pymd3-validate-pairing-inspect.py"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Push runner =="
adb -s "$SERIAL" push "scripts/termux-pymd3-validate-pairing-inspect.py" "$REMOTE_SCRIPT" >/dev/null
adb -s "$SERIAL" shell "chmod 755 '$REMOTE_SCRIPT'"

echo "== 2) Execute inspect trace (Termux UID) =="
adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; python3 $REMOTE_SCRIPT --timeout 25'" >"$OUT_FILE"

echo "== 3) Cleanup =="
adb -s "$SERIAL" shell "rm -f '$REMOTE_SCRIPT'" >/dev/null || true

echo "Inspect trace saved: $OUT_FILE"
