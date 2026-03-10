#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
WHEEL_DIR="${2:-/data/data/com.termux/files/home/tmp/pmd3-wheels}"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'

run_termux() {
  adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; $1'"
}

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Wheel cache sanity =="
run_termux "ls '$WHEEL_DIR' >/dev/null"

echo "== 2) Install tunnel-critical deps from offline cache =="
run_termux "pip install --user --no-index --find-links '$WHEEL_DIR' opack2 pytun-pmd3"

echo "== 3) Install optional pure-python deps from offline cache =="
set +e
OPTIONAL_OUT="$(run_termux "pip install --user --no-index --find-links '$WHEEL_DIR' asn1 bpylist2 daemonize defusedxml developer_disk_image gpxpy ipsw_parser parameter_decorators plumbum pycrashreport pygnuutils pykdebugparser python-pcapng pyusb srptools uvicorn xonsh" 2>&1)"
OPTIONAL_STATUS=$?
set -e
printf '%s\n' "$OPTIONAL_OUT"
if [ "$OPTIONAL_STATUS" -ne 0 ]; then
  echo "INFO: optional dependency batch had failures (expected for some platform wheels)."
fi

echo "== 4) Current tunnel import status =="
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

echo "Done."
