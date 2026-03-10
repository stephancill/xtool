#!/usr/bin/env python3
import argparse
import asyncio
from pathlib import Path

from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers
from pymobiledevice3.remote.tunnel_service import RemotePairingTunnelService


async def main() -> int:
    parser = argparse.ArgumentParser(
        description="Attempt forced remotepairing and persist remote_* record"
    )
    parser.add_argument("--udid", default="00008130-001C4CA030A1401C")
    parser.add_argument("--timeout", type=float, default=8.0)
    args = parser.parse_args()

    print("Browsing _remotepairing._tcp.local ...")
    services = await browse_service("_remotepairing._tcp.local", timeout=args.timeout)
    if not services:
        print("No remotepairing services found")
        return 2

    first = services[0]
    ident = first.properties.get("identifier")
    if not ident:
        print("Service did not include identifier TXT record")
        return 3

    def _score(ip: str) -> tuple[int, str]:
        if "." not in ip:
            return (4, ip)
        if ip.startswith("192.168.") or ip.startswith("10.") or ip.startswith("172."):
            return (0, ip)
        if ip.startswith("169.254."):
            return (3, ip)
        return (1, ip)

    candidates = [a.ip for a in first.addresses]
    host = sorted(candidates, key=_score)[0]
    port = first.port
    if port is None:
        print("Service did not include a port")
        return 4

    print(f"Using service identifier={ident} host={host} port={port}")
    print("Keep iPhone unlocked; accept any pairing prompt if shown...")

    svc = RemotePairingTunnelService(ident, host, port)
    svc._reader, svc._writer = await asyncio.wait_for(
        asyncio.open_connection(host, port), timeout=10
    )

    try:
        await svc._attempt_pair_verify()
        print("Pair-verify handshake succeeded, starting pair flow...")
        await svc._pair()
        svc.save_pair_record()
        print(f"Saved remote pair record to: {svc.pair_record_path}")
    finally:
        await svc.close()

    home = Path(get_home_folder())
    print(f"pair_record_home={home}")
    print("files=", sorted([p.name for p in home.glob("remote_*")]))
    print("remote_pair_identifiers=", list(iter_remote_paired_identifiers()))
    return 0


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))
