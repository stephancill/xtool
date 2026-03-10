import Foundation

#if !os(iOS)

public struct PyMobileDevice3LaunchResult: Sendable {
    public let pid: Int?
}

public enum PyMobileDevice3NetworkBridge {
    public static func install(app: URL, udid: String, timeout: TimeInterval?) throws {
        var args = ["--mode", "install", "--udid", udid, "--app", app.path]
        if let rsd = ProcessInfo.processInfo.environment["XTOOL_PYMD3_RSD"], !rsd.isEmpty {
            args.append(contentsOf: ["--rsd", rsd])
        }
        if let tcpHost = ProcessInfo.processInfo.environment["XTOOL_PYMD3_TCP_HOST"], !tcpHost.isEmpty {
            args.append(contentsOf: ["--tcp-host", tcpHost])
        }
        if let pairRecord = ProcessInfo.processInfo.environment["XTOOL_PYMD3_PAIR_RECORD"], !pairRecord.isEmpty {
            args.append(contentsOf: ["--pair-record", pairRecord])
        }
        if let timeout, timeout > 0 {
            args.append(contentsOf: ["--timeout", String(Int(timeout))])
        }
        _ = try run(args: args)
    }

    public static func launch(bundleID: String, udid: String, arguments: [String] = []) throws -> PyMobileDevice3LaunchResult {
        var args = ["--mode", "launch", "--udid", udid, "--bundle-id", bundleID]
        if let rsd = ProcessInfo.processInfo.environment["XTOOL_PYMD3_RSD"], !rsd.isEmpty {
            args.append(contentsOf: ["--rsd", rsd])
        }
        for argument in arguments {
            args.append(contentsOf: ["--arg", argument])
        }

        let output = try run(args: args)
        guard let data = output.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .init(pid: nil)
        }

