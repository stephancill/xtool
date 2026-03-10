#!/usr/bin/env python3
import argparse
import asyncio
import json
import time
import traceback

from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers
from pymobiledevice3.remote.tunnel_service import (
    create_core_device_service_using_remotepairing_manual_pairing,
)


def _to_payload(items):
    return [
        {
            "instance": s.instance,
            "host": s.host,
            "port": s.port,
            "addresses": [a.ip for a in s.addresses],
            "properties": s.properties,
        }
        for s in items
    ]


def _identifier(props):
    value = props.get("identifier") or props.get(b"identifier")
    if isinstance(value, bytes):
        return value.decode(errors="replace")
    return value


def _host(service):
    return next((a.ip for a in service.addresses if "." in a.ip), service.host)


async def main_async(timeout: int, interval: float):
    started = time.time()
    result = {
        "pair_record_home": str(get_home_folder()),
        "before": list(iter_remote_paired_identifiers()),
        "polls": [],
    }

    while time.time() - started < timeout:
        manual = await browse_service(
            "_remotepairing-manual-pairing._tcp.local", timeout=4
        )
        remote = await browse_service("_remotepairing._tcp.local", timeout=4)
        poll = {
            "t": round(time.time() - started, 1),
            "manual_count": len(manual),
            "remote_count": len(remote),
        }
        result["polls"].append(poll)

        if manual:
            svc = manual[0]
            ident = _identifier(svc.properties)
            host = _host(svc)
            port = svc.port
            result["manual_service"] = {
                "identifier": ident,
                "host": host,
                "port": port,
            }
            try:
                paired = (
                    await create_core_device_service_using_remotepairing_manual_pairing(
                        ident, host, port, autopair=True
                    )
                )
                result["pair_attempt"] = {
                    "status": "ok",
                    "remote_identifier": getattr(paired, "remote_identifier", None),
                }
                await paired.close()
            except Exception:
                result["pair_attempt"] = {
                    "status": "error",
                    "error": traceback.format_exc(),
                }
            break

        await asyncio.sleep(interval)

    result["manual_snapshot"] = _to_payload(
        await browse_service("_remotepairing-manual-pairing._tcp.local", timeout=4)
    )
    result["remotepairing_snapshot"] = _to_payload(
        await browse_service("_remotepairing._tcp.local", timeout=4)
    )
    result["after"] = list(iter_remote_paired_identifiers())
    result["elapsed_sec"] = round(time.time() - started, 2)
    print(json.dumps(result, indent=2, default=str))


def main():
    parser = argparse.ArgumentParser(
        description="Watch for manual-pairing service and pair immediately"
    )
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--interval", type=float, default=2.0)
    args = parser.parse_args()
    asyncio.run(main_async(args.timeout, args.interval))


if __name__ == "__main__":
    main()
