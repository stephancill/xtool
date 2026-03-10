# Three-Device Handoff (Compact Research Brief)

Last consolidated: 2026-03-10

Full historical timeline is preserved in:

- `THREE_DEVICE_TERMUX_IOS_HANDOFF.backup-20260310.md`

## 1. Scope

- Host A (macOS): `stephan-m1` (`192.168.111.152`)
- Host B (Android Termux over Wi-Fi ADB): `192.168.111.253:5555`
- iPhone UDID: `00008130-001C4CA030A1401C`
- Goal: Android-native wireless `xtool dev run --network` on modern iOS, without macOS runtime dependency.

## 2. Current status at a glance

Working:

- Android USB trust/pair recovery is scriptable.
- Android USB install path in `xtool` works.
- Android `xtool` launcher socket-default issue is fixed.
- Android wireless install+launch can work only when forced through externally active tunnel endpoint (`XTOOL_PYMD3_RSD`).
- New bridge fallback (repo source) now attempts direct remotepairing candidate bootstrap when `remote_*` records are missing.

Blocked:

- Native Android RemotePairing/tunnel bootstrap remains blocked.
- `pymobiledevice3 remote start-tunnel -t wifi --script-mode` still returns `Device is not connected` in baseline state.
- `idevice_id -n` remains empty on Android (legacy network path still not usable).
- After USB trust acceptance + bootstrap, tunnel start is now blocked by Python runtime level (`python 3.12.12`), because modern iOS TCP tunnel path in pymobiledevice3 requires `python>=3.13`.

## 3. Start here (continuation order)

1. Confirm ADB connectivity:
   - `adb -s 192.168.111.253:5555 shell getprop ro.product.model`
2. If iPhone is connected to Android USB, trigger trust/pair via canonical script:
   - keep iPhone unlocked
   - run `./scripts/termux-ios-usb-pair-retry.sh`
3. Run baseline transport probes:
   - `./scripts/termux-network-transport-probe.sh`
   - `./scripts/termux-pymd3-tunnel-probe.sh`
4. Capture paired protocol artifacts:
   - `./scripts/termux-pymd3-remote-wire-trace.sh`
   - `python3 scripts/termux-pymd3-remote-wire-trace.py --timeout 25 > /tmp/macos-wire.json`
   - `./scripts/termux-pymd3-validate-pairing-inspect.sh`
   - `python3 scripts/termux-pymd3-validate-pairing-inspect.py --timeout 25 --output /tmp/macos-verify.json`

## 4. Immediate diagnostic decision points

- If Android tunnel probe reports missing `opack2`/`pytun_pmd3`/`qh3`:
  - run `./scripts/termux-pymd3-offline-bootstrap.sh`
- If Android tunnel probe reports `libgcc_s.so.1` or unresolved `aws_lc_0_31_0_*`:
  - run `./scripts/termux-pymd3-qh3-fixup.sh`
- If Android tunnel probe reports no `remote_*` identifiers:
  - try `./scripts/termux-pymd3-remote-pair-bootstrap.sh`
  - if manual service is unavailable, this is expected to remain blocked
- After any lib/dependency change:
  - re-run `./scripts/termux-pymd3-tunnel-probe.sh`

## 5. Highest-signal findings (do not re-triage from scratch)

- `_remotepairing._tcp.local` is visible on both macOS and Android.
- iPhone TCP reachability from Android is good (including `49152`, `62078`).
- `_remotepairing-manual-pairing._tcp.local` is repeatedly absent in this environment.
- On both hosts, decoded `verifyManualPairing` failure is identical:
  - stage 2 response contains `ERROR=0x02` and `STATE=0x04`
  - `validate_result=false` then `ConnectionTerminatedError`

Interpretation:

- This is not a basic mDNS reachability or socket failure.
- Current bottleneck is trust/verification semantics in RemotePairing stage 2.

## 6. A/B tests already ruled out

- Synthetic `remote_*` file presence alone does not unblock validation.
- Host identifier swap between macOS/Android does not change failure semantics.
- macOS successful `xtool dev run --network` does not create Android-visible manual-pairing service.

## 7. Script map (active toolkit)

Core probes:

- `scripts/termux-network-transport-probe.sh`
- `scripts/termux-pymd3-tunnel-probe.sh`
- `scripts/termux-pymd3-remote-wire-trace.sh`
- `scripts/termux-pymd3-validate-pairing-inspect.py`
- `scripts/termux-pymd3-validate-pairing-inspect.sh`

Pairing/watch helpers:

- `scripts/termux-pymd3-remote-pair-watch.sh`
- `scripts/termux-pymd3-remote-pair-bootstrap.sh`
- `scripts/termux-pymd3-remote-record-import.sh`
- `scripts/macos-remote-record-export.sh`

Recovery and baseline helpers:

- `scripts/termux-ios-usb-pair-retry.sh`
- `scripts/termux-ios-diagnostic-bundle.sh`

Dependency/lib maintenance:

- `scripts/termux-pymd3-offline-bootstrap.sh`
- `scripts/termux-pymd3-qh3-fixup.sh`