        let pid = (json["pid"] as? NSNumber)?.intValue
        return .init(pid: pid)
    }

    private static func run(args: [String]) throws -> String {
        let scriptURL = try writeRunnerScript()
        defer { try? FileManager.default.removeItem(at: scriptURL) }

        let pythonOverride = ProcessInfo.processInfo.environment["XTOOL_PYMD3_PYTHON"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let envPath: String
        if FileManager.default.isExecutableFile(atPath: "/data/data/com.termux/files/usr/bin/env") {
            envPath = "/data/data/com.termux/files/usr/bin/env"
        } else {
            envPath = "/usr/bin/env"
        }

        let process = Process()
        let suCandidates = ["/product/bin/su", "/system/bin/su", "/system/xbin/su", "/sbin/su"]
        let suPath = suCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
        let shouldUseSu = suPath != nil && ProcessInfo.processInfo.environment["XTOOL_PYMD3_USE_SU"] == "1"

        if shouldUseSu {
            let prefix = "/data/data/com.termux/files/usr"
            let home = "/data/data/com.termux/files/home"
            let path = "\(home)/bin:\(prefix)/bin:/system/bin:/system/xbin"
            let pyPath = "\(home)/.local/lib/python3.12/site-packages"
            let pythonExecutable: String
            if let pythonOverride, !pythonOverride.isEmpty {
                pythonExecutable = pythonOverride
            } else if FileManager.default.isExecutableFile(atPath: "\(prefix)/bin/python3") {
                pythonExecutable = "\(prefix)/bin/python3"
            } else {
                pythonExecutable = "python3"
            }

            let command = ([
                "export PREFIX=\(shellQuote(prefix))",
                "HOME=\(shellQuote(home))",
                "TMPDIR=\(shellQuote("\(prefix)/tmp"))",
                "PATH=\(shellQuote(path))",
                "PYTHONPATH=\(shellQuote(pyPath));",
                shellQuote(pythonExecutable),
                shellQuote(scriptURL.path)
            ] + args.map(shellQuote)).joined(separator: " ")

            process.executableURL = URL(fileURLWithPath: suPath!)
            process.arguments = ["-c", command]
        } else {
            process.executableURL = URL(fileURLWithPath: envPath)
            if let pythonOverride, !pythonOverride.isEmpty {
                process.arguments = [pythonOverride, scriptURL.path] + args
            } else {
                process.arguments = ["python3", scriptURL.path] + args
            }
        }

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        try process.run()
        process.waitUntilExit()

        let outputData = outputPipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: outputData, as: UTF8.self)

        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "PyMobileDevice3NetworkBridge",
                code: Int(process.terminationStatus),
                userInfo: [
                    NSLocalizedDescriptionKey: output.isEmpty ? "pymobiledevice3 bridge command failed" : output
                ]
            )
        }

        return output
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func writeRunnerScript() throws -> URL {
        let script = #"""
import argparse
import asyncio
import ipaddress
import json
import os
import subprocess
import sys

from pymobiledevice3.lockdown import create_using_tcp, create_using_usbmux
from pymobiledevice3.bonjour import browse_service
from pymobiledevice3.remote.core_device.app_service import AppServiceService
from pymobiledevice3.remote.remote_service_discovery import RemoteServiceDiscoveryService
from pymobiledevice3.remote.tunnel_service import (
    CoreDeviceTunnelProxy,
    RemotePairingCompletedError,
    RemotePairingManualPairingService,
    TunnelProtocol,
    create_core_device_tunnel_service_using_rsd,
    create_core_device_tunnel_service_using_remotepairing,
    get_remote_pairing_tunnel_services,
    start_tunnel,
)
from pymobiledevice3.services.installation_proxy import InstallationProxyService
import plistlib


def _json_default(obj):
    if isinstance(obj, bytes):
        return obj.decode(errors="replace")
    return str(obj)


async def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=["install", "launch"], required=True)
    parser.add_argument("--udid", required=True)
    parser.add_argument("--rsd")
    parser.add_argument("--tcp-host")
    parser.add_argument("--pair-record")
    parser.add_argument("--app")
    parser.add_argument("--bundle-id")
    parser.add_argument("--arg", action="append", default=[])
    parser.add_argument("--timeout", type=int, default=120)
    args = parser.parse_args()

    def _fix_termux_pair_record_ownership():
        if os.geteuid() != 0:
            return
        home = os.environ.get("HOME", "")
        pair_dir = os.path.join(home, ".pymobiledevice3") if home else ""
        if not pair_dir.startswith("/data/data/com.termux/files/home"):
            return
        try:
            for name in os.listdir(pair_dir):
                if not name.startswith("remote_"):
                    continue
                os.chown(os.path.join(pair_dir, name), 10210, 10210)
            os.chown(pair_dir, 10210, 10210)
        except Exception:
            return

    async def attempt_usb_coredevice_bootstrap(target_udid: str):
        errors = []
        usbmux_address = os.environ.get(
            "USBMUXD_SOCKET_ADDRESS",
            "UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd",
        )
        if usbmux_address.startswith("UNIX:"):
            usbmux_address = usbmux_address.split(":", 1)[1]

        lockdown = None
        proxy = None
        rsd = None
        core = None
        try:
            lockdown = await create_using_usbmux(serial=target_udid, usbmux_address=usbmux_address)
            proxy = await CoreDeviceTunnelProxy.create(lockdown)
            async with proxy.start_tcp_tunnel() as tunnel:
                rsd = RemoteServiceDiscoveryService((tunnel.address, tunnel.port))
                try:
                    await asyncio.wait_for(rsd.connect(), timeout=min(args.timeout, 30))
                except OSError as exc:
                    if getattr(exc, "errno", None) == 101:
                        network = ipaddress.IPv6Interface(f"{tunnel.address}/64").network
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
                        subprocess.run(
                            [
                                "ip",
                                "-6",
                                "route",
                                "replace",
                                str(network),
                                "dev",
                                tunnel.interface,
                                "table",
                                "1027",
                            ],
                            check=False,
                            capture_output=True,
                            text=True,
                        )
                        await asyncio.wait_for(rsd.connect(), timeout=min(args.timeout, 30))
                    else:
                        raise

                core = await create_core_device_tunnel_service_using_rsd(rsd, autopair=True)
                _fix_termux_pair_record_ownership()
                return None
        except Exception as exc:
            errors.append(f"usb_coredevice_bootstrap: {type(exc).__name__}: {exc}")
        finally:
            if core is not None:
                try:
                    await core.close()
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

        return errors

    async def build_remote_pairing_candidates(target_udid: str):
        candidates = []
        errors = []

        try:
            # get_remote_pairing_tunnel_services() is keyed by remote pairing
            # identifiers (remote_*.plist), not iOS UDID values.
            # Fetch all available candidates, then filter by rsd.udid later.
            existing = await get_remote_pairing_tunnel_services()
            for service in existing:
                candidates.append(service)
        except Exception as exc:
            errors.append(f"existing_candidates: {type(exc).__name__}: {exc}")

        if candidates:
            return candidates, errors

        usb_bootstrap_errors = await attempt_usb_coredevice_bootstrap(target_udid)
        if usb_bootstrap_errors is not None:
            errors.extend(usb_bootstrap_errors)
        else:
            try:
                existing_after_bootstrap = await get_remote_pairing_tunnel_services()
                for service in existing_after_bootstrap:
                    candidates.append(service)
            except Exception as exc:
                errors.append(f"post_usb_bootstrap_candidates: {type(exc).__name__}: {exc}")

        if candidates:
            return candidates, errors

        try:
            browse = await browse_service("_remotepairing._tcp.local", timeout=6)
        except Exception as exc:
            return [], errors + [f"browse_remotepairing: {type(exc).__name__}: {exc}"]

        seen = set()
        for answer in browse:
            identifier = answer.properties.get("identifier") or answer.properties.get(b"identifier")
            if isinstance(identifier, bytes):
                identifier = identifier.decode(errors="replace")
            if not identifier:
                continue

            addresses = [a.full_ip for a in answer.addresses]

            def score(ip: str):
                if ":" in ip:
                    return (4, ip)
                if ip.startswith("192.168.") or ip.startswith("10.") or ip.startswith("172."):
                    return (0, ip)
                if ip.startswith("169.254."):
                    return (3, ip)
                return (1, ip)

            for host in sorted(addresses, key=score):
                key = (identifier, host, answer.port)
                if key in seen:
                    continue
                seen.add(key)

                service = None
                try:
                    service = await create_core_device_tunnel_service_using_remotepairing(
                        identifier,
                        host,
                        answer.port,
                        autopair=False,
                    )
                    candidates.append(service)
                    continue
                except Exception:
                    if service is not None:
                        try:
                            await service.close()
                        except Exception:
                            pass

                try:
                    manual = RemotePairingManualPairingService(identifier, host, answer.port)
                    try:
                        await asyncio.wait_for(manual.connect(autopair=True), timeout=min(args.timeout, 25))
                    except RemotePairingCompletedError:
                        pass
                    finally:
                        try:
                            await manual.close()
                        except Exception:
                            pass

                    service = await create_core_device_tunnel_service_using_remotepairing(
                        identifier,
                        host,
                        answer.port,
                        autopair=False,
                    )
                    candidates.append(service)
                except Exception as exc:
                    if service is not None:
                        try:
                            await service.close()
                        except Exception:
                            pass
                    errors.append(f"bootstrap {identifier}@{host}:{answer.port}: {type(exc).__name__}: {exc}")

        return candidates, errors

    def parse_rsd(value: str):
        raw = value.strip()
        if raw.startswith("[") and "]:" in raw:
            host, port = raw[1:].split("]:", 1)
            return host, int(port)
        host, port = raw.rsplit(":", 1)
        return host, int(port)

    async def run_with_connected_rsd(rsd):

        if args.mode == "install":
            if not args.app:
                raise RuntimeError("--app is required for install mode")
            if args.tcp_host and args.pair_record:
                with open(args.pair_record, "rb") as f:
                    pair_record = plistlib.load(f)
                lockdown = await create_using_tcp(
                    args.tcp_host,
                    identifier=args.udid,
                    port=62078,
                    autopair=False,
                    pair_record=pair_record,
                )
            else:
                lockdown = rsd

            await InstallationProxyService(lockdown=lockdown).install_from_local(args.app)
            if args.tcp_host and args.pair_record:
                await lockdown.close()
            print(json.dumps({"status": "ok", "mode": "install"}))
            return 0

        if not args.bundle_id:
            raise RuntimeError("--bundle-id is required for launch mode")

        async with AppServiceService(rsd) as app_service:
            launch_output = await app_service.launch_application(
                bundle_id=args.bundle_id,
                arguments=args.arg,
                kill_existing=True,
                start_suspended=False,
            )

        pid = None
        if isinstance(launch_output, dict):
            for key in ("processIdentifier", "pid"):
                if key in launch_output:
                    try:
                        pid = int(launch_output[key])
                    except Exception:
                        pid = None
                    break

        print(json.dumps({"status": "ok", "mode": "launch", "pid": pid, "raw": launch_output}, default=_json_default))
        return 0

    async def connect_rsd_with_ipv6_fix(rsd, tunnel):
        try:
            await rsd.connect()
            return
        except OSError as exc:
            if getattr(exc, "errno", None) != 101:
                raise

            network = ipaddress.IPv6Interface(f"{tunnel.address}/64").network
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
            subprocess.run(
                [
                    "ip",
                    "-6",
                    "route",
                    "replace",
                    str(network),
                    "dev",
                    tunnel.interface,
                    "table",
                    "1027",
                ],
                check=False,
                capture_output=True,
                text=True,
            )
            await rsd.connect()

    if args.rsd:
        host, port = parse_rsd(args.rsd)
        rsd = RemoteServiceDiscoveryService((host, port))
        await rsd.connect()
        return await run_with_connected_rsd(rsd)

    services, discovery_errors = await build_remote_pairing_candidates(args.udid)
    if not services:
        details = "; ".join(discovery_errors) if discovery_errors else "none"
        raise RuntimeError(
            "No RemotePairing tunnel candidates found. "
            "Could not validate/create remote pairing records from available remotepairing services. "
            f"discovery_errors={details}"
        )

    errors = []
    for service in services:
        try:
            async with start_tunnel(service, protocol=TunnelProtocol.TCP) as tunnel:
                rsd = RemoteServiceDiscoveryService((tunnel.address, tunnel.port))
                await connect_rsd_with_ipv6_fix(rsd, tunnel)
                if rsd.udid != args.udid:
                    errors.append(f"skip remote_id={service.remote_identifier}: rsd_udid={rsd.udid}")
                    continue
                return await run_with_connected_rsd(rsd)
        except Exception as exc:
            if isinstance(exc, TypeError) and "NoneType" in str(exc) and sys.version_info < (3, 13):
                errors.append(
                    f"remote_id={service.remote_identifier}: TCP tunnel support on modern iOS requires python>=3.13 in pymobiledevice3 (current={sys.version.split()[0]}): {type(exc).__name__}: {exc}"
                )
            else:
                errors.append(f"remote_id={service.remote_identifier}: {type(exc).__name__}: {exc}")

    if discovery_errors:
        errors.extend(discovery_errors)
    details = "; ".join(errors) if errors else "no candidates matched target UDID"
    raise RuntimeError(f"No usable RemotePairing tunnel for target UDID {args.udid}. {details}")


if __name__ == "__main__":
    try:
        raise SystemExit(asyncio.run(main()))
    except Exception as exc:
        print(json.dumps({"status": "error", "error": str(exc), "type": type(exc).__name__}))
        raise SystemExit(1)
"""#

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("xtool-pymd3-bridge-\(UUID().uuidString).py")
        try script.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

#endif
