#!/usr/bin/env python3
import asyncio
import traceback

from pymobiledevice3.remote.tunnel_service import (
    TunnelProtocol,
    get_remote_pairing_tunnel_services,
    start_tunnel,
)


async def main() -> None:
    services = await get_remote_pairing_tunnel_services()
    print("candidate_count", len(services))
    for service in services[:5]:
        print("candidate", service.remote_identifier, service.hostname, service.port)

    if not services:
        return

    service = services[0]
    for proto in (TunnelProtocol.QUIC, TunnelProtocol.TCP):
        try:
            async with start_tunnel(service, protocol=proto) as tunnel:
                print(
                    "tunnel_ok",
                    str(proto),
                    tunnel.address,
                    tunnel.port,
                    tunnel.interface,
                )
                return
        except Exception:
            print("tunnel_fail", str(proto))
            traceback.print_exc()


if __name__ == "__main__":
    asyncio.run(main())
