#!/usr/bin/env bash
set -euo pipefail

SERIAL="${1:-192.168.111.253:5555}"
QH3_SRC="${2:-/data/data/com.termux/files/home/tmp/qh3-build-offline/qh3-1.5.6}"

TERMUX_ENV='export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin'

run_termux() {
  adb -s "$SERIAL" shell "su 10210 -c '$TERMUX_ENV; $1'"
}

echo "== 0) ADB link =="
adb connect "$SERIAL" >/dev/null
adb -s "$SERIAL" shell getprop ro.product.model

echo "== 1) Install tunnel-critical Python deps =="
run_termux "pip install --user --no-index --find-links /data/data/com.termux/files/home/tmp/pmd3-wheels opack2 pytun-pmd3"
run_termux "pip install --user --no-index --find-links /data/data/com.termux/files/home/tmp/pmd3-wheels srptools asn1 bpylist2 daemonize defusedxml plumbum pyusb python-pcapng parameter_decorators pygnuutils xonsh"

echo "== 2) Rebuild qh3 with Android-safe flags =="
run_termux "cd '$QH3_SRC' && ANDROID_API_LEVEL=36 AWS_LC_SYS_NO_ASM=1 MATURIN_PEP517_ARGS='--profile dev' CARGO_BUILD_JOBS=1 pip install --user --force-reinstall --no-build-isolation --no-cache-dir ."

echo "== 3) Patch pymobiledevice3 remote CLI lazy import =="
REMOTE_PY="/data/data/com.termux/files/home/.local/lib/python3.12/site-packages/pymobiledevice3/cli/remote.py"
TMP_REMOTE="$(mktemp /tmp/pmd3-remote.XXXXXX.py)"
adb -s "$SERIAL" pull "$REMOTE_PY" "$TMP_REMOTE" >/dev/null

python3 - "$TMP_REMOTE" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text()

old_import = "from pymobiledevice3.tunneld.server import TunneldRunner\n"
new_import = (
    "try:\n"
    "    from pymobiledevice3.tunneld.server import TunneldRunner\n"
    "except Exception:  # optional tunneld deps may be missing on Termux\n"
    "    TunneldRunner = None\n"
)

if old_import in text and new_import not in text:
    text = text.replace(old_import, new_import)

guard_line = "    if not verify_tunnel_imports():\n"
guard_insert = (
    "    if TunneldRunner is None:\n"
    "        raise typer.BadParameter(\"tunneld server dependencies are unavailable on this host\")\n"
)

if guard_insert not in text:
    text = text.replace(guard_line, guard_insert + guard_line)

path.write_text(text)
PY

adb -s "$SERIAL" push "$TMP_REMOTE" /data/local/tmp/remote.py >/dev/null
adb -s "$SERIAL" shell "su -c 'cp /data/local/tmp/remote.py $REMOTE_PY && chown 10210:10210 $REMOTE_PY'"
rm -f "$TMP_REMOTE"

echo "== 4) Verify qh3 import =="
run_termux "python3 -c 'import qh3; print(qh3.__version__)'"

echo "Done. Next: ./scripts/termux-pymd3-tunnel-probe.sh"
