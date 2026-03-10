#!/usr/bin/env python3
import argparse
import asyncio
import contextlib
import json
import os
import platform
import socket
import subprocess
import sys
import time
import traceback
from pathlib import Path

from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.pair_records import get_home_folder, iter_remote_paired_identifiers
from pymobiledevice3.remote.tunnel_service import (
    create_core_device_service_using_remotepairing_manual_pairing,
    create_core_device_tunnel_service_using_remotepairing,
    get_remote_pairing_tunnel_services,
)


def _json_default(obj):
    if isinstance(obj, bytes):
        return obj.decode(errors="replace")
    return str(obj)


def _service_to_dict(service):
    return {
        "instance": service.instance,
        "host": service.host,
        "port": service.port,
        "addresses": [address.ip for address in service.addresses],
        "properties": service.properties,
    }


def _normalize_identifier(properties):
    value = properties.get("identifier")
    if value is None:
        value = properties.get(b"identifier")
    if isinstance(value, bytes):
        return value.decode(errors="replace")
    return value


def _pick_host(service):
    for addr in service.addresses:
        if "." in addr.ip:
            return addr.ip
    if service.addresses:
        return service.addresses[0].ip
    return service.host


def _run_cli(command, timeout):
    started = time.time()
    try:
        proc = subprocess.run(
            command,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return {
            "command": command,
            "exit_code": proc.returncode,
            "stdout": proc.stdout,
            "stderr": proc.stderr,
            "elapsed_sec": round(time.time() - started, 3),
        }
    except Exception:
        return {
            "command": command,
            "error": traceback.format_exc(),
            "elapsed_sec": round(time.time() - started, 3),
        }


async def _run(args):
    started = time.time()
    result = {
        "timestamp_unix": int(started),
        "host": socket.gethostname(),
        "platform": platform.platform(),
        "python": sys.version,
        "cwd": os.getcwd(),
        "pair_record_home": str(get_home_folder()),
        "remote_pair_identifiers": list(iter_remote_paired_identifiers()),
        "events": [],
    }

    def event(stage, detail, **kwargs):
        entry = {
            "t_sec": round(time.time() - started, 3),
            "stage": stage,
            "detail": detail,
        }
        entry.update(kwargs)
        result["events"].append(entry)

    event("browse", "query remotepairing service")
    remotepairing = await browse_service(
        "_remotepairing._tcp.local", timeout=args.browse_timeout
    )
    result["remotepairing_services"] = [_service_to_dict(s) for s in remotepairing]
    event("browse", "remotepairing complete", count=len(remotepairing))

    event("browse", "query manual pairing service")
    manual_pairing = await browse_service(
        "_remotepairing-manual-pairing._tcp.local", timeout=args.browse_timeout
    )
    result["manual_pairing_services"] = [_service_to_dict(s) for s in manual_pairing]
    event("browse", "manual pairing complete", count=len(manual_pairing))

    event("api", "query get_remote_pairing_tunnel_services")
    try:
        services = await get_remote_pairing_tunnel_services()
        result["tunnel_service_candidates"] = [
            {
                "remote_identifier": service.remote_identifier,
                "hostname": service.hostname,
                "port": service.port,
            }
            for service in services
        ]
        event("api", "tunnel candidate query complete", count=len(services))
    except Exception:
        result["tunnel_service_candidates_error"] = traceback.format_exc()
        event("api", "tunnel candidate query failed")

    result["manual_pair_attempts"] = []
    result["direct_remotepairing_connect_attempts"] = []
    candidate_services = []
    for service in manual_pairing:
        candidate_services.append(("manual", service))
    for service in remotepairing:
        candidate_services.append(("remotepairing", service))

    seen = set()
    for source, service in candidate_services:
        identifier = _normalize_identifier(service.properties)
        host = _pick_host(service)
        port = service.port
        dedupe_key = (source, identifier, host, port)
        if dedupe_key in seen:
            continue
        seen.add(dedupe_key)
        attempt = {
            "source": source,
            "identifier": identifier,
            "host": host,
            "port": port,
        }
        if not identifier:
            attempt["status"] = "skipped"
            attempt["reason"] = "missing identifier"
            result["manual_pair_attempts"].append(attempt)
            continue
        event(
            "pair",
            "attempt manual pairing helper",
            source=source,
            identifier=identifier,
        )
        t0 = time.time()
        try:
            svc = await asyncio.wait_for(
                create_core_device_service_using_remotepairing_manual_pairing(
                    identifier, host, port
                ),
                timeout=args.pair_timeout,
            )
            attempt["status"] = "ok"
            attempt["remote_identifier"] = getattr(svc, "remote_identifier", None)
            attempt["elapsed_sec"] = round(time.time() - t0, 3)
            event("pair", "manual pairing helper succeeded", source=source)
        except Exception:
            attempt["status"] = "error"
            attempt["elapsed_sec"] = round(time.time() - t0, 3)
            attempt["error"] = traceback.format_exc()
            event("pair", "manual pairing helper failed", source=source)
        result["manual_pair_attempts"].append(attempt)

        direct_attempt = {
            "source": source,
            "identifier": identifier,
            "host": host,
            "port": port,
        }
        if not identifier:
            direct_attempt["status"] = "skipped"
            direct_attempt["reason"] = "missing identifier"
            result["direct_remotepairing_connect_attempts"].append(direct_attempt)
            continue

        event(
            "pair",
            "attempt direct remotepairing connect",
            source=source,
            identifier=identifier,
        )
        t1 = time.time()
        conn = None
        try:
            conn = await asyncio.wait_for(
                create_core_device_tunnel_service_using_remotepairing(
                    identifier,
                    host,
                    port,
                    autopair=args.direct_autopair,
                ),
                timeout=args.pair_timeout,
            )
            direct_attempt["status"] = "ok"
            direct_attempt["remote_identifier"] = getattr(
                conn, "remote_identifier", None
            )
            direct_attempt["elapsed_sec"] = round(time.time() - t1, 3)
            event("pair", "direct remotepairing connect succeeded", source=source)
        except Exception:
            direct_attempt["status"] = "error"
            direct_attempt["elapsed_sec"] = round(time.time() - t1, 3)
            direct_attempt["error"] = traceback.format_exc()
            event("pair", "direct remotepairing connect failed", source=source)
        finally:
            if conn is not None:
                with contextlib.suppress(Exception):
                    await conn.close()
        result["direct_remotepairing_connect_attempts"].append(direct_attempt)

    if args.include_cli:
        event("cli", "run pymobiledevice3 cli commands")
        py = sys.executable
        result["cli"] = {
            "remote_browse": _run_cli(
                [
                    py,
                    "-m",
                    "pymobiledevice3",
                    "--verbose",
                    str(args.verbose),
                    "remote",
                    "browse",
                ],
                timeout=args.cli_timeout,
            ),
            "remote_pair": _run_cli(
                [
                    py,
                    "-m",
                    "pymobiledevice3",
                    "--verbose",
                    str(args.verbose),
                    "remote",
                    "pair",
                ],
                timeout=args.cli_timeout,
            ),
            "remote_start_tunnel": _run_cli(
                [
                    py,
                    "-m",
                    "pymobiledevice3",
                    "--verbose",
                    str(args.verbose),
                    "remote",
                    "start-tunnel",
                    "-t",
                    "wifi",
                    "--script-mode",
                ],
                timeout=args.cli_timeout,
            ),
        }
        event("cli", "cli commands complete")

    result["remote_pair_identifiers_after"] = list(iter_remote_paired_identifiers())
    result["elapsed_sec"] = round(time.time() - started, 3)
    return result


def main():
    parser = argparse.ArgumentParser(
        description="Collect detailed RemotePairing/tunnel diagnostics"
    )
    parser.add_argument("--browse-timeout", type=float, default=8.0)
    parser.add_argument("--pair-timeout", type=float, default=20.0)
    parser.add_argument("--cli-timeout", type=int, default=60)
    parser.add_argument("--verbose", type=int, default=3)
    parser.add_argument("--direct-autopair", action="store_true")
    parser.add_argument("--include-cli", action="store_true")
    parser.add_argument("--output", default="")
    args = parser.parse_args()

    payload = asyncio.run(_run(args))
    text = json.dumps(payload, indent=2, default=_json_default)

    if args.output:
        Path(args.output).write_text(text + "\n", encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
