#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
OUT_DIR="${2:-/tmp/termux-pymd3-remote-pair-trace-$(date +%Y%m%d-%H%M%S)}"
BROWSE_TIMEOUT="${3:-8}"
PAIR_TIMEOUT="${4:-20}"
CLI_TIMEOUT="${5:-60}"
INCLUDE_CLI="${6:-0}"

REMOTE_SCRIPT="/data/local/tmp/termux-pymd3-remote-pair-trace.py"
REMOTE_TERMUX_JSON="/data/data/com.termux/files/home/tmp/termux-uid-remote-pair-trace.json"
REMOTE_ROOT_JSON="/data/data/com.termux/files/home/tmp/root-remote-pair-trace.json"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'
ROOT_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin PYTHONPATH=/data/data/com.termux/files/home/.local/lib/python3.12/site-packages'

mkdir -p "$OUT_DIR"

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Push trace runner =="
adb -s "$SERIAL" push "scripts/termux-pymd3-remote-pair-trace.py" "$REMOTE_SCRIPT" >/dev/null
adb -s "$SERIAL" shell "chmod 755 '$REMOTE_SCRIPT'"

echo "== 2) Run trace as Termux UID (10210) =="
CLI_FLAG=""
if [ "$INCLUDE_CLI" = "1" ]; then
  CLI_FLAG="--include-cli"
fi
set +e
TERMUX_OUTPUT="$(adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; python3 $REMOTE_SCRIPT $CLI_FLAG --direct-autopair --browse-timeout $BROWSE_TIMEOUT --pair-timeout $PAIR_TIMEOUT --cli-timeout $CLI_TIMEOUT --output $REMOTE_TERMUX_JSON'" 2>&1)"
TERMUX_STATUS=$?
set -e
printf '%s\n' "$TERMUX_OUTPUT" >"$OUT_DIR/termux-uid-console.log"
printf 'termux_uid_exit=%s\n' "$TERMUX_STATUS" | tee "$OUT_DIR/status.txt"

echo "== 3) Run trace as root (su -c) =="
set +e
ROOT_OUTPUT="$(adb -s "$SERIAL" shell "su -c '$ROOT_ENV; python3 $REMOTE_SCRIPT $CLI_FLAG --direct-autopair --browse-timeout $BROWSE_TIMEOUT --pair-timeout $PAIR_TIMEOUT --cli-timeout $CLI_TIMEOUT --output $REMOTE_ROOT_JSON'" 2>&1)"
ROOT_STATUS=$?
set -e
printf '%s\n' "$ROOT_OUTPUT" >"$OUT_DIR/root-console.log"
printf 'root_exit=%s\n' "$ROOT_STATUS" | tee -a "$OUT_DIR/status.txt"

echo "== 4) Pull JSON artifacts =="
adb -s "$SERIAL" pull "$REMOTE_TERMUX_JSON" "$OUT_DIR/termux-uid-trace.json" >/dev/null || true
adb -s "$SERIAL" pull "$REMOTE_ROOT_JSON" "$OUT_DIR/root-trace.json" >/dev/null || true

echo "== 5) Cleanup remote temp files =="
adb -s "$SERIAL" shell "rm -f '$REMOTE_SCRIPT' '$REMOTE_TERMUX_JSON' '$REMOTE_ROOT_JSON'" >/dev/null || true

echo "Artifacts written to: $OUT_DIR"
echo "- $OUT_DIR/termux-uid-console.log"
echo "- $OUT_DIR/root-console.log"
echo "- $OUT_DIR/termux-uid-trace.json"
echo "- $OUT_DIR/root-trace.json"
