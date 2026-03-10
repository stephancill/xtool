#!/bin/bash

set -euo pipefail

ADB_SERIAL="${ADB_SERIAL:-192.168.111.253:5555}"
UDID="${UDID:-00008130-001C4CA030A1401C}"
OUTFILE=""

TERMUX_UID="10210"
PREFIX="/data/data/com.termux/files/usr"
TERMUX_HOME="/data/data/com.termux/files/home"
TERMUX_TMPDIR="/data/data/com.termux/files/usr/tmp"
TERMUX_PATH="${PREFIX}/bin:/system/bin:/system/xbin"
USBMUXD_SOCKET="UNIX:${PREFIX}/var/run/usbmuxd"

usage() {
  cat <<EOF
Usage: $(basename "$0") [-s adb_serial] [-u udid] [-o output_file]

Collects a one-shot Android Termux diagnostic bundle for iOS discovery issues.

Defaults:
  adb_serial   ${ADB_SERIAL}
  udid         ${UDID}

Options:
  -o FILE      write report to FILE (also prints to stdout)
EOF
}

while getopts "s:u:o:h" opt; do
  case "$opt" in
    s) ADB_SERIAL="$OPTARG" ;;
    u) UDID="$OPTARG" ;;
    o) OUTFILE="$OPTARG" ;;
    h)
      usage
      exit 0
      ;;
    *)
      usage
      exit 1
      ;;
  esac
done

adb_shell() {
  adb -s "$ADB_SERIAL" shell "$1"
}

run_root() {
  adb_shell "su -c \"$1\""
}

run_termux() {
  local cmd="$1"
  adb_shell "su ${TERMUX_UID} -c \"PREFIX=${PREFIX} HOME=${TERMUX_HOME} TMPDIR=${TERMUX_TMPDIR} PATH=${TERMUX_PATH} USBMUXD_SOCKET_ADDRESS=${USBMUXD_SOCKET} ${cmd}\""
}

section() {
  local name="$1"
  printf "\n===== %s =====\n" "$name"
}

emit() {
  if [[ -n "$OUTFILE" ]]; then
    tee -a "$OUTFILE"
  else
    cat
  fi
}

if [[ -n "$OUTFILE" ]]; then
  : >"$OUTFILE"
fi

{
  echo "Diagnostic timestamp: $(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  echo "ADB serial: ${ADB_SERIAL}"
  echo "Target UDID: ${UDID}"

  section "ADB Device State"
  adb devices
  adb -s "$ADB_SERIAL" shell getprop ro.product.model

  section "Launcher Snapshot"
  run_root "ls -l ${PREFIX}/bin/xtool ${TERMUX_HOME}/bin/xtool ${TERMUX_HOME}/bin/squashfs-root/usr/bin/xtool"
  run_termux "sed -n '1,200p' ${PREFIX}/bin/xtool"

  section "usbmuxd Runtime"
  run_root "ps -A | grep usbmuxd || true"
  run_root "ls -l ${PREFIX}/var/run"
  run_root "ls -l ${PREFIX}/var/run/usbmuxd* || true"

  section "Raw xtool Discovery"
  run_termux "xtool devices --all --no-wait --raw-debug"
  run_termux "xtool devices --usb --no-wait --raw-debug"
  run_termux "xtool devices --network --no-wait --raw-debug"

  section "idevice Baseline"
  run_termux "idevice_id -l"
  run_termux "idevice_id -n"

  section "mDNS Baseline"
  run_termux "timeout 12 mdns-scan | grep -i apple-mobdev2 || true"

  section "Wireless Lockdown"
  run_termux "ideviceinfo -u ${UDID} -q com.apple.mobile.wireless_lockdown || true"

  section "Package Versions"
  run_termux "dpkg -l | ${PREFIX}/bin/grep -E 'libimobiledevice|libusbmuxd|usbmuxd|avahi|mdns' || true"
} | emit

if [[ -n "$OUTFILE" ]]; then
  echo
  echo "Wrote diagnostic bundle to: $OUTFILE"
fi