## 8. Android xtool rebuild and redeploy (canonical)

Use when repo source changes must be tested on Android runtime.

Build (Linux ARM64, static stdlib) in builder container:

```bash
XTOOL_DISABLE_UNXIP=1 swift build -c release --product xtool -Xswiftc -static-stdlib
```

Known-good notes:

- `-static-stdlib` is required for this Termux path.
- `XTOOL_DISABLE_UNXIP=1` is the known-good Android build toggle.
- XADI-enabled builds were validated; disable XADI only when explicitly testing that path.

Deploy atomically to Android (backup + swap):

```bash
SERIAL=192.168.111.253:5555
LOCAL_BIN=".build/aarch64-unknown-linux-gnu/release/xtool"
REMOTE_BIN="/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool"
TS="$(date +%Y%m%d%H%M%S)"

adb -s "$SERIAL" push "$LOCAL_BIN" /data/local/tmp/xtool.new
adb -s "$SERIAL" shell "su -c 'cp -f "$REMOTE_BIN" "${REMOTE_BIN}.bak-${TS}" 2>/dev/null || true; mv /data/local/tmp/xtool.new "$REMOTE_BIN"; chmod 755 "$REMOTE_BIN"'"
```

Launcher expectation (already fixed in prior work):

- if unset, launcher should export:
  - `USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd`

Quick post-deploy verify:

```bash
adb -s "$SERIAL" shell "su 10210 -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin; xtool --version; xtool devices --all --no-wait --raw-debug'"
```

## 9. Other lib rebuild / redeploy procedures

### 9.1 pymobiledevice3 dependency bootstrap

```bash
./scripts/termux-pymd3-offline-bootstrap.sh 192.168.111.253:5555 /data/data/com.termux/files/home/tmp/pmd3-wheels
```

### 9.2 qh3 rebuild/reinstall on Android

```bash
./scripts/termux-pymd3-qh3-fixup.sh 192.168.111.253:5555 /data/data/com.termux/files/home/tmp/qh3-build-offline/qh3-1.5.6
```

Key flags used in this known-good rebuild path:

- `ANDROID_API_LEVEL=36`
- `AWS_LC_SYS_NO_ASM=1`
- `MATURIN_PEP517_ARGS='--profile dev'`
- `CARGO_BUILD_JOBS=1`

### 9.3 Remote pairing record redeploy

Export from macOS/root context (interactive sudo shell required):

```bash
./scripts/macos-remote-record-export.sh 00008130-001C4CA030A1401C /tmp/xtool-remote-records
```

Import to Android:

```bash
./scripts/termux-pymd3-remote-record-import.sh /tmp/xtool-remote-records/remote_<identifier>.plist 192.168.111.253:5555
```

Then re-run:

```bash
./scripts/termux-pymd3-tunnel-probe.sh
```

### 9.4 Android native remote-pair bootstrap attempt

```bash
./scripts/termux-pymd3-remote-pair-bootstrap.sh 192.168.111.253:5555 120 1
```

Current expected limitation here:

- blocked when `_remotepairing-manual-pairing._tcp.local` is not advertised.

## 10. Latest useful artifacts

- `/tmp/macos-pymd3-remote-wire-trace-20260310.json`
- `/tmp/termux-pymd3-remote-wire-trace-20260310.json`
- `/tmp/macos-pymd3-validate-pairing-inspect-20260310b.json`
- `/tmp/termux-pymd3-validate-pairing-inspect-20260310b.json`
- `/tmp/macos-pymd3-validate-pairing-inspect-20260310e-hostswap.json`
- `/tmp/termux-pymd3-validate-pairing-inspect-20260310e-hostswap.json`
- `/tmp/termux-pymd3-remote-pair-watch-during-macos-xtool-20260310.json`

## 11. Research target and stop condition

Priority objective:

- Resolve RemotePairing stage-2 verify rejection (`ERROR=0x02`, `STATE=0x04`) so Android can create/use real tunnel candidates without external helper tunnel.

Stop condition for takeover success:

- Android succeeds with:
  - `xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs`
- while iPhone is not USB-attached to Android and without pre-launched `XTOOL_PYMD3_RSD`.

## 12. Continuation update (2026-03-10, USB trust accepted + deeper blocker isolated)

Session outcomes after physically connecting iPhone to Android USB and accepting trust prompt:

1. `./scripts/termux-ios-usb-pair-retry.sh` succeeded after trust acceptance.
2. USB-forced remote pair bootstrap progressed further and created tunnel candidates (`remote_identifier=00008130-001C4CA030A1401C` visible in root runs).
3. `xtool dev run --network` now reports explicit tunnel-runtime blocker instead of generic `noDevice`.

Critical blocker isolated:

1. Root tunnel trace shows on iOS 26.3.1:
   - QUIC path fails with upstream message indicating iOS 18.2+ removed QUIC support.
   - TCP path fails in current Termux Python 3.12 runtime (`SSLPSKContext` path), surfaced as `TypeError: 'NoneType' object is not callable`.
2. Termux package state currently provides:
   - `python 3.12.12-1`
   - no `python3.13` binary available in this environment.

