#!/usr/bin/env python3
import argparse
import asyncio

from pymobiledevice3.bonjour import browse_service


async def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--timeout", type=float, default=6.0)
    args = parser.parse_args()

    names = [
        "_apple-mobdev2._tcp.local",
        "_remotepairing._tcp.local",
        "_remotepairing-manual-pairing._tcp.local",
    ]

    for name in names:
        results = await browse_service(name, timeout=args.timeout)
        print(name, len(results))
        for service in results[:3]:
            print(
                "  svc",
                service.instance,
                service.host,
                service.port,
                [address.ip for address in service.addresses],
                service.properties,
            )


if __name__ == "__main__":
    asyncio.run(main())
