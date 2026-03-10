#!/usr/bin/env bash
set -euo pipefail

UDID="${1:-00008130-001C4CA030A1401C}"
OUT_DIR="${2:-/tmp/xtool-remote-records}"

echo "== 0) Root-side pymobiledevice3 state =="
sudo python3 - <<'PY'
from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers
from pathlib import Path

home = Path(get_home_folder())
print(f"pair_record_home={home}")
print(f"exists={home.exists()}")
if home.exists():
    files = sorted([p.name for p in home.glob('*')])
    print(f"files={files}")
print(f"remote_pair_identifiers={list(iter_remote_paired_identifiers())}")
PY

echo "== 1) Root remotepairing browse snapshot =="
sudo python3 - <<'PY'
import asyncio
import json
from pymobiledevice3.bonjour import browse_service

async def main():
    rem = await browse_service('_remotepairing._tcp.local', timeout=6)
    man = await browse_service('_remotepairing-manual-pairing._tcp.local', timeout=6)
    def norm(items):
        out = []
        for s in items:
            out.append({
                'instance': s.instance,
                'host': s.host,
                'port': s.port,
                'addresses': [a.ip for a in s.addresses],
                'properties': s.properties,
            })
        return out
    print('remotepairing=' + json.dumps(norm(rem), default=str))
    print('remotepairing_manual=' + json.dumps(norm(man), default=str))

asyncio.run(main())
PY

echo "== 2) Root tunnel candidate check =="
sudo python3 - "$UDID" <<'PY'
import asyncio
import json
import sys
from pymobiledevice3.remote.tunnel_service import get_remote_pairing_tunnel_services

udid = sys.argv[1]

async def main():
    services = await get_remote_pairing_tunnel_services(udid=udid)
    payload = [
        {
            'remote_identifier': s.remote_identifier,
            'hostname': s.hostname,
            'port': s.port,
        }
        for s in services
    ]
    print('tunnel_candidates=' + json.dumps(payload))

asyncio.run(main())
PY

echo "== 3) Export remote_* records from root home =="
mkdir -p "$OUT_DIR"
sudo sh -c 'set -e; src=/var/root/.pymobiledevice3; if [ -d "$src" ]; then cp -f "$src"/remote_* "'$OUT_DIR'"/ 2>/dev/null || true; fi'
sudo chown "$(id -u):$(id -g)" "$OUT_DIR"/* 2>/dev/null || true
chmod 600 "$OUT_DIR"/* 2>/dev/null || true
ls -la "$OUT_DIR"

echo "Done. If files exist, import with:"
echo "  ./scripts/termux-pymd3-remote-record-import.sh \"$OUT_DIR/<remote_file>\""
