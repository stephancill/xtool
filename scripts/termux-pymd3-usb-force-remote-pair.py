#!/usr/bin/env python3
import argparse
import asyncio
import ipaddress
import json
import subprocess
import traceback
from pathlib import Path

from pymobiledevice3.lockdown import create_using_usbmux
from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers
from pymobiledevice3.remote.remote_service_discovery import (
    RemoteServiceDiscoveryService,
)
from pymobiledevice3.remote.tunnel_service import (
    CoreDeviceTunnelProxy,
    create_core_device_tunnel_service_using_rsd,
)


async def _run(udid: str | None, timeout: float, usbmux: str) -> dict:
    result: dict = {
        "pair_record_home": str(get_home_folder()),
        "remote_pair_identifiers_before": list(iter_remote_paired_identifiers()),
        "udid": udid,
        "usbmux": usbmux,
    }

    lockdown = None
    proxy = None
    rsd = None
    coredevice = None

    try:
        lockdown = await asyncio.wait_for(
            create_using_usbmux(serial=udid, usbmux_address=usbmux), timeout=timeout
        )
        result["lockdown"] = {
            "udid": lockdown.udid,
            "product_version": lockdown.product_version,
        }

        proxy = await asyncio.wait_for(
            CoreDeviceTunnelProxy.create(lockdown), timeout=timeout
        )

        async with proxy.start_tcp_tunnel() as tunnel:
            result["proxy_tunnel"] = {
                "interface": tunnel.interface,
                "address": tunnel.address,
                "port": tunnel.port,
            }

            rsd = RemoteServiceDiscoveryService((tunnel.address, tunnel.port))
            try:
                await asyncio.wait_for(rsd.connect(), timeout=timeout)
            except OSError as exc:
                if getattr(exc, "errno", None) == 101:
                    network = ipaddress.IPv6Interface(f"{tunnel.address}/64").network
                    result["ipv6_route_fix"] = {
                        "attempted": True,
                        "network": str(network),
                    }
                    subprocess.run(
                        [
                            "ip",
                            "-6",
                            "rule",
                            "add",
                            "to",
                            str(network),
                            "lookup",
                            "1027",
                            "priority",
                            "12000",
                        ],
                        check=False,
                        capture_output=True,
                        text=True,
                    )
                    await asyncio.wait_for(rsd.connect(), timeout=timeout)
                else:
                    raise
            result["rsd"] = {
                "udid": rsd.udid,
                "product_version": rsd.product_version,
                "product_type": rsd.product_type,
            }

            coredevice = await asyncio.wait_for(
                create_core_device_tunnel_service_using_rsd(rsd, autopair=True),
                timeout=timeout,
            )
            result["coredevice"] = {
                "remote_identifier": coredevice.remote_identifier,
                "pair_record_path": str(coredevice.pair_record_path),
                "pair_record_exists": bool(coredevice.pair_record_path.exists()),
            }

        result["status"] = "ok"
    except Exception:
        result["status"] = "error"
        result["error"] = traceback.format_exc()
    finally:
        if coredevice is not None:
            try:
                await coredevice.close()
            except Exception:
                pass
        if rsd is not None:
            try:
                await rsd.close()
            except Exception:
                pass
        if proxy is not None:
            try:
                await proxy.close()
            except Exception:
                pass
        if lockdown is not None:
            try:
                await lockdown.close()
            except Exception:
                pass

    home = Path(get_home_folder())
    result["remote_files_after"] = sorted([p.name for p in home.glob("remote_*")])
    result["remote_pair_identifiers_after"] = list(iter_remote_paired_identifiers())
    return result


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Try USB CoreDevice path and observe remote_* creation"
    )
    parser.add_argument("--udid", default=None)
    parser.add_argument("--timeout", type=float, default=30.0)
    parser.add_argument(
        "--usbmux",
        default="/data/data/com.termux/files/usr/var/run/usbmuxd",
    )
    args = parser.parse_args()

    payload = asyncio.run(_run(args.udid, args.timeout, args.usbmux))
    print(json.dumps(payload, indent=2))


if __name__ == "__main__":
    main()
