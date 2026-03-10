#!/usr/bin/env python3
import asyncio

from pymobiledevice3.bonjour import browse_service


async def main() -> None:
    names = [
        "_remoted._tcp.local",
        "_remotepairing._tcp.local",
        "_remotepairing-manual-pairing._tcp.local",
        "_apple-mobdev2._tcp.local",
    ]
    for name in names:
        results = await browse_service(name, timeout=8)
        print(name, len(results))
        for service in results[:3]:
            print(
                "  svc",
                service.instance,
                service.host,
                service.port,
                [a.ip for a in service.addresses],
                service.properties,
            )


if __name__ == "__main__":
    asyncio.run(main())
