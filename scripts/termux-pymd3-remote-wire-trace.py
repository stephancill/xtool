#!/usr/bin/env python3
import argparse
import asyncio
import json
import time
import traceback

from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.remote.tunnel_service import (
    RemotePairingManualPairingService,
    RemotePairingTunnelService,
)


def _pick_service(services):
    if not services:
        return None
    first = services[0]
    identifier = first.properties.get("identifier") or first.properties.get(
        b"identifier"
    )
    if isinstance(identifier, bytes):
        identifier = identifier.decode(errors="replace")
    host = next((a.ip for a in first.addresses if "." in a.ip), first.host)
    return identifier, host, first.port


def _install_tracing(events):
    def wrap_method(cls, method_name):
        original = getattr(cls, method_name)

        async def wrapped(self, *args, **kwargs):
            t0 = time.time()
            events.append(
                {"event": "enter", "method": f"{cls.__name__}.{method_name}", "t": t0}
            )
            try:
                result = await original(self, *args, **kwargs)
                entry = {
                    "event": "ok",
                    "method": f"{cls.__name__}.{method_name}",
                    "elapsed": round(time.time() - t0, 3),
                }
                if isinstance(result, (bool, int, float, str)) or result is None:
                    entry["return"] = result
                events.append(entry)
                return result
            except Exception:
                events.append(
                    {
                        "event": "error",
                        "method": f"{cls.__name__}.{method_name}",
                        "elapsed": round(time.time() - t0, 3),
                        "error": traceback.format_exc(),
                    }
                )
                raise

        setattr(cls, method_name, wrapped)

    # Manual pairing path
    wrap_method(RemotePairingManualPairingService, "connect")
    wrap_method(RemotePairingManualPairingService, "_attempt_pair_verify")
    wrap_method(RemotePairingManualPairingService, "_validate_pairing")
    wrap_method(RemotePairingManualPairingService, "_pair")
    wrap_method(RemotePairingManualPairingService, "_request_pair_consent")
    wrap_method(RemotePairingManualPairingService, "receive_response")

    # Remotepairing connect path
    wrap_method(RemotePairingTunnelService, "connect")
    wrap_method(RemotePairingTunnelService, "_attempt_pair_verify")
    wrap_method(RemotePairingTunnelService, "_validate_pairing")
    wrap_method(RemotePairingTunnelService, "_pair")
    wrap_method(RemotePairingTunnelService, "_request_pair_consent")
    wrap_method(RemotePairingTunnelService, "receive_response")


async def _attempt(service_cls, identifier, host, port, timeout):
    svc = service_cls(identifier, host, port)
    try:
        await asyncio.wait_for(svc.connect(autopair=True), timeout=timeout)
        return {"status": "ok"}
    except Exception:
        return {"status": "error", "error": traceback.format_exc()}
    finally:
        try:
            await svc.close()
        except Exception:
            pass


async def main_async(timeout):
    payload = {}
    services = await browse_service("_remotepairing._tcp.local", timeout=6)
    payload["service_count"] = len(services)
    picked = _pick_service(services)
    if picked is None:
        payload["status"] = "no_service"
        return payload

    identifier, host, port = picked
    payload["target"] = {"identifier": identifier, "host": host, "port": port}

    manual_events = []
    _install_tracing(manual_events)

    payload["manual_pairing"] = await _attempt(
        RemotePairingManualPairingService, identifier, host, port, timeout
    )
    payload["manual_pairing"]["events"] = manual_events

    direct_events = []
    _install_tracing(direct_events)
    payload["direct_remotepairing"] = await _attempt(
        RemotePairingTunnelService, identifier, host, port, timeout
    )
    payload["direct_remotepairing"]["events"] = direct_events

    payload["status"] = "done"
    return payload


def main():
    parser = argparse.ArgumentParser(
        description="Deep trace RemotePairing state transitions"
    )
    parser.add_argument("--timeout", type=float, default=25.0)
    args = parser.parse_args()
    result = asyncio.run(main_async(args.timeout))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
