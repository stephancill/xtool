#!/usr/bin/env python3
import argparse
import asyncio
import json

from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.lockdown import create_using_usbmux


async def main_async(udid: str, settle: float, usbmux: str) -> dict:
    out = {"udid": udid}
    ld = await create_using_usbmux(serial=udid, usbmux_address=usbmux)
    try:
        out["wifi_before"] = await ld.get_enable_wifi_connections()
        await ld.set_enable_wifi_connections(False)
        await asyncio.sleep(settle)
        await ld.set_enable_wifi_connections(True)
        await asyncio.sleep(settle)
        out["wifi_after"] = await ld.get_enable_wifi_connections()
    finally:
        await ld.close()

    manual = await browse_service("_remotepairing-manual-pairing._tcp.local", timeout=8)
    remote = await browse_service("_remotepairing._tcp.local", timeout=8)

    out["manual_count"] = len(manual)
    out["remote_count"] = len(remote)
    out["manual"] = [
        {
            "instance": s.instance,
            "host": s.host,
            "port": s.port,
            "addresses": [a.ip for a in s.addresses],
            "properties": s.properties,
        }
        for s in manual
    ]
    out["remote"] = [
        {
            "instance": s.instance,
            "host": s.host,
            "port": s.port,
            "addresses": [a.ip for a in s.addresses],
            "properties": s.properties,
        }
        for s in remote[:2]
    ]
    return out


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Toggle wireless_lockdown and check manual-pair service"
    )
    parser.add_argument("--udid", default="00008130-001C4CA030A1401C")
    parser.add_argument("--settle", type=float, default=2.0)
    parser.add_argument(
        "--usbmux", default="/data/data/com.termux/files/usr/var/run/usbmuxd"
    )
    args = parser.parse_args()
    payload = asyncio.run(main_async(args.udid, args.settle, args.usbmux))
    print(json.dumps(payload, indent=2, default=str))


if __name__ == "__main__":
    main()
