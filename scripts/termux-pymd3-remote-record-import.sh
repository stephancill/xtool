#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: $0 <local-remote-record-file> [serial]"
  echo "Example: $0 /tmp/remote_714AE5BD-91F4-44A3-8867-AD714FA3FA39.plist 192.168.111.253:5555"
  exit 1
fi

LOCAL_FILE="$1"
SERIAL="${2:-192.168.111.253:5555}"

if [ ! -f "$LOCAL_FILE" ]; then
  echo "FAIL: file not found: $LOCAL_FILE"
  exit 1
fi

BASENAME="$(basename "$LOCAL_FILE")"
if ! printf '%s' "$BASENAME" | grep -Eq '^remote_'; then
  echo "WARN: file name does not start with remote_: $BASENAME"
fi

REMOTE_TMP="/data/local/tmp/$BASENAME"
REMOTE_HOME="/data/data/com.termux/files/home/.pymobiledevice3"
REMOTE_DEST="$REMOTE_HOME/$BASENAME"

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Push file to Android tmp =="
adb -s "$SERIAL" push "$LOCAL_FILE" "$REMOTE_TMP" >/dev/null
adb -s "$SERIAL" shell "ls -l '$REMOTE_TMP'"

echo "== 2) Install into Termux pair-record home =="
adb -s "$SERIAL" shell "su -c 'mkdir -p $REMOTE_HOME && chown -R 10210:10210 $REMOTE_HOME && chmod 700 $REMOTE_HOME && cp $REMOTE_TMP $REMOTE_DEST && chown 10210:10210 $REMOTE_DEST && chmod 600 $REMOTE_DEST && rm -f $REMOTE_TMP'"

echo "== 3) Verify on-device records =="
adb -s "$SERIAL" shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin python3 -c \"from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers; import json; print(\\\"pair_record_home=\\\" + str(get_home_folder())); print(\\\"remote_pair_identifiers=\\\" + json.dumps(list(iter_remote_paired_identifiers())))\"'"

echo "PASS: remote record imported"
