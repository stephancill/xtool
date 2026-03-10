#!/usr/bin/env python3
import argparse
import asyncio
import hashlib
import json
import plistlib
import traceback
from typing import Any, cast

from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.remote.tunnel_service import (
    PairingDataComponentTLVBuf,
    RemotePairingTunnelService,
)


def _sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _summarize_pair_record(path):
    out = {
        "path": str(path),
        "exists": path.exists(),
    }
    if not path.exists():
        return out

    try:
        payload = plistlib.loads(path.read_bytes())
    except Exception:
        out["read_error"] = traceback.format_exc()
        return out

    private_key = payload.get("private_key", b"")
    public_key = payload.get("public_key", b"")
    remote_unlock_host_key = payload.get("remote_unlock_host_key", "")

    if isinstance(private_key, bytes):
        out["private_key_len"] = len(private_key)
        out["private_key_sha256"] = _sha256_hex(private_key)
    if isinstance(public_key, bytes):
        out["public_key_len"] = len(public_key)
        out["public_key_sha256"] = _sha256_hex(public_key)

    if isinstance(remote_unlock_host_key, bytes):
        out["remote_unlock_host_key_sha256"] = _sha256_hex(remote_unlock_host_key)
        out["remote_unlock_host_key_len"] = len(remote_unlock_host_key)
    elif isinstance(remote_unlock_host_key, str):
        out["remote_unlock_host_key_sha256"] = _sha256_hex(
            remote_unlock_host_key.encode()
        )
        out["remote_unlock_host_key_len"] = len(remote_unlock_host_key)

    return out


def _pick_service(services):
    if not services:
        return None
    first = services[0]
    props = first.properties or {}
    identifier = props.get("identifier") or props.get(b"identifier")
    if isinstance(identifier, bytes):
        identifier = identifier.decode(errors="replace")
    host = next((a.ip for a in first.addresses if "." in a.ip), first.host)
    return identifier, host, first.port


def _parse_tlv_entries(raw):
    try:
        decoded = PairingDataComponentTLVBuf.parse(raw)
        out = []
        for item in decoded:
            t = item["type"]
            data = item["data"]
            out.append(
                {
                    "type_id": int(t),
                    "type_name": str(t),
                    "data_len": len(data),
                    "data_hex": data.hex(),
                }
            )
        return out
    except Exception:
        return []


async def run(timeout_seconds, host_identifier_override=""):
    payload = {
        "services": {},
        "trace": {
            "verifyManualPairing": [],
        },
    }

    services = await browse_service("_remotepairing._tcp.local", timeout=6)
    payload["services"]["remotepairing_count"] = len(services)
    picked = _pick_service(services)
    if picked is None:
        payload["status"] = "no_remotepairing_service"
        return payload

    identifier, host, port = picked
    if not isinstance(identifier, str) or not identifier:
        payload["status"] = "bad_identifier"
        return payload
    if not isinstance(host, str) or not host:
        payload["status"] = "bad_host"
        return payload
    if not isinstance(port, int):
        payload["status"] = "bad_port"
        return payload

    payload["target"] = {
        "identifier": identifier,
        "host": host,
        "port": port,
    }

    identifier_s = cast(str, identifier)
    host_s = cast(str, host)
    port_i = cast(int, port)

    svc = RemotePairingTunnelService(identifier_s, host_s, port_i)
    if host_identifier_override:
        svc.identifier = host_identifier_override

    orig_send_recv = svc._send_receive_pairing_data
    orig_validate = svc._validate_pairing

    async def wrapped_send_recv(pairing_data):
        kind = pairing_data.get("kind")
        start_new = pairing_data.get("startNewSession")
        request_raw = pairing_data.get("data", b"")
        response_raw = await orig_send_recv(pairing_data)
        if kind == "verifyManualPairing":
            payload["trace"]["verifyManualPairing"].append(
                {
                    "startNewSession": bool(start_new),
                    "request_tlv": _parse_tlv_entries(request_raw),
                    "response_tlv": _parse_tlv_entries(response_raw),
                    "response_len": len(response_raw),
                }
            )
        return response_raw

    async def wrapped_validate_pairing():
        result = await orig_validate()
        payload["trace"]["validate_result"] = result
        return result

    svc._send_receive_pairing_data = wrapped_send_recv
    svc._validate_pairing = wrapped_validate_pairing

    try:
        await asyncio.wait_for(svc.connect(autopair=True), timeout=timeout_seconds)
        payload["connect_status"] = "ok"
    except Exception:
        payload["connect_status"] = "error"
        payload["connect_error"] = traceback.format_exc()
    finally:
        handshake_info = cast(dict[str, Any], getattr(svc, "handshake_info", {}) or {})
        peer_info = cast(dict[str, Any], handshake_info.get("peerDeviceInfo", {}) or {})
        payload["runtime"] = {
            "host_identifier": getattr(svc, "identifier", None),
            "x25519_pub_sha256": _sha256_hex(
                svc.x25519_private_key.public_key().public_bytes_raw()
            ),
            "handshake_peer_identifier": peer_info.get("identifier"),
            "handshake_peer_model": peer_info.get("model"),
        }
        payload["pair_record"] = _summarize_pair_record(svc.pair_record_path)
        try:
            await svc.close()
        except Exception:
            pass

    payload["status"] = "done"
    return payload


def main():
    parser = argparse.ArgumentParser(
        description="Inspect verifyManualPairing inputs/outputs"
    )
    parser.add_argument("--timeout", type=float, default=25.0)
    parser.add_argument("--output", default="")
    parser.add_argument("--host-identifier", default="")
    args = parser.parse_args()

    result = asyncio.run(run(args.timeout, args.host_identifier))
    encoded = json.dumps(result, indent=2)
    if args.output:
        with open(args.output, "w", encoding="utf-8") as f:
            f.write(encoded)
            f.write("\n")
    else:
        print(encoded)


if __name__ == "__main__":
    main()
