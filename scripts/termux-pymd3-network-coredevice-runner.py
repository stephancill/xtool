#!/usr/bin/env python3
import argparse
import asyncio
import json
import sys
from pathlib import Path

from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.lockdown import create_using_remote
from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers
from pymobiledevice3.remote.core_device.app_service import AppServiceService
from pymobiledevice3.remote.remote_service_discovery import (
    RemoteServiceDiscoveryService,
)
from pymobiledevice3.remote.tunnel_service import (
    TunnelProtocol,
    get_remote_pairing_tunnel_services,
    start_tunnel,
)
from pymobiledevice3.services.installation_proxy import InstallationProxyService


def _json_default(obj):
    if isinstance(obj, bytes):
        return obj.decode(errors="replace")
    return str(obj)


async def _run(args: argparse.Namespace) -> int:
    result: dict = {
        "pair_record_home": str(get_home_folder()),
        "remote_pair_identifiers": list(iter_remote_paired_identifiers()),
    }

    remotepairing = await browse_service(
        "_remotepairing._tcp.local", timeout=args.browse_timeout
    )
    result["remotepairing_services"] = [
        {
            "instance": s.instance,
            "host": s.host,
            "port": s.port,
            "addresses": [a.ip for a in s.addresses],
            "properties": s.properties,
        }
        for s in remotepairing
    ]

    services = await get_remote_pairing_tunnel_services()
    result["tunnel_service_candidates"] = [
        {
            "remote_identifier": s.remote_identifier,
            "hostname": s.hostname,
            "port": s.port,
        }
        for s in services
    ]

    if not services:
        result["status"] = "no_tunnel_candidates"
        print(json.dumps(result, indent=2, default=_json_default))
        return 2

    service = services[0]
    result["selected_service"] = {
        "remote_identifier": service.remote_identifier,
        "hostname": service.hostname,
        "port": service.port,
    }

    async with start_tunnel(service, protocol=TunnelProtocol.TCP) as tunnel:
        result["tunnel"] = {
            "interface": tunnel.interface,
            "address": tunnel.address,
            "port": tunnel.port,
            "protocol": str(tunnel.protocol),
        }

        rsd = RemoteServiceDiscoveryService((tunnel.address, tunnel.port))
        await rsd.connect()
        result["rsd"] = {
            "udid": rsd.udid,
            "product_type": rsd.product_type,
            "product_version": rsd.product_version,
        }

        lockdown_service = await rsd.start_lockdown_service(
            "com.apple.mobile.lockdown.remote.trusted"
        )
        lockdown = await create_using_remote(
            lockdown_service, identifier=rsd.udid, autopair=False
        )

        if args.app is not None:
            app_path = Path(args.app)
            if not app_path.exists():
                result["status"] = "missing_app_path"
                result["app_path"] = str(app_path)
                print(json.dumps(result, indent=2, default=_json_default))
                return 3

            await InstallationProxyService(lockdown=lockdown).install_from_local(
                app_path
            )
            result["installed_app"] = str(app_path)

        if args.bundle_id:
            launch_output = await AppServiceService(rsd).launch_application(
                bundle_id=args.bundle_id
            )
            result["launch"] = launch_output

    result["status"] = "ok"
    print(json.dumps(result, indent=2, default=_json_default))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Run CoreDevice-style tunnel install/launch flow in Termux"
    )
    parser.add_argument(
        "--app", help="Path to local .app/.ipa on Android Termux host", default=None
    )
    parser.add_argument(
        "--bundle-id",
        help="Bundle identifier to launch after tunnel start",
        default=None,
    )
    parser.add_argument("--browse-timeout", type=float, default=6.0)
    args = parser.parse_args()

    try:
        return asyncio.run(_run(args))
    except Exception as exc:
        print(
            json.dumps(
                {"status": "error", "error": str(exc), "type": type(exc).__name__},
                indent=2,
            )
        )
        return 1


if __name__ == "__main__":
    sys.exit(main())
