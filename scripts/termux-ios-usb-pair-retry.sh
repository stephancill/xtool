#!/bin/bash

set -euo pipefail

ADB_SERIAL="${ADB_SERIAL:-192.168.111.253:5555}"
UDID="${UDID:-00008130-001C4CA030A1401C}"
ATTEMPTS="${ATTEMPTS:-8}"
WAIT_SECONDS="${WAIT_SECONDS:-3}"

TERMUX_UID="10210"
PREFIX="/data/data/com.termux/files/usr"
TERMUX_HOME="/data/data/com.termux/files/home"
TERMUX_TMPDIR="/data/data/com.termux/files/usr/tmp"
TERMUX_PATH="${PREFIX}/bin:/system/bin:/system/xbin"
USBMUXD_SOCKET="UNIX:${PREFIX}/var/run/usbmuxd"
USBMUXD_BIN="${PREFIX}/bin/usbmuxd"
USBMUXD_LOG="${TERMUX_HOME}/tmp/usbmuxd.log"

usage() {
  cat <<EOF
Usage: $(basename "$0") [-s adb_serial] [-u udid] [-a attempts] [-w wait_seconds]

Retries Android host-mode + usbmuxd recovery until idevice_id sees the iPhone,
then runs pairing and prints wireless lockdown status.

Defaults:
  adb_serial   ${ADB_SERIAL}
  udid         ${UDID}
  attempts     ${ATTEMPTS}
  wait_seconds ${WAIT_SECONDS}
EOF
}

while getopts "s:u:a:w:h" opt; do
  case "$opt" in
    s) ADB_SERIAL="$OPTARG" ;;
    u) UDID="$OPTARG" ;;
    a) ATTEMPTS="$OPTARG" ;;
    w) WAIT_SECONDS="$OPTARG" ;;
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

start_usbmuxd() {
  run_root "pkill usbmuxd || true; rm -f ${PREFIX}/var/run/usbmuxd ${PREFIX}/var/run/usbmuxd.pid; ${USBMUXD_BIN} -f -v -l ${USBMUXD_LOG} >/dev/null 2>&1 &"
}

force_host_mode() {
  run_root "echo source > /sys/class/typec/port0/power_role; echo host > /sys/class/typec/port0/data_role; svc usb resetUsbPort 0"
}

check_udid() {
  local output
  output="$(run_termux "idevice_id -l" | tr -d '\r')"
  if [[ -n "$output" ]] && grep -Fq "$UDID" <<<"$output"; then
    return 0
  fi
  return 1
}

echo "Using ADB device: ${ADB_SERIAL}"
echo "Target UDID: ${UDID}"

for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
  echo "Attempt ${attempt}/${ATTEMPTS}: forcing host mode and restarting usbmuxd"
  force_host_mode
  start_usbmuxd
  sleep "$WAIT_SECONDS"

  if check_udid; then
    echo "iPhone detected via idevice_id -l"
    run_termux "idevicepair validate || true"
    run_termux "idevicepair pair"
    run_termux "ideviceinfo -u ${UDID} -q com.apple.mobile.wireless_lockdown || true"
    echo "Pairing path completed"
    exit 0
  fi

  echo "UDID not visible yet; retrying"
done

echo "Failed after ${ATTEMPTS} attempts."
echo "Inspect usbmuxd log on device: ${USBMUXD_LOG}"
exit 1