Practical implication:

- RemotePairing candidate/bootstrap work is no longer the primary blocker in this state; the active blocker is runtime compatibility for TCP tunnel on modern iOS in current Termux Python version.

Code change made to improve diagnosis:

- `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`
  - maps the ambiguous tunnel `TypeError` into explicit guidance:
    - `TCP tunnel support on modern iOS requires python>=3.13 in pymobiledevice3 (current=3.12.12)`

## 13. Continuation update (2026-03-10, practical unblock achieved)

New high-signal findings:

1. The prior `TypeError: 'NoneType' object is not callable` at TCP tunnel startup was caused by missing `sslpsk_pmd3` in Termux Python 3.12, not by immediate lack of Python 3.13.
2. Installing `sslpsk-pmd3` removed that failure mode.
3. After that, non-root runs fail later with `PytunError: [Errno 1] Operation not permitted` (TUN/CAP_NET_ADMIN gate).
4. Root-context run now succeeds end-to-end for Android wireless flow.

Command used for successful run:

```bash
adb -s 192.168.111.253:5555 shell "su -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd; cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool; xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs'"
```

Observed result in this session:

- build succeeds
- wireless install succeeds
- app launches successfully

Important implementation updates in repo source:

1. `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`
   - fallback remotepairing candidate bootstrap retained
   - added IPv6 route/rule retry when `rsd.connect()` fails with `OSError 101` (`Network is unreachable`) on tunnel addresses
   - added `XTOOL_PYMD3_PYTHON` interpreter override and `XTOOL_PYMD3_USE_SU` opt-in path for bridge execution

Remaining limitation:

- Running `xtool` as Termux UID with `XTOOL_PYMD3_USE_SU=1` still fails in this environment (`/system/bin/sh: /data/data/com.termux/files/usr/bin/python3: inaccessible or not found`) due shell/SELinux execution context when escalated from inside the app process.
- Practical workaround remains: execute full `xtool dev run --network ...` under `su -c` when wireless tunnel path is needed.

## 14. Final validation (2026-03-10, unplugged wireless success)

Final operator sequence and result:

1. iPhone trust prompt was accepted while connected to Android USB.
2. iPhone was unplugged from Android.
3. One transient confusion occurred because earlier background test processes were still running and repeatedly touching device state.
4. After killing lingering Android processes (`xtool`/pymobiledevice3 test leftovers), a clean foreground run was executed.

Validated command (Android over Wi-Fi ADB, root context):

```bash
adb -s 192.168.111.253:5555 shell "su -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd; cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool; timeout 240 xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs'"
```

Observed result:

- build complete
- install complete (`Installing ... 100%`)
- launch complete (`Launched hello_world_ios_xtool`)

Conclusion:

- Android wireless deploy+launch is now validated after unplug (no macOS runtime dependency), using the root-run invocation path.
- If behavior appears "haunted" (auto relaunches without new command), first kill lingering test processes before re-testing.

## 12. Continuation update (this session)

Code change applied:

- `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`
  - added fallback candidate bootstrap path when `remote_*` records are absent:
    1. browse `_remotepairing._tcp.local`
    2. try direct candidate connect (`create_core_device_tunnel_service_using_remotepairing(..., autopair=False)`)
    3. if needed, try bootstrap via `RemotePairingManualPairingService(...).connect(autopair=True)`
    4. retry candidate creation
  - improved failure details returned from bridge.
  - fixed candidate lookup bug by not passing iOS UDID into `get_remote_pairing_tunnel_services()` (that API is keyed by remote pairing identifiers, not UDID).

Validation run after Linux ARM64 rebuild + Android redeploy:

- `xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs` now advances through build/sign/install path and fails with explicit bootstrap diagnostics, e.g.:
  - `No RemotePairing tunnel candidates found ...`
  - `bootstrap <identifier>@<host>:49152: IncompleteReadError ...` / `ConnectionResetError ...`

Interpretation:

- Error is now explicit and confirms fallback attempted active remotepairing endpoints.
- In current topology (iPhone not on Android USB), bootstrap still cannot establish accepted pairing material.

Operational blocker confirmed:

- `./scripts/termux-pymd3-usb-force-remote-pair.sh` currently returns `DeviceNotFoundError` unless iPhone is physically connected to Android USB.
- Therefore next high-value validation step requires temporary iPhone->Android USB attachment plus trust flow (`./scripts/termux-ios-usb-pair-retry.sh`).

## 12. Latest code change in this session

Updated:

- `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`

Behavior change:

- If `get_remote_pairing_tunnel_services()` returns no candidates, bridge now:
  1. browses `_remotepairing._tcp.local` directly,
  2. tries direct candidate validation via `create_core_device_tunnel_service_using_remotepairing(..., autopair=False)`,
  3. if that fails, attempts bootstrap pairing on same endpoint with `RemotePairingManualPairingService(...).connect(autopair=True)`,
  4. retries candidate creation after bootstrap.

Intent:

- Reduce hard dependency on pre-existing `remote_*` records and provide better automatic bootstrap attempts in Android network mode.
