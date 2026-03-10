#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
BUNDLE_ID="${2:-}"
APP_PATH="${3:-}"

REMOTE_SCRIPT="/data/local/tmp/termux-pymd3-network-coredevice-runner.py"

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Push runner script =="
adb -s "$SERIAL" push "scripts/termux-pymd3-network-coredevice-runner.py" "$REMOTE_SCRIPT" >/dev/null
adb -s "$SERIAL" shell "ls -l '$REMOTE_SCRIPT'"

echo "== 2) Execute CoreDevice-style tunnel probe =="
PY_ARGS=""
if [ -n "$BUNDLE_ID" ]; then
  PY_ARGS="$PY_ARGS --bundle-id \"$BUNDLE_ID\""
fi
if [ -n "$APP_PATH" ]; then
  PY_ARGS="$PY_ARGS --app \"$APP_PATH\""
fi

set +e
adb -s "$SERIAL" shell "su 10210 -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin; python3 $REMOTE_SCRIPT $PY_ARGS'"
STATUS=$?
set -e

echo "== 3) Cleanup =="
adb -s "$SERIAL" shell "rm -f '$REMOTE_SCRIPT'" >/dev/null || true

exit "$STATUS"
