#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
TIMEOUT_SECS="${2:-180}"
OUT_FILE="${3:-/tmp/termux-pymd3-remote-pair-watch-$(date +%Y%m%d-%H%M%S).json}"
REMOTE_SCRIPT="/data/local/tmp/termux-pymd3-remote-pair-watch.py"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Push watcher =="
adb -s "$SERIAL" push "scripts/termux-pymd3-remote-pair-watch.py" "$REMOTE_SCRIPT" >/dev/null
adb -s "$SERIAL" shell "chmod 755 '$REMOTE_SCRIPT'"

echo "== 2) Running watch for $TIMEOUT_SECS seconds =="
adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; python3 $REMOTE_SCRIPT --timeout $TIMEOUT_SECS'" >"$OUT_FILE"

echo "== 3) Cleanup =="
adb -s "$SERIAL" shell "rm -f '$REMOTE_SCRIPT'" >/dev/null || true

echo "Watch artifact: $OUT_FILE"
