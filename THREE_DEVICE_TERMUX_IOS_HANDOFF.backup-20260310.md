# Three-Device Handoff Guide (macOS + Android Termux + iPhone)

This document captures the exact setup and troubleshooting work completed in this session so another developer can continue from the same state and fix remaining issues.

## Topology and roles

1. Host A (macOS): `stephan-m1` at `192.168.111.152`
2. Host B (Android): rooted `moto g34 5G` running Termux, reachable via Wi-Fi ADB at `192.168.111.253:5555`
3. Target device: iPhone `00008130-001C4CA030A1401C`

Goal: build and run `xtool dev` workflows from Android Termux, including Wi-Fi iPhone workflows.

---

## Git branch context

Working branch:

- `feat/wifi-debug-attach-stability`
- Pushed remote branch: `fork/feat/wifi-debug-attach-stability`
- Latest branch commit: `f7c9a33` (`fix: stabilize wireless debugger attach lifecycle`)

### Committed change on this branch

`f7c9a33` modifies `Sources/XToolSupport/DevCommand.swift` to stabilize wireless debugger attach lifecycle.

High-level behavior introduced by committed work:

- Uses deterministic attach handling for network workflows.
- Improves attach timeout handling and diagnostics.
- Improves cancellation behavior and attach lifecycle reliability.

### Additional uncommitted WIP changes currently in working tree

These are local edits made during Android/Linux portability experiments and are **not** in `f7c9a33`:

- `Package.swift`
  - Added env-gated build toggles:
    - `XTOOL_DISABLE_UNXIP=1`
    - `XTOOL_DISABLE_XADI=1`
  - Refactored dependency arrays to conditionally omit `unxip` and `XADI` paths.
- `Sources/XToolSupport/SDKBuilder.swift`
  - `libunxip` imports and XIP extract paths are conditional via `canImport(libunxip)`.
- `Sources/XKit/GrandSlam/Anisette/XADIProvider.swift`
  - Guarded Linux XADI provider behind `canImport(XADI)` and `!XTOOL_DISABLE_XADI`.
- `Sources/XKit/GrandSlam/Anisette/ADIDataProvider.swift`
  - Linux provider selection updated to match XADI guard conditions.
- `Sources/XToolSupport/DevCommand.swift`
  - Added `Darwin/Glibc` conditional imports and replaced hard `Darwin.*` calls with portable `signal/kill` usage.

These WIP edits were used to produce a Linux/Android-friendly build path and should be reviewed before merge.

---

## Device-side configuration achieved

### 1. Android Wi-Fi ADB

Enabled and verified:

- `adb tcpip 5555`
- `adb connect 192.168.111.253:5555`
- Confirmed with `adb -s 192.168.111.253:5555 shell getprop ro.product.model`.

### 2. Termux root execution model

Commands that touch Termux internals are run as app UID `10210`:

```bash
su 10210 -c '<command>'
```

Standard env used:

```bash
PREFIX=/data/data/com.termux/files/usr
HOME=/data/data/com.termux/files/home
TMPDIR=/data/data/com.termux/files/usr/tmp
PATH=$PREFIX/bin:/system/bin:/system/xbin
```

### 3. iPhone trust/pair trigger method on Android

The reliable trigger sequence used repeatedly:

```bash
su -c 'echo source > /sys/class/typec/port0/power_role; echo host > /sys/class/typec/port0/data_role; svc usb resetUsbPort 0'
su -c '/data/data/com.termux/files/usr/bin/usbmuxd -f -v'
```

When good, foreground logs show:

- `Connected to v2.0 device ... 00008130-001C4CA030A1401C`

Then daemonize:

```bash
su -c 'pkill usbmuxd || true; rm -f /data/data/com.termux/files/usr/var/run/usbmuxd /data/data/com.termux/files/usr/var/run/usbmuxd.pid; /data/data/com.termux/files/usr/bin/usbmuxd -f -v -l /data/data/com.termux/files/home/tmp/usbmuxd.log >/dev/null 2>&1 &'
```

### 4. Termux `xtool` binary recovery and update

- A macOS binary was accidentally copied into Termux `/usr/bin/xtool` (non-runnable there), then recovered.
- Restored launcher script in `/data/data/com.termux/files/usr/bin/xtool`.
- Built Linux ARM64 `xtool` in Docker on macOS and replaced Android glibc runtime binary at:
  - `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool`
- Backed up previous binary as:
  - `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool.bak-<timestamp>`

Result:

- `xtool --version` on Android reported branch SHA (`f7c9a33...`).

---

## Build/install attempts summary

### macOS side

- iPhone wireless workflows worked from macOS.
- `xtool dev run --network ... --attach` reliability improved after branch changes.

### Android side

- Project checkout at:
  - `/data/data/com.termux/files/home/projects/xtool-wifi-debug-attach-stability`
- Native Termux Swift build was blocked by dependency/toolchain compatibility (`SwiftyMobileDevice` / `libimobiledevice` module pathing and additional Linux/Android portability issues).
- Workaround path used: build Linux ARM64 binary externally (Docker), then deploy into existing Termux glibc wrapper runtime.

---

## Current blocking issues

### A. USB instability on Android host

Intermittent failures while trying to maintain iPhone USB connectivity on Android:

- `LIBUSB_ERROR_BUSY` in `usbmuxd` logs.
- Frequent transitions between detected and not detected states.
- At times no Apple device appears in `/sys/bus/usb/devices`.

This prevents stable execution of `idevicepair` and downstream wireless setup on Android.

### B. Wi-Fi discovery from Android libimobiledevice stack

Observed:

- `mdns-scan` in Termux sees `_apple-mobdev2._tcp.local` announcements.
- But `idevice_id -n` is empty and `xtool devices --network` waits indefinitely.

Interpretation:

- Network discovery path inside current Termux `libimobiledevice/usbmuxd` stack likely lacks functional zeroconf integration for this environment/build.

### C. Termux apt mirror DNS breakage

Termux apt updates fail with resolver errors (`Something wicked happened resolving ...`).

This blocked installing additional packages needed for rebuilding networking dependencies directly on-device.

---

## Repro command set (quick triage)

All below run from macOS and target Android over Wi-Fi ADB.

1. Validate Android link:

```bash
adb -s 192.168.111.253:5555 shell getprop ro.product.model
```

2. Force USB host mode + trust trigger:

```bash
adb -s 192.168.111.253:5555 shell "su -c 'echo source > /sys/class/typec/port0/power_role; echo host > /sys/class/typec/port0/data_role; svc usb resetUsbPort 0'"
adb -s 192.168.111.253:5555 shell "timeout 30 su -c '/data/data/com.termux/files/usr/bin/usbmuxd -f -v'"
```

3. Start daemon and test USB detect:

```bash
adb -s 192.168.111.253:5555 shell "su -c 'pkill usbmuxd || true; rm -f /data/data/com.termux/files/usr/var/run/usbmuxd /data/data/com.termux/files/usr/var/run/usbmuxd.pid; /data/data/com.termux/files/usr/bin/usbmuxd -f -v -l /data/data/com.termux/files/home/tmp/usbmuxd.log >/dev/null 2>&1 &'"
adb -s 192.168.111.253:5555 shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd idevice_id -l'"
```

4. Pair + wireless lockdown check (when USB detect succeeds):

```bash
adb -s 192.168.111.253:5555 shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd idevicepair validate'"
adb -s 192.168.111.253:5555 shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd idevicepair pair'"
adb -s 192.168.111.253:5555 shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd ideviceinfo -u 00008130-001C4CA030A1401C -q com.apple.mobile.wireless_lockdown'"
```

5. Check Wi-Fi discovery:

```bash
adb -s 192.168.111.253:5555 shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin timeout 20 idevice_id -n'"
adb -s 192.168.111.253:5555 shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin timeout 30 xtool devices --network'"
```

6. Confirm mDNS visibility baseline:

```bash
adb -s 192.168.111.253:5555 shell "su 10210 -c 'PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home PATH=/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin timeout 12 mdns-scan | grep -i apple-mobdev2 || true'"
```

---

## Recommended next fixes for a follow-up developer

1. Stabilize physical USB path first.
   - Replace cable and/or OTG adapter.
   - Keep iPhone unlocked throughout pairing.
   - Avoid reconfig churn while pairing (one host reset, then pair quickly).

2. Repair Termux package networking (DNS) so on-device dependency rebuilds are possible.
   - Current apt mirror resolution is broken.
   - Fix resolver/mirror first, then install any missing discovery tooling.

3. Rebuild or replace Android `libimobiledevice/usbmuxd` stack with verified network discovery support.
   - mDNS is visible externally (`mdns-scan`), but `idevice_id -n` remains empty.
   - Investigate zeroconf backend linkage/runtime in Termux packaging.

4. After `idevice_id -n` returns the iPhone UDID, re-run:

```bash
cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool
xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs
```

---

## Reference project-local skill

There is a detailed skill runbook in the hello-world project:

- `/data/data/com.termux/files/home/projects/hello-world-ios-xtool/skills/xtool-termux-ios-dev/SKILL.md`

It includes many known recovery workflows (USB host mode, usbmuxd management, TLS/auth fixes, ownership fixes).

---

## Continuation log (2026-03-08, follow-up session)

This section captures what was re-validated after handoff and what changed in diagnosis.

### Re-validated baseline

- Wi-Fi ADB link is still healthy (`adb devices`, `getprop ro.product.model`).
- Termux runtime binary is still the branch build:
  - `xtool commit f7c9a3306965a08628a88e28e8cb6ab4e5dbb599 (dirty)`

### USB path behavior (current)

- After forced host reset, foreground `usbmuxd -f -v` still sees iPhone and can report:
  - `Connected to v2.0 device ... 00008130-001C4CA030A1401C`
- Daemonized `usbmuxd` remains unstable/intermittent and repeatedly logs:
  - `Could not claim interface 1 ... LIBUSB_ERROR_BUSY`
- When `LIBUSB_ERROR_BUSY` appears, both `idevice_id -l` and pairing commands return no device.
- Starting `usbmuxd` as UID `10210` did not resolve BUSY and did not stay reliably daemonized from ADB shell.

### Network discovery behavior (current)

- `mdns-scan` still shows `_apple-mobdev2._tcp.local` announcements from the iPhone.
- `idevice_id -n` remains empty.
- `xtool devices --network` still waits indefinitely.

### Termux apt/DNS diagnosis update

- `apt update` from this ADB-driven `su 10210 -c ...` execution path still fails with:
  - `Something wicked happened resolving 'packages-cf.termux.dev:https'`
- However, direct resolver tests from same shell succeed:
  - `nslookup packages-cf.termux.dev` returns A/AAAA records.
  - `ping 8.8.8.8` succeeds.
- Interpretation: this looks less like total network outage and more like resolver behavior mismatch for processes launched via `su 10210` context.

### Updated practical next step

1. Prioritize USB stabilization and pairing while the device is in a known-good claimed state.
2. Add a retry loop around host reset + usbmuxd restart that checks `idevice_id -l` and only proceeds to `idevicepair pair` when UDID appears.
3. Treat ADB-initiated apt failures as context-sensitive until validated inside an interactive Termux app shell session.
4. Once USB pairing is stable, re-test network path (`idevice_id -n`, `xtool devices --network`) before rebuilding libraries.

### Implemented in this follow-up

- Added automation script in this repo:
  - `scripts/termux-ios-usb-pair-retry.sh`
- Script behavior:
  - Forces Android USB host mode.
  - Restarts `usbmuxd` on-device.
  - Retries until `idevice_id -l` sees the target UDID.
  - Runs `idevicepair validate`, `idevicepair pair`, and wireless lockdown query.
- Validation result from a one-attempt run:
  - Pairing succeeded (`SUCCESS: Paired with device ...`).
  - Wireless lockdown confirms Wi-Fi capability (`EnableWifiConnections: true`, `SupportsWifi: true`).
- Remaining blocker after successful pair:
  - `idevice_id -n` still empty in Termux.
  - `xtool devices --network` still waits indefinitely.

### Network discovery stack deep-dive (important)

Additional diagnosis performed in this session:

- Termux packages currently installed:
  - `usbmuxd 1.1.1-p20250201-2`
  - `libusbmuxd 2.1.1-2`
  - `libimobiledevice 1.3.0-p20250228-3`
- `idevice_id -n` and `xtool devices --network --no-wait` remain empty despite:
  - successful USB pairing
  - `com.apple.mobile.wireless_lockdown` showing Wi-Fi enabled
  - visible `_apple-mobdev2._tcp.local` mDNS announcements
- Upstream source inspection of current `usbmuxd` shows daemon-side device plist creation with:
  - `ConnectionType = "USB"`
  - no mDNS/Bonjour discovery path in daemon source

Interpretation:

- In this stack, network devices are not being surfaced into usbmuxd `ListDevices` output.
- `idevice_id -n` and `xtool devices --network` both rely on that list, so they cannot discover Wi-Fi devices here.

### Experimental workaround tooling added

- Added `scripts/usbmuxd_unix_tcp_bridge.py` on macOS side.
- Purpose: expose a unix usbmuxd socket over TCP so Android can test against a remote usbmuxd via `USBMUXD_SOCKET_ADDRESS=<host>:<port>`.
- Port reachability from Android to macOS was verified (`nc ... 27015`), but this did not produce network device discovery in current tests.

### Practical implications

To make Wi-Fi discovery work from Android Termux, likely paths are:

1. Add an alternate network discovery + connect path in tooling that does not depend on usbmuxd network entries.
2. Use a daemon/backend that surfaces network iOS devices in usbmuxd-compatible `ListDevices` responses.
3. Keep using USB transport on Android until one of the above is in place.

### Repo change made for discovery fallback

- Updated `Sources/XKit/Installation/ConnectionManager.swift` to merge device candidates from both:
  - `USBMux.allDevices()` and
  - `Device.devices()` (libimobiledevice extended list)
- Rationale:
  - some stacks may omit network devices from usbmuxd list while still exposing them via libimobiledevice extended discovery.
- Build status on macOS:
  - `swift build` succeeded after this change.
- Note:
  - this change is in repo source; Android Termux runtime still needs rebuilt/deployed binary before behavior there can change.

### Replug recovery note

- After iPhone unplug/replug during this session, pairing was re-established using:
  - `scripts/termux-ios-usb-pair-retry.sh`
- One attempt required user trust confirmation on iPhone; subsequent retry succeeded.

### Continuation update (2026-03-09, fallback implementation + Android deploy)

Work completed:

- Rebuilt Linux ARM64 `xtool` from current repo using Docker image `xtool-termux-builder`.
- Important build detail: binary must be built with static Swift stdlib support for this Termux runtime path.
  - Build command used inside container:
    - `XTOOL_DISABLE_UNXIP=1 XTOOL_DISABLE_XADI=1 swift build -c release --product xtool -Xswiftc -static-stdlib`
- Deployed to Android path with atomic swap:
  - target: `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool`
  - backup files preserved as `xtool.bak-<timestamp>`.

Additional code hardening in `Sources/XKit/Installation/ConnectionManager.swift`:

1. Merge discovery candidates from both `USBMux.allDevices()` and `Device.devices()`.
2. Treat per-backend discovery failures as non-fatal (best effort merge).
3. Skip failing connection candidates instead of failing entire listing.
4. If Lockdown name lookup fails, keep candidate and use UDID as fallback device name.

Observed result after deploy:

- `xtool` runs successfully on Termux after deploy (`xtool --version` works).
- `idevice_id -l` still sees USB UDID.
- `idevice_id -n` still empty.
- `xtool devices --network --no-wait` still empty.
- `xtool devices --usb --no-wait` currently also empty in this environment (no crash/error, but no listed rows).

Interpretation update:

- The added fallback did not unlock network discovery on this Termux stack.
- Remaining gap appears deeper than candidate source selection, likely inside underlying libimobiledevice/usbmuxd enumeration behavior for this Android environment.

### Raw diagnostics command added + findings (2026-03-09)

Added CLI diagnostic flag:

- `xtool devices --raw-debug`
- Implemented in:
  - `Sources/XToolSupport/DevicesCommand.swift`
  - `Sources/XKit/Installation/ConnectionManager.swift`

What it prints:

- `USBMux.allDevices` count and entries
- `Device.devices` count and entries
- backend errors if any

Critical finding from Android Termux runs:

1. Without explicitly setting `USBMUXD_SOCKET_ADDRESS`, `xtool devices --raw-debug` shows:
   - `USBMux.allDevices: 0`
   - `Device.devices error: noDevice`
2. With explicit socket env:
   - `USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd`
   - USB entries appear correctly in both backends.
   - `xtool devices --all --no-wait` prints the USB iPhone.
3. Even with explicit socket env, network mode still has no device rows:
   - `xtool devices --network --no-wait --raw-debug` shows backend counts but no `network` entries.

Implication:

- There are two separate issues:
  - Environment issue (missing `USBMUXD_SOCKET_ADDRESS`) causing false `noDevice` for xtool on Termux.
  - Underlying network enumeration issue where no network-typed entries are produced even when USB pipeline is healthy.

### Launcher fix applied (2026-03-09)

Applied fix directly on Android Termux launcher scripts:

- `/data/data/com.termux/files/usr/bin/xtool`
- `/data/data/com.termux/files/home/bin/xtool`

Change made:

- Added default export in launcher:
  - `USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd`
  - only set when variable is not already provided.

Validation after fix (without manually setting socket env):

- `xtool devices --all --no-wait --raw-debug` now reports both backends seeing 1 USB device.
- `xtool devices --all --no-wait` now lists iPhone over USB.
- `xtool devices --network --no-wait --raw-debug` still has no network entries.

Conclusion:

- Termux launcher env issue is fixed.
- Remaining blocker is now isolated to network device enumeration in underlying stack.

---

## Recommended takeover plan for a deeper/smarter follow-up

This is the highest-value sequence for someone who wants to actually close the network discovery gap instead of re-triaging basics.

### 0. Preserve known-good baseline first

Before changing anything:

1. Confirm USB path still healthy from Termux:
   - `xtool devices --all --no-wait --raw-debug`
2. Confirm iPhone is paired + wireless enabled:
   - `ideviceinfo -u 00008130-001C4CA030A1401C -q com.apple.mobile.wireless_lockdown`
3. Keep launcher default socket in place (`USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd`).

If these fail, fix USB first. Do not start network experiments until these pass.

### 1. Prove where network entries are dropped (library vs daemon vs call path)

Run these in the same Termux context and capture outputs side-by-side:

1. `mdns-scan | grep -i apple-mobdev2`
2. `idevice_id -n`
3. `xtool devices --network --no-wait --raw-debug`

Interpretation target:

- If mDNS is visible but both (2) and (3) are empty, network records are not being translated into libimobiledevice/usbmuxd network devices for this build/runtime.

### 2. Compare against a known-good Linux userspace build (A/B test)

Do an A/B with a controlled environment to avoid chasing Android quirks blindly:

1. Build latest upstream `libusbmuxd`, `libimobiledevice`, `usbmuxd` in a clean Linux ARM64 rootfs/container.
2. Run the same three commands above.
3. Compare behavior against Termux package versions currently installed.

Goal:

- Determine whether Termux packaging/build flags are the blocker, or whether upstream Linux behavior itself lacks expected network enumeration in this topology.

### 3. If package/build issue is confirmed, patch Termux package recipes

Focus files in termux-packages:

- `packages/libusbmuxd/build.sh`
- `packages/libimobiledevice/build.sh`
- `packages/usbmuxd/build.sh`

What to verify explicitly:

1. Discovery backend expectations in current upstream versions.
2. Any compile-time options that impact network discovery paths.
3. Runtime dependency/linking for discovery-related libs.

Deliverable:

- A reproducible Termux build whose `idevice_id -n` returns UDID for this paired iPhone.

### 4. If upstream stack cannot provide network entries, implement xtool direct fallback

If A/B confirms network entries will not appear reliably from usbmuxd stack on Android, implement a direct xtool fallback for `--network`:

1. Resolve target from lockdown data already known (`BonjourFullServiceName` / host candidates).
2. Attempt direct network lockdown connection path (without depending on usbmuxd network device list).
3. Keep behavior behind explicit flag first (e.g. experimental), then graduate once stable.

This avoids blocking users on ecosystem packaging state.

### 5. Add one-shot diagnostic bundle command before handoff

Add a helper command/script that prints all relevant data in one run:

1. launcher env snapshot
2. usbmuxd socket path/permissions
3. `xtool devices --raw-debug` all/usb/network
4. `idevice_id -l` / `idevice_id -n`
5. wireless lockdown plist keys

That bundle should be the required artifact for future bug reports.

Implemented in repo:

- `scripts/termux-ios-diagnostic-bundle.sh`

Usage examples:

1. Print to terminal only:
   - `./scripts/termux-ios-diagnostic-bundle.sh`
2. Save artifact file:
   - `./scripts/termux-ios-diagnostic-bundle.sh -o /tmp/termux-ios-diagnostic.txt`
3. Override target serial/UDID:
   - `./scripts/termux-ios-diagnostic-bundle.sh -s 192.168.111.253:5555 -u 00008130-001C4CA030A1401C`

The script collects:

1. ADB state and Android model
2. Launcher script snapshot
3. usbmuxd process/socket ownership
4. `xtool devices --raw-debug` (all/usb/network)
5. `idevice_id -l` and `idevice_id -n`
6. mDNS `_apple-mobdev2` visibility
7. wireless lockdown payload
8. relevant package versions

### 6. Suggested stop condition for success

The takeover task is complete when all pass on Android Termux:

1. `idevice_id -n` returns `00008130-001C4CA030A1401C`
2. `xtool devices --network --no-wait` lists the iPhone as `[network]`
3. `xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs` starts app deployment flow without indefinite wait on discovery.

### Continuation update (2026-03-09, rebuilt with wireless-lockdown raw debug)

Work completed:

- Extended `xtool devices --raw-debug` in `Sources/XKit/Installation/ConnectionManager.swift` to also inspect `com.apple.mobile.wireless_lockdown` over USB.
- Rebuilt Linux ARM64 `xtool` with static Swift stdlib in `xtool-termux-builder` and redeployed it to Android.
- Latest deployed binary path remains:
  - `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool`
- New backup created during deploy:
  - `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool.bak-20260309100000`

Validated on Android after deploy:

- `./scripts/termux-ios-usb-pair-retry.sh` succeeded.
- `idevicepair validate` and `idevicepair pair` both succeeded again.
- Wireless lockdown still reports:
  - `BonjourFullServiceName: fc:31:5d:f2:03:07@fe80::fe31:5dff:fef2:307-supportsRP-24._apple-mobdev2._tcp.local.`
  - `EnableWifiConnections: true`
  - `SupportsWifi: true`
- `xtool --version` on Android still reports:
  - `xtool commit f7c9a3306965a08628a88e28e8cb6ab4e5dbb599 (dirty)`
- `xtool devices --all --no-wait` now lists the USB device correctly.
- `xtool devices --network --no-wait --raw-debug` now shows the new wireless-lockdown section, but still no network entries:

```text
Search mode: network
USBMux.allDevices: 1
Device.devices: 1
Wireless lockdown snapshots over USB: 1
  - udid=00008130-001C4CA030A1401C wifi=enabled service=fc:31:5d:f2:03:07@fe80::fe31:5dff:fef2:307-supportsRP-24._apple-mobdev2._tcp.local.
Hint: wireless_lockdown reports Wi-Fi capability, but no network devices were surfaced by usbmuxd/libimobiledevice.
```

End-to-end command results from Android Termux:

1. Network path test:

```bash
cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool
timeout 60 xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs
```

Observed result:

- Project build completes.
- Command reaches `Waiting for device to be connected...`
- Command times out / is cancelled because no network device is discovered.

2. USB path test:

```bash
cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool
timeout 180 xtool dev run --usb -u 00008130-001C4CA030A1401C --no-attach --no-logs
```

Observed result:

- Device is discovered over USB.
- Command reaches `Installing to device: Stephan iPhone ...`.
- It then fails on Android with:
  - `Error: xcrun failed ... /usr/bin/xcrun ... No such file or directory`

Interpretation update:

- The new raw debug confirms the iPhone advertises wireless capability and a Bonjour service name.
- The actual blocker remains that current Android Termux `usbmuxd/libimobiledevice` stack does not surface any network-typed device entries.
- `xtool dev run --network` is therefore still blocked at discovery.
- Separately, full USB install/run from Android hits a different platform gap (`xcrun` dependency), so successful USB enumeration alone does not imply full Android-hosted dev workflow support yet.

### Continuation update (2026-03-09, USB install unblocked; launch now blocked on debugserver/DDI)

Additional work completed:

- Kept Linux ARM64 build on Android-compatible path but switched back to XADI-enabled builds.
  - Important result: install/provisioning auth works in this setup with XADI enabled.
  - Build command now used in Docker:
    - `XTOOL_DISABLE_UNXIP=1 swift build -c release --product xtool -Xswiftc -static-stdlib`
- Added non-macOS fallback in `Sources/XToolSupport/DevCommand.swift` so `xtool dev run --usb --no-attach --no-logs` no longer depends on host `xcrun`.
- Removed a Linux/Android launch crash caused by `InstallationProxyClient.lookup(... Container ...)` plist handling:
  - `Sources/XToolSupport/LaunchCommand.swift`
  - `Sources/XToolSupport/DevCommand.swift`
  - Launch now derives working directory from the executable path instead of querying `Container`.
- Added clearer launch failure reporting when debugserver service is unavailable:
  - message now explains that a developer disk image likely is not mounted.

Fresh Android deploy backups created during this follow-up:

- `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool.bak-20260309104500`
- `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool.bak-20260309110000`
- `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool.bak-20260309111500`

End-to-end validated results on Android after these changes:

1. Standalone install now succeeds:

```bash
cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool
xtool install --usb -u 00008130-001C4CA030A1401C xtool/hello_world_ios_xtool.app
```

Observed result:

- Full unpack/provision/sign/package/install/verify flow completes.
- Command ends with `Successfully installed!`

2. Full USB `dev run` now gets through install and fails later during launch:

```bash
cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool
timeout 240 xtool dev run --usb -u 00008130-001C4CA030A1401C --no-attach --no-logs
```

Observed result:

- Build completes.
- Device is found over USB.
- Install completes successfully.
- Reported installed bundle ID:
  - `XTL-6JKMV57Y77.com.example.helloworldiosxtool`
- Launch then fails with clear error:
  - `Debugserver is unavailable on this device. A developer disk image likely is not mounted.`

3. Standalone launch now fails cleanly instead of segfaulting:

```bash
xtool launch --usb -u 00008130-001C4CA030A1401C XTL-6JKMV57Y77.com.example.helloworldiosxtool
```

Observed result:

- No segmentation fault anymore.
- Returns clear error about debugserver / developer disk image.

4. Network path remains unchanged:

```bash
cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool
timeout 60 xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs
```

Observed result:

- Build completes.
- Command waits at `Waiting for device to be connected...` and times out.

Interpretation update:

- Major progress: Android-hosted USB install is now working end to end.
- The previous Android `xcrun` blocker is resolved for this no-attach/no-logs USB path.
- New primary USB blocker is launch-time developer tooling availability:
  - `debugserver` service is not available because a developer disk image is likely not mounted on the iPhone from this host.
- Network blocker is still unchanged and remains lower in the Termux `usbmuxd/libimobiledevice` discovery stack.

Highest-value next step from here:

1. Implement or revive Linux-capable developer disk image mounting (`DDIMounter`) so Android can start `debugserver` without relying on macOS `devicectl` behavior.
2. After DDI mount exists, re-test:
   - `xtool launch --usb ...`
   - `xtool dev run --usb --no-attach --no-logs`
3. Keep network discovery work separate; it is still an independent blocker.

### Continuation update (2026-03-09, DDI re-check shows a deeper transport issue)

What was re-validated after cable reconnect:

- Trust/pairing had to be re-established after unplug/replug.
- `scripts/termux-ios-usb-pair-retry.sh` succeeded again after trust acceptance.
- Wireless lockdown still reports Wi-Fi enabled/supported.

Important new findings:

1. The iPhone already has a personalized developer disk image mounted.

Validated from Android:

```bash
ideviceimagemounter list -u 00008130-001C4CA030A1401C
```

Observed result:

- `Status: Complete`
- `ImageSignature[...]` present

2. Re-mounting the Xcode 26.1.1 restore DDI confirms the same state.

Source used on macOS:

- `/Library/Developer/DeveloperDiskImages/iOS_DDI/Restore`

Mount attempt from Android:

```bash
ideviceimagemounter mount /data/data/com.termux/files/home/ios_ddi_restore -u 00008130-001C4CA030A1401C
```

Observed result:

- Upload succeeds.
- Mount fails with message indicating:
  - `A disk image of type Personalized/DeveloperDiskImage is already mounted at /System/Developer.`

3. Despite mounted DDI + Developer Mode enabled, old debugserver service is still unavailable.

Validated from Android:

```bash
idevicedebug -u 00008130-001C4CA030A1401C run XTL-6JKMV57Y77.com.example.helloworldiosxtool
```

Observed result:

- `Could not start com.apple.debugserver!`

Interpretation update:

- The blocker is no longer "mount the DDI".
- On this iOS 26.3.1 device, the legacy lockdown debugserver path used by:
  - `idevicedebug`
  - `xtool launch`
  - `xtool dev run --usb --no-attach --no-logs`
  is not sufficient even when Developer Mode is enabled and a personalized DDI is mounted.
- This strongly points to a newer trusted tunnel / CoreDevice / `remoted` transport requirement rather than another DDI issue.

Repo change made in response:

- Updated `Sources/XToolSupport/LaunchCommand.swift`
- Updated `Sources/XToolSupport/DevCommand.swift`

New behavior:

- On newer iOS versions, when debugserver start fails with lockdown `invalidService`, xtool now reports a transport-focused error instead of incorrectly suggesting that DDI is simply missing.

Validated Android output:

```text
Error: Debugserver is unavailable over lockdownd on iOS 26.3.1. This device likely requires a trusted CoreDevice/remoted tunnel instead of the legacy lockdown debugserver service, even when a personalized developer disk image is mounted.
```

Updated highest-value next step:

1. Stop spending time on DDI mounting for this specific failure mode.
2. Prototype trusted tunnel / RSD / CoreDevice service enumeration for Android/Linux.
3. Rework xtool launch path away from plain lockdown `com.apple.debugserver*` service startup on iOS 17+ / current devices.

### Continuation update (2026-03-09, macOS wireless restored; Android path narrowed to RSD/CoreDevice)

This section is the current best handoff point for a stronger follow-up developer.

#### macOS status (re-validated and fixed)

- Wireless `xtool dev` on macOS is working again for this same iPhone.
- Fix implemented in repo:
  - `Sources/XKit/Installation/ConnectionManager.swift`
  - `Sources/XKit/Integration/IntegratedInstaller.swift`
  - `Sources/XToolSupport/InstallCommand.swift`
  - `Sources/XToolSupport/DevCommand.swift`
  - `Sources/XToolSupport/UninstallCommand.swift`
- What changed:
  1. macOS network discovery now falls back to CoreDevice (`xcrun devicectl list devices`) when libimobiledevice network enumeration is empty.
  2. macOS network install falls back to CoreDevice app install instead of requiring libimobiledevice network `Device(...)` lookup.
  3. Commands that still require a real libimobiledevice `Device` handle now guard explicitly.

Validated command on macOS:

```bash
cd /Users/stephan/environments/external/xtool/hello-world-ios-xtool
DEVELOPER_DIR=/Applications/Xcode-26.1.1.app/Contents/Developer \
  /Users/stephan/environments/external/xtool/.build/debug/xtool \
  dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs
```

Observed result:

- app builds
- device is found over `[network]`
- install succeeds wirelessly
- app launches successfully

#### Important Android conclusion (highest-signal result)

Do **not** assume the Android fix is "make `idevice_id -n` work".

Latest evidence strongly suggests the real Android-native solution is newer RemoteXPC / CoreDevice / RSD tunnel support, not more work on legacy usbmuxd network enumeration.

Why:

1. Android still sees the iPhone advertising both:
   - `_apple-mobdev2._tcp.local`
   - `_remotepairing._tcp.local`
2. Pairing remains valid on Android:
   - `idevicepair validate` succeeds
3. Wireless lockdown is still enabled and visible over USB.
4. But both of these remain empty/broken on Android:
   - `idevice_id -n`
   - `xtool devices --network`
5. Separately, launch on modern iOS already proved that legacy lockdown debugserver is insufficient even with DDI mounted.

Interpretation:

- The Android wireless blocker is not just device enumeration.
- Even if legacy libimobiledevice network discovery were revived, xtool would still likely be blocked on modern launch semantics.
- The durable solution should target the newer remote pairing / trusted tunnel / RSD path.

#### Concrete network service data captured

From Android mDNS scan:

- `_apple-mobdev2._tcp.local`
  - `fc:31:5d:f2:03:07@fe80::fe31:5dff:fef2:307-supportsRP-24._apple-mobdev2._tcp.local`
- `_remotepairing._tcp.local`
  - `6F0B5B13-81B1-473F-9311-2CF3F36310B2._remotepairing._tcp.local`

From macOS resolution of those same services:

1. `_apple-mobdev2._tcp.local`
   - host: `Stephan-iPhone.local`
   - port: `32498`
2. `_remotepairing._tcp.local`
   - host: `Stephan-iPhone.local`
   - port: `49152`
   - TXT data:
     - `identifier=6F0B5B13-81B1-473F-9311-2CF3F36310B2`
     - `authTag=BqMstQGb`
     - `ver=24`
     - `minVer=8`
     - `flags=0`

Additional host resolution note:

- On macOS, `Stephan-iPhone.local` resolves successfully.
- On Android Termux, normal hostname resolution for `.local` currently fails (`socket.gaierror: [Errno 7] No address associated with hostname`).

This means Android likely needs its own Bonjour resolution path, not just service browse output.

#### What was tried and ruled out recently

1. A macOS helper/bridge approach was prototyped conceptually, then abandoned.
   - Reason: user explicitly requires Android wireless solution to be fully self-contained and not depend on macOS being online.
   - Any remnants of that attempt were removed:
     - deleted `Sources/XKit/Installation/CoreDeviceHelper.swift`
     - deleted `scripts/coredevice_helper.py`

2. Direct Android hostname resolution for `.local` failed.

3. Direct legacy network lockdownd experiments remain inconclusive / unpromising.
   - They do not change the larger conclusion that modern wireless launch likely requires RSD/CoreDevice tunnel semantics.

#### Best next step for a smarter follow-up developer

If someone wants the highest chance of success, they should stop optimizing the old path and instead spike Android-native RemoteXPC / CoreDevice tunnel support.

Recommended sequence:

1. Build Android-side Bonjour resolution beyond `mdns-scan` browsing.
   - Required outcome: resolve `_remotepairing` and `_apple-mobdev2` to usable host + port data directly on Android.
   - Current gap: `.local` hostname resolution is not available through normal resolver calls in this Termux context.

2. Prototype remote pairing / tunnel creation on Android.
   - Target protocol family: RemoteXPC / RSD / trusted tunnel, not lockdown debugserver.
   - The service/port evidence above suggests this is the actual modern path.

3. Introduce a new xtool transport layer instead of extending `ClientDevice` hacks.
   - Best insertion points are likely:
     - `Sources/XKit/Installation/Connection.swift`
     - `Sources/XKit/Installation/ConnectionManager.swift`
     - `Sources/XToolSupport/DevCommand.swift`
     - `Sources/XToolSupport/LaunchCommand.swift`
   - Goal: make network launch on Android independent of `USBMux.allDevices()` / `Device.devices()`.

4. Treat `idevice_id -n` as a side diagnostic, not the success criterion.
   - Useful if it starts working, but it is no longer the main design target.

#### Suggested stop condition for the next developer

The next takeover is successful when Android can do all three without macOS assistance:

1. discover or target the paired iPhone wirelessly using an Android-native path,
2. install over network from Android, and
3. launch over network from Android on modern iOS without relying on legacy lockdown debugserver.

### Continuation update (2026-03-09, mDNS visibility added to `--raw-debug`)

This follow-up focused on the first recommended step (improve Android-side Bonjour visibility in tooling), without changing transport behavior yet.

What was added in repo source:

- `Sources/XKit/Installation/ConnectionManager.swift`
  1. `xtool devices --raw-debug` now includes a lightweight `mdns-scan` snapshot section.
  2. The snapshot captures `_apple-mobdev2._tcp.local` and `_remotepairing._tcp.local` lines when visible in the current runtime context.
  3. Wireless lockdown snapshot output now also prints `bonjourHostHint` parsed from `BonjourFullServiceName` when available.

Build validation performed on macOS:

```bash
swift build
./.build/debug/xtool devices --network --no-wait --raw-debug
```

Observed local result:

- Build succeeds.
- `--raw-debug` now prints a dedicated `mDNS service snapshots` section.

Also re-ran current Android diagnostic bundle baseline:

```bash
./scripts/termux-ios-diagnostic-bundle.sh
```

Key Android baseline remained unchanged in this run:

1. USB remains visible and healthy for `xtool devices --all`.
2. Wireless lockdown still reports Wi-Fi enabled + Bonjour service.
3. `_apple-mobdev2` and `_remotepairing` are still visible via `mdns-scan`.
4. `idevice_id -n` and `xtool devices --network` remain empty.

Notes for next developer:

1. The new mDNS debug output is in repo source only until a rebuilt Linux ARM64 binary is redeployed to Android Termux.
2. This change improves observability only; it does not yet implement RSD/CoreDevice tunnel transport.
3. Next high-value work remains the same: use this richer debug data to prototype Android-native remotepairing/RSD connection flow.

### Continuation update (2026-03-09, assumption tests + takeover plan narrowed)

This follow-up focused on proving transport assumptions before committing to larger architecture changes.

#### Repo changes made in this session

1. `--network` behavior on Android now automatically uses wireless-lockdown-derived fallback candidates (no extra flag required).
   - Updated:
     - `Sources/XToolSupport/ConnectionOptions.swift`
     - `Sources/XToolSupport/DevicesCommand.swift`
2. Added smoke test script:
   - `scripts/termux-network-e2e-smoke.sh`
   - Covers: USB trust bootstrap -> cache prime -> unplug validation -> wireless `dev run` attempt.
3. Added transport assumption probe script:
   - `scripts/termux-network-transport-probe.sh`
   - Covers: discovery state, mDNS/wireless-lockdown evidence, raw TCP reachability, legacy network attach sanity.

#### Key validated outcomes

1. Discovery-side fallback works enough to list a `[network]` candidate on Android.
2. End-to-end wireless `xtool dev run --network` still fails during install/connection path with `Error: noDevice`.
3. Raw network reachability from Android to iPhone is real:
   - TCP connect to iPhone on `49152` (remotepairing) succeeds.
   - TCP connect to iPhone on `62078` (lockdownd) succeeds.
4. Legacy network attach path remains broken on this Termux stack:
   - `idevice_id -n` empty.
   - `idevicedebugserverproxy -n -u <UDID> ...` returns `No device found`.

Interpretation:

- The current blocker is no longer basic network reachability.
- The blocker is the legacy libimobiledevice network-device lookup path used by `Device(... .only(.network))`.
- Wireless deploy on Android needs a different transport backend (RSD/RemoteXPC/tunnel semantics), not more `idevice_id -n` tuning.

#### Additional dependency experiment (important)

Attempted to validate using `pymobiledevice3` as a fast adapter backend on Android:

1. `pymobiledevice3` CLI was installed and basic startup (`python3 -m pymobiledevice3 version`) was made to work by installing required Python deps.
2. Tunnel path dependencies are still blocked in this environment by `qh3` binary compatibility:
   - manylinux wheel load fails on Termux Android (`libgcc_s.so.1` missing in runtime expectation).

Implication:

- A direct `pymobiledevice3 remote start-tunnel ...` takeover path is promising but currently blocked until `qh3` (and any related tunnel deps) are built/installed in an Android-compatible way.

#### Exact next steps for takeover developer

Priority order to close the Android wireless deploy gap efficiently:

1. Fix tunnel dependency runtime on Android first.
   - Goal: make this command work on-device:
     - `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode`
   - Most likely work: build/install Android-compatible `qh3` (and any transitive tunnel deps) for Termux Python ABI.

2. Once tunnel startup works, verify assumption gate before xtool code changes.
   - Confirm `start-tunnel` returns usable endpoint metadata in script mode.
   - Re-run `scripts/termux-network-transport-probe.sh` and confirm no legacy path dependence is needed.

3. Then implement xtool transport backend swap (not discovery hacks).
   - Replace Android network install/launch path that currently relies on `Device(... .only(.network))`.
   - Integrate with the proven tunnel path/backend.
   - Keep existing macOS behavior unchanged.

4. Validate with the existing e2e script.
   - `scripts/termux-network-e2e-smoke.sh`
   - Required success: unplugged iPhone after bootstrap still allows wireless `xtool dev run --network` from Android without `noDevice`.

#### Practical stop condition for next developer

Takeover is complete when all pass:

1. `scripts/termux-network-transport-probe.sh` shows reachable network transport and no dependency on legacy `idevice_id -n` for the main path.
2. `scripts/termux-network-e2e-smoke.sh` completes app deploy wirelessly after USB is unplugged.
3. `xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs` succeeds from Android Termux without macOS assistance.

### Continuation update (2026-03-09, tunnel dependency probe advanced)

This follow-up executed the top-priority takeover step: validate and unblock `pymobiledevice3 remote start-tunnel` dependencies on Android Termux.

What was re-validated first:

1. Android-side transport assumptions are unchanged:
   - `_apple-mobdev2` and `_remotepairing` remain visible in `mdns-scan`.
   - iPhone TCP reachability from Android still succeeds on `49152` (remotepairing) and `62078` (lockdownd).
   - Legacy network attach remains broken (`idevice_id -n` empty, `idevicedebugserverproxy -n` => `No device found`).

`pymobiledevice3` tunnel dependency findings:

1. `python3 -m pymobiledevice3 version` reports `8.2.0` in Termux.
2. Initial tunnel command failure moved from one missing module to another as deps were installed:
   - first missing `opack2`
   - then missing `pytun_pmd3`
3. After installing those dependencies, blocker narrowed to `qh3` binary/runtime compatibility.

`qh3` results in this session:

1. Prebuilt wheel path fails on Android with:
   - `ImportError: ... libgcc_s.so.1 not found`
2. Rebuilt `qh3` 1.5.6 from local source on-device (`--no-build-isolation`, `ANDROID_API_LEVEL=36`) to avoid wheel ABI mismatch.
3. Rebuilt extension now fails with a different loader error:
   - `ImportError: ... cannot locate symbol aws_lc_0_31_0_aes_hw_encrypt ...`
4. A stricter relink attempt (`AWS_LC_SYS_STATIC=1`, `RUSTFLAGS=-C link-arg=-Wl,--no-undefined`) did not yield a usable build and failed during cargo compilation in this environment (SIGSEGV in `target-lexicon` build step).

Interpretation update:

1. This confirms the tunnel path is still blocked before any real iPhone tunnel negotiation.
2. The current blocker is now tightly isolated to Android/Termux `qh3` build-link behavior (aws-lc symbol resolution), not device reachability.

Repo helper added for repeatable validation:

- `scripts/termux-pymd3-tunnel-probe.sh`

Usage:

1. Default serial, wifi mode, 60s timeout:
   - `./scripts/termux-pymd3-tunnel-probe.sh`
2. Override serial/mode/timeout:
   - `./scripts/termux-pymd3-tunnel-probe.sh 192.168.111.253:5555 wifi 90`

What it does:

1. Verifies ADB link and Termux Python/pymobiledevice3 baseline.
2. Checks `opack2`, `pytun_pmd3`, `qh3` imports.
3. Runs `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode` with timeout.
4. Classifies known blockers (`libgcc_s.so.1`, unresolved `aws_lc_0_31_0_*`, missing modules).

Updated immediate next step:

1. Fix `qh3` Android linkage so `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode` completes without import/linker errors.
2. Only after that, proceed to xtool backend integration against proven tunnel metadata output.

### Continuation update (2026-03-09, dependency bootstrap scripted; qh3 blocker unchanged)

This follow-up continued tunnel-path prep and made the current blocker easier to reproduce.

Repo scripts added:

1. `scripts/termux-pymd3-offline-bootstrap.sh`
   - Installs tunnel-critical deps from local wheel cache (`opack2`, `pytun-pmd3`).
   - Tries a larger optional offline dependency batch and reports expected platform-wheel failures.
   - Prints current import status for `opack2`, `pytun_pmd3`, `qh3`.
2. `scripts/termux-pymd3-tunnel-probe.sh`
   - End-to-end probe for `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode`.
   - Classifies known blockers (`libgcc_s.so.1`, unresolved `aws_lc_0_31_0_*`, missing modules).

Latest validated outputs:

1. `opack2` import: OK
2. `pytun_pmd3` import: OK
3. `qh3` import: FAIL with unresolved symbol:
   - `aws_lc_0_31_0_aes_hw_encrypt`
4. `start-tunnel --script-mode`: still blocked at `qh3` import/load stage.

Additional build experiments performed on Android:

1. Rebuilt `qh3` from local source with:
   - `ANDROID_API_LEVEL=36`
   - `CARGO_BUILD_JOBS=1`
2. Rebuild variants attempted:
   - `AWS_LC_SYS_STATIC=1`
   - `AWS_LC_SYS_CMAKE_BUILDER=1`
3. Result: build/install succeeds, but runtime linker error is unchanged (same unresolved `aws_lc_0_31_0_*` symbol family).

Optional dependency bootstrap note:

1. Offline install of many pure-python deps now works.
2. Some deps remain blocked by missing non-macOS wheels in local cache (example seen: `lzfse` required by `pyimg4` path).
3. These are secondary to current tunnel blocker because the failing edge remains `qh3` load/link.

Updated immediate next step:

1. Resolve `qh3` aws-lc symbol linkage on Android Termux (or replace qh3 path with a compatible QUIC backend) until this command works:
   - `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode`
2. Once that works, resume xtool transport backend integration and e2e smoke validation.

### Continuation update (2026-03-09, qh3 linkage fixed; tunnel now fails at discovery)

This follow-up completed the previously blocked `qh3` runtime/linkage step and moved the blocker forward.

What changed:

1. Rebuilt `qh3` from source on Android with a no-asm/dev-profile path that avoids the previous aws-lc unresolved symbols:
   - `ANDROID_API_LEVEL=36`
   - `AWS_LC_SYS_NO_ASM=1`
   - `MATURIN_PEP517_ARGS=--profile dev`
   - `pip install --no-build-isolation --force-reinstall --no-cache-dir .`
2. Result: `python3 -c 'import qh3'` now succeeds on Termux.
3. Added a practical Termux patch for `pymobiledevice3` CLI import behavior:
   - patched `pymobiledevice3/cli/remote.py` to lazily import `TunneldRunner`
   - avoids hard failure when optional `tunneld` server deps are missing during `remote start-tunnel` usage.

Repo scripts added/updated:

1. `scripts/termux-pymd3-qh3-fixup.sh`
   - installs tunnel-critical deps
   - rebuilds/reinstalls qh3 with Android-safe flags
   - applies lazy-import patch to remote CLI module
2. `scripts/termux-pymd3-tunnel-probe.sh` (updated)
   - now runs `start-tunnel` as root with Termux Python environment
   - classifies new state where tunnel stack runs but discovery finds no devices

Latest validated state after fix:

1. `opack2` import: OK
2. `pytun_pmd3` import: OK
3. `qh3` import: OK
4. `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode` now executes, but returns:
   - `ERROR Device is not connected`

Interpretation update:

1. The prior qh3 binary/link blocker is resolved.
2. Current blocker moved to pymobiledevice3 RemoteXPC service discovery on this Android runtime (no tunnel candidates found), despite earlier independent evidence that `_remotepairing` is visible via `mdns-scan`.

Immediate next step from here:

1. Investigate why pymobiledevice3 remote discovery returns no Wi-Fi tunnel services on this Termux context (zeroconf path/interface selection/runtime perms), then retry `start-tunnel`.
2. Once `start-tunnel --script-mode` returns endpoint metadata, proceed with xtool Android network transport backend integration (default path, no experimental flag).

### Smart takeover plan (recommended)

This section is the explicit next-step playbook for a stronger follow-up developer.

#### A. Reproduce exact current baseline first (must pass)

Run these from this repo on macOS:

1. `./scripts/termux-network-transport-probe.sh`
2. `./scripts/termux-pymd3-tunnel-probe.sh`

Expected right now:

1. transport probe shows `_apple-mobdev2` + `_remotepairing` visibility and TCP reachability.
2. tunnel probe shows:
   - `opack2/pytun_pmd3/qh3` imports all OK
   - `start-tunnel` returns `Device is not connected`

If this baseline differs, fix that first before touching xtool code.

#### B. Important local-state caveat (easy to miss)

There is an on-device runtime patch applied to Termux Python package files:

1. `pymobiledevice3/cli/remote.py` was patched for lazy `TunneldRunner` import.
2. This patch is **not** automatically persisted by pip upgrades/reinstalls.
3. Reapply with:
   - `./scripts/termux-pymd3-qh3-fixup.sh`

Treat this as part of environment bootstrap until a proper upstream/repo-contained path exists.

#### C. Highest-value diagnostic focus (discovery gap)

Goal: explain why `pymobiledevice3 remote start-tunnel -t wifi` sees no device even though `mdns-scan` sees `_remotepairing`.

Collect side-by-side evidence in one run:

1. `adb ... su 10210 -c 'timeout 20 mdns-scan | grep -Ei "remotepairing|apple-mobdev2"'`
2. `adb ... su 10210 -c 'timeout 30 python3 -m pymobiledevice3 remote browse'`
3. `adb ... su -c 'timeout 30 python3 -m pymobiledevice3 remote browse'`
4. `adb ... su -c 'timeout 60 python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode'`

Interpretation target:

1. If (1) has service lines but (2-4) are empty/no-device, the issue is inside pymobiledevice3 zeroconf/interface selection/runtime context, not raw network reachability.

#### D. Concrete unblock path before xtool integration

Do not start xtool transport integration until this gate passes:

1. `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode`
2. It must print endpoint data (`<host> <port>`) instead of `Device is not connected`.

Only after that:

1. wire xtool Android network install/launch flow to the proven tunnel path by default (no experimental flag).
2. keep existing macOS behavior unchanged.

#### E. Suggested xtool integration insertion points

Primary files to extend once tunnel metadata is available:

1. `Sources/XKit/Installation/Connection.swift`
2. `Sources/XKit/Installation/ConnectionManager.swift`
3. `Sources/XToolSupport/ConnectionOptions.swift`
4. `Sources/XToolSupport/InstallCommand.swift`
5. `Sources/XToolSupport/LaunchCommand.swift`
6. `Sources/XToolSupport/DevCommand.swift`

Design constraint:

1. Android `--network` path should no longer rely on legacy `.only(.network)` `Device(...)` lookup for success.

#### F. Fast fail conditions to avoid wasted time

Stop and re-bootstrap if any of these occur:

1. `qh3` import fails again (rerun `scripts/termux-pymd3-qh3-fixup.sh`).
2. `start-tunnel` fails due to missing Python modules (dependency drift).
3. USB pairing baseline breaks (`scripts/termux-ios-usb-pair-retry.sh` no longer succeeds).

#### G. Deliverable artifact expected from next developer

Before next handoff, include all of:

1. exact command + output showing successful `start-tunnel --script-mode` on Android.
2. exact command + output showing `xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs` succeeds from Android with iPhone unplugged.
3. updated script(s) that reproduce the successful flow in one pass.

### Continuation update (2026-03-09, discovery gap narrowed to missing remote pair records)

This follow-up executed the recommended baseline/probe sequence and then drilled into why `start-tunnel` still reports `Device is not connected`.

Re-validated baseline (as instructed):

1. `./scripts/termux-network-transport-probe.sh`
   - confirms `_apple-mobdev2` + `_remotepairing` visibility and raw TCP reachability.
   - still confirms legacy path failure (`idevice_id -n` empty, `idevicedebugserverproxy -n` no device).
2. `./scripts/termux-pymd3-tunnel-probe.sh`
   - `opack2/pytun_pmd3/qh3` imports all pass.
   - `remote start-tunnel -t wifi --script-mode` still returns `Device is not connected`.

Additional assumption-test commands run:

1. `python3 -m pymobiledevice3 remote browse` (both `su 10210` and `su -c` contexts)
   - output remains `{ "usb": [], "wifi": [] }`.
2. Direct bonjour helper against `_remotepairing`:
   - `asyncio.run(browse_service("_remotepairing._tcp.local", timeout=6))`
   - returns valid entries with host/port/TXT (identifier/authTag/ver/minVer/flags).
3. Direct bonjour helper against `_remotepairing-manual-pairing`:
   - returns `0` entries.
4. `python3 -m pymobiledevice3 remote pair`
   - fails with: `No devices were found during bonjour browse`.
5. Direct manual-pairing protocol attempt against the visible `_remotepairing` endpoint
   - using `create_core_device_service_using_remotepairing_manual_pairing(identifier, host, port)`
   - reaches pairing flow internals, then fails with `ConnectionResetError: [Errno 104] Connection reset by peer`.

Critical root-cause finding from package internals:

1. `pymobiledevice3 remote start-tunnel -t wifi` uses `get_remote_pairing_tunnel_services(...)`.
2. That path only iterates identifiers from local `remote_*` pairing records:
   - source behavior: `iter_remote_paired_identifiers()` -> files from `~/.pymobiledevice3/remote_*`.
3. Current Android environment has no remote pair records:
   - `pair_record_home=/data/data/com.termux/files/home/.pymobiledevice3`
   - `remote_pair_identifiers=[]`.
4. Therefore, even with visible `_remotepairing` mDNS services and working TCP reachability, `start-tunnel` has no identifiers to attempt and exits `Device is not connected`.

Repo script change made in this follow-up:

1. Updated `scripts/termux-pymd3-tunnel-probe.sh` to include a new preflight section before `start-tunnel`:
   - prints remote pairing record directory + identifiers.
   - prints raw `_remotepairing` service snapshot from `pymobiledevice3.bonjour.browse_service`.
2. Interpretation logic now classifies a dedicated blocker when:
   - `start-tunnel` says `Device is not connected`,
   - remote pair identifier list is empty,
   - raw `_remotepairing` discovery is present.

Immediate next step narrowed from this state:

1. Establish how to create/populate `~/.pymobiledevice3/remote_*` records on Android for this iOS 26 device/runtime.
   - likely through a successful RemotePairing flow compatible with currently advertised services.
2. Only after remote pair records exist, retry:
   - `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode`
3. Proceed to xtool transport integration only after the tunnel command returns endpoint metadata.

### Continuation update (2026-03-09, pairing-record gate confirmed)

This follow-up verified that the current tunnel failure is gated by missing RemotePairing records, and added script-level checks for it.

What was validated:

1. `python3 -m pymobiledevice3 remote browse` remains empty (`usb=[]`, `wifi=[]`) even though low-level service visibility exists.
2. Direct `pymobiledevice3.bonjour.browse_service("_remotepairing._tcp.local")` returns valid entries:
   - host: `Stephan-iPhone.local`
   - port: `49152`
   - TXT includes `identifier=714AE5BD-91F4-44A3-8867-AD714FA3FA39`
3. Local remote-pair identifier list is empty:
   - `pair_record_home=/data/data/com.termux/files/home/.pymobiledevice3`
   - `remote_pair_identifiers=[]`
4. `_remotepairing-manual-pairing._tcp.local` browse currently returns no entries in this runtime (`[]`).
5. Direct protocol probe against visible `_remotepairing` endpoint using manual-pairing helper still fails (`ConnectionResetError`), so this did not produce a usable `remote_*` record.

Repo script update made:

1. Updated `scripts/termux-pymd3-tunnel-probe.sh` to print all of:
   - remote pair record home path + current identifiers
   - raw `_remotepairing` service snapshot
   - raw `_remotepairing-manual-pairing` service snapshot
2. Added a dedicated interpretation path when:
   - `start-tunnel` returns `Device is not connected`
   - `remote_pair_identifiers=[]`
   - `_remotepairing` is visible

Resulting interpretation now shown by script:

1. qh3/runtime is no longer the blocker.
2. Android has transport reachability + `_remotepairing` visibility.
3. Tunnel startup is blocked because there are no local `remote_*` pairing records to verify against.
4. In this state, manual-pairing service is also not advertised, which likely prevents on-device creation of those records.

Highest-value next step from this point:

1. Determine a reliable way to obtain/populate `~/.pymobiledevice3/remote_*` on Android (either by enabling a successful remote/manual pairing flow on-device or importing a compatible record bootstrap path), then re-run:
   - `./scripts/termux-pymd3-tunnel-probe.sh`
2. Proceed to xtool backend integration only after `start-tunnel --script-mode` prints endpoint metadata instead of `Device is not connected`.

### Continuation update (2026-03-09, remote-pair bootstrap script added)

This follow-up added a dedicated bootstrap probe to separate "missing records" from "service not available".

Repo script added:

1. `scripts/termux-pymd3-remote-pair-bootstrap.sh`
   - checks current `~/.pymobiledevice3` remote pair identifiers
   - probes `_remotepairing-manual-pairing._tcp.local`
   - if present, attempts non-interactive pairing bootstrap via `pymobiledevice3` tunnel-service API
   - verifies whether `remote_*` files were created

Latest validated output on this device/runtime:

1. `remote_pair_identifiers=[]`
2. manual-pairing browse count is `0`
3. script exits with:
   - `BLOCKED: _remotepairing-manual-pairing is not advertised right now; cannot bootstrap remote_* record non-interactively.`

Interpretation update:

1. This reinforces that tunnel startup is currently gated by missing local remote pair records.
2. On this iPhone state/runtime, the manual-pairing mDNS service needed for straightforward on-device record bootstrap is not currently advertised.
3. Without either:
   - manual-pairing service availability, or
   - an alternate trusted bootstrap/import path for `remote_*` records,
   `start-tunnel -t wifi` remains blocked at `Device is not connected`.

### Continuation update (2026-03-09, ownership gate discovered and scripted)

This follow-up found and fixed an additional local-state blocker that can silently break remote-pair bootstrap attempts.

Important finding:

1. `~/.pymobiledevice3` on Android had wrong ownership from prior root-run setup:
   - `drwxr-xr-x root root ... /data/data/com.termux/files/home/.pymobiledevice3`
2. In that state, Termux UID `10210` could not write to the directory.
3. This would prevent creation of `remote_*` records even if pairing succeeded.

Ownership fix applied:

1. `chown -R 10210:10210 /data/data/com.termux/files/home/.pymobiledevice3`
2. `chmod 700 /data/data/com.termux/files/home/.pymobiledevice3`

Post-fix validation:

1. Termux UID can now write to `~/.pymobiledevice3` (`touch` test passes).
2. `./scripts/termux-pymd3-tunnel-probe.sh` now prints directory ownership + writability explicitly.
3. `./scripts/termux-pymd3-remote-pair-bootstrap.sh` now checks/fixes ownership (default autofix enabled) before bootstrap attempts.

Current state after ownership fix:

1. `remote_pair_identifiers=[]` still empty.
2. `_remotepairing._tcp` still visible with valid host/port/identifier.
3. `_remotepairing-manual-pairing._tcp` still not advertised (`0` entries).
4. `start-tunnel -t wifi --script-mode` still returns `Device is not connected`.

Interpretation update:

1. Ownership was a real latent blocker and is now removed.
2. The remaining hard blocker is still remote-pair bootstrap availability (manual pairing service absent + no existing `remote_*` records).

Additional helper added in this follow-up:

1. `scripts/termux-pymd3-remote-record-import.sh`
   - imports a known-good `remote_*` pairing record file into Android Termux `~/.pymobiledevice3`
   - enforces ownership/perms (`10210:10210`, `700` dir, `600` file)
   - verifies `iter_remote_paired_identifiers()` after import

Purpose:

1. Enables fast A/B testing of the next hypothesis: if a valid `remote_*` record is supplied from a trusted source, does `start-tunnel -t wifi --script-mode` progress past `Device is not connected` on Android.

### Continuation update (2026-03-09, macOS-path parity probe scripted on Android)

User-requested direction in this follow-up: mirror the macOS network/CoreDevice idea on Android and test the equivalent path directly.

What was implemented:

1. Added Python runner:
   - `scripts/termux-pymd3-network-coredevice-runner.py`
   - It performs a CoreDevice-style sequence on Android Termux:
     1. inspect remote pairing records (`~/.pymobiledevice3/remote_*`)
     2. browse `_remotepairing._tcp.local`
     3. call `get_remote_pairing_tunnel_services()`
     4. if candidate exists: start tunnel (`start_tunnel(..., TCP)`), connect RSD, and optionally install/launch via:
        - `InstallationProxyService`
        - `AppServiceService`
2. Added shell wrapper:
   - `scripts/termux-pymd3-network-coredevice-probe.sh`
   - Pushes runner to Android via ADB, executes as Termux UID, prints JSON output, cleans up temp script.

Validated output in current unplugged-iPhone state:

1. `_remotepairing` browse returns valid service entries (host/port/TXT identifier).
2. `remote_pair_identifiers` is still empty.
3. `get_remote_pairing_tunnel_services()` returns empty list.
4. Runner exits with:
   - `status: no_tunnel_candidates`

Interpretation:

1. This confirms the Android equivalent of the macOS network path is blocked at the same gate:
   - no local remote pairing records available for RemotePairing tunnel candidate creation.
2. Reachability and mDNS browse are not the limiting factor.
3. Install/launch over this new path cannot start until tunnel candidates become available.

Additional script hardening in this follow-up:

1. Updated `scripts/termux-network-transport-probe.sh`:
   - when USB wireless-lockdown snapshot is absent (iPhone unplugged), MAC extraction now falls back to `_apple-mobdev2` mDNS line.
2. Re-validated probe after unplug:
   - now continues through neighbor/IP resolution and TCP checks instead of failing early at MAC parse.

### Continuation update (2026-03-09, Android macOS-parity network fallback implemented in xtool)

This follow-up implemented the requested direction: mirror the macOS CoreDevice-style network path on Android inside xtool itself (using `pymobiledevice3` APIs as the Android-hosted backend).

Repo changes (core behavior):

1. Added new bridge:
   - `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`
   - responsibilities:
     - spawn `python3` runner script dynamically
     - discover remote pairing tunnel candidates for target UDID
     - start tunnel (TCP), connect RSD, create remote trusted lockdown session
     - run network install (`InstallationProxyService.install_from_local`) and network launch (`AppServiceService.launch_application`)
2. Integrated installer fallback on non-macOS network mode:
   - `Sources/XKit/Integration/IntegratedInstaller.swift`
   - when `lookupMode == .only(.network)` and normal libimobiledevice path is unavailable, installer now calls `PyMobileDevice3NetworkBridge.install(...)`.
3. Integrated launch fallback on non-macOS network mode:
   - `Sources/XToolSupport/LaunchCommand.swift`
   - if selected network client has no libimobiledevice `Device` handle, launch now uses `PyMobileDevice3NetworkBridge.launch(...)`.
4. Integrated `dev run` fallback + log-stream guard:
   - `Sources/XToolSupport/DevCommand.swift`
   - non-macOS network/no-device path now launches via bridge instead of lockdown debugserver.
   - log streaming is now automatically disabled when no libimobiledevice device handle exists (clear message printed).

Deploy/test performed:

1. Rebuilt Linux ARM64 static binary in Docker:
   - `XTOOL_DISABLE_UNXIP=1 swift build -c release --product xtool -Xswiftc -static-stdlib`
2. Deployed to Android runtime path with atomic swap:
   - `/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool`
   - backup created: `xtool.bak-20260309180200`

Validated behavior after deploy (iPhone unplugged, wireless-only state):

1. `xtool devices --network --no-wait --raw-debug`
   - still shows mDNS visibility + wireless-lockdown cache network candidate.
2. `xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs`
   - now reaches new Android network fallback install path (no longer just indefinite waiting).
   - fails with explicit bridge error:
     - `No RemotePairing tunnel candidates found. Missing remote_* pairing records or unavailable remotepairing service.`
3. `xtool launch --network ...`
   - also fails with the same explicit tunnel-candidate/remote-record error.

Interpretation:

1. The architectural fallback is now wired into xtool on Android (major step completed).
2. Remaining blocker is no longer xtool network control-flow; it is backend readiness:
   - no usable RemotePairing tunnel candidates due missing local `remote_*` records.
3. Once `remote_*` records are present, the new fallback path is expected to progress to real tunnel/RSD install+launch instead of legacy `noDevice` behavior.

### Continuation update (2026-03-09, Android network launch/install succeeds via active lockdown tunnel endpoint)

This follow-up unblocked Android wireless run without requiring `remote_*` files by reusing an actively running lockdown tunnel endpoint.

What was done on Android:

1. USB trust/pair re-established:
   - `scripts/termux-ios-usb-pair-retry.sh`
   - `idevicepair pair` succeeded.
2. Started `pymobiledevice3 lockdown start-tunnel` in background (root):
   - command (working form):
     - `python3 -m pymobiledevice3 lockdown start-tunnel --udid 00008130-001C4CA030A1401C --usbmux /data/data/com.termux/files/usr/var/run/usbmuxd --script-mode`
   - produced endpoint:
     - `fd8e:2c2a:ab4f::1 56345`
3. Added IPv6 policy rule so other processes can route to tunnel subnet:
   - `ip -6 rule add to fd8e:2c2a:ab4f::/64 lookup 1027 priority 12000`
   - after rule, Android can connect to endpoint (`connect_ex == 0`, `ping6` works).

xtool source updates in this follow-up:

1. `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`
   - accepts optional env overrides:
     - `XTOOL_PYMD3_RSD` (explicit RSD endpoint)
     - `XTOOL_PYMD3_TCP_HOST` and `XTOOL_PYMD3_PAIR_RECORD` (optional fallback path)
   - install path now supports direct RSD-backed install (`InstallationProxyService(lockdown=rsd)`) when explicit RSD is provided.
   - launch path fixed to use `async with AppServiceService(rsd)` before invoking launch.

Validated result (Android Termux):

1. Network launch works over active tunnel endpoint:
   - `xtool launch --network ...` with `XTOOL_PYMD3_RSD=[fd8e:2c2a:ab4f::1]:56345` succeeds.
2. Full wireless dev run succeeds when using explicit active RSD endpoint and longer timeout:

```bash
cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool
XTOOL_PYMD3_RSD=[fd8e:2c2a:ab4f::1]:56345 \
  xtool dev run --network -u 00008130-001C4CA030A1401C --launch-timeout 600 --no-attach --no-logs
```

Observed output ends with:

1. `Installed app bundle ID: XTL-6JKMV57Y77.com.example.helloworldiosxtool`
2. `Launched hello_world_ios_xtool`

Interpretation:

1. This achieves Android-hosted wireless install+launch using a live lockdown tunnel endpoint.
2. It bypasses the unresolved `remote_*` record generation issue by consuming an explicit, already-running tunnel endpoint instead of discovering tunnel candidates from remote pair records.
3. Current operational dependency: tunnel process + route rule must be active before invoking network run/launch.

### Continuation update (2026-03-09, wireless bootstrap parity check + bridge bug fix)

This follow-up verified the same wireless bootstrap failure mode on macOS and fixed a bridge-side candidate filtering bug.

Key validation from macOS (user-run):

1. `sudo python3 -m pymobiledevice3 lockdown start-tunnel --mobdev2 --udid ... --script-mode`
   - prompts to select a paired `TcpLockdownClient` over network.
   - after selection, fails in `CoreDeviceTunnelProxy.start_tcp_tunnel()` with `IncompleteReadError` during tunnel establish.

Implication:

1. This failure pattern matches Android's network-only bootstrap failure and is not Android-specific packaging alone.
2. Paired network lockdownd (`TcpLockdownClient`) does not guarantee successful CoreDevice tunnel establish in this runtime state.

Repo fix applied:

1. `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`
   - removed premature `udid=` filter from `get_remote_pairing_tunnel_services(...)` lookup.
   - rationale: remote pairing records are keyed by remote identifier, not device UDID; pre-filtering by UDID can hide valid candidates.
   - new behavior:
     - enumerate tunnel candidates first,
     - connect candidate,
     - match by `rsd.udid` post-connect,
     - emit per-candidate diagnostic details on failure.

Current status after fix:

1. Bridge script runs correctly on Android (no syntax/runtime generation issues).
2. Without `remote_*` records, `xtool launch --network ...` now fails with explicit runtime message instead of ambiguous behavior:
   - `No RemotePairing tunnel candidates found...`
3. USB-bootstrapped explicit-RSD path remains the only validated working wireless install+launch route so far.

### Continuation update (2026-03-09, explicit challenge statement)

This section documents the current blocking challenge only.

Current challenge:

1. A classic lockdownd pairing record is present and reusable (`/data/data/com.termux/files/usr/var/lib/lockdown/00008130-001C4CA030A1401C.plist`), but no RemotePairing record (`remote_*`) is being persisted in `~/.pymobiledevice3`.
2. In both Android and macOS tests, direct RemotePairing handshake reaches pair-verify and then fails during pair-consent with connection close (`IncompleteReadError`), so `_pair()` does not complete and no `remote_*` file is written.
3. `_remotepairing-manual-pairing._tcp.local` is consistently not advertised in this runtime state.
4. Wireless-only `pymobiledevice3 remote start-tunnel -t wifi --script-mode` remains blocked with `Device is not connected` because `remote_pair_identifiers=[]`.
5. Wireless mobdev2/CoreDevice tunnel bootstrap also fails after paired network lockdown selection with `IncompleteReadError` at TCP tunnel establish (`CoreDeviceTunnelProxy.start_tcp_tunnel`).
6. Android `xtool` network flow works only when given an already-active, USB-bootstrapped RSD endpoint and matching IPv6 route rule; once that bootstrap dependency is removed, autonomous wireless initialization is still blocked by the above pairing/tunnel-establish failures.

### Continuation update (2026-03-09, Option 3+2 assumption tests continued)

This follow-up continued the selected plan (Option 3 primary, Option 2 fallback) with live iPhone-on-Android validation.

What was added in repo:

1. `scripts/termux-pymd3-remote-pair-trace.py`
   - extended to also test direct `create_core_device_tunnel_service_using_remotepairing(...)` attempts (not only manual-pair helper path).
2. `scripts/termux-pymd3-remote-pair-trace.sh`
   - now runs the enhanced trace on Android and stores pulled artifacts under `/tmp/termux-pymd3-remote-pair-trace-<timestamp>`.
3. `scripts/termux-pymd3-usb-force-remote-pair.py`
4. `scripts/termux-pymd3-usb-force-remote-pair.sh`
   - exploratory USB/CoreDevice probe to see whether Android can mint `remote_*` records through USB-bootstrapped tunnel path.

Key tests run and outcomes:

1. Baselines still reproduce:
   - `./scripts/termux-network-transport-probe.sh`
   - `./scripts/termux-pymd3-tunnel-probe.sh`
   - `_remotepairing` visible, `start-tunnel -t wifi` still no device.
2. Enhanced trace on Android + macOS parity confirms:
   - `_remotepairing-manual-pairing` remains absent.
   - direct manual helper path fails at pair-consent read phase (`ConnectionResetError`/`IncompleteReadError`).
   - direct `create_core_device_tunnel_service_using_remotepairing(...)` attempt fails with `ConnectionTerminatedError`.
3. Option 2 fallback A/B with imported `remote_*` record was tested explicitly:
   - imported synthetic `remote_<identifier>.plist` on Android.
   - `remote_pair_identifiers` became non-empty as expected.
   - **but** `remote start-tunnel -t wifi --script-mode` still returned `Device is not connected`.
   - trace still showed zero tunnel candidates plus `ConnectionTerminatedError` on direct remotepairing connect.
   - synthetic record was removed after the test to avoid polluting baseline.
4. USB/CoreDevice exploratory probe status:
   - termux-UID path hits `/dev/net/tun` permission denial.
   - root path can create a proxy tunnel endpoint, but RSD connect currently fails `OSError: [Errno 101] Network is unreachable` in this probe context.

Interpretation update:

1. Missing `remote_*` records are **not** the only blocker anymore.
2. Even when a record identifier exists locally, current remotepairing connect path still terminates during validation/consent stage.
3. Highest-value Option 3 work is now protocol/state analysis around RemotePairing connect/verify/consent termination (not just record bootstrap mechanics).

Artifact pointers from this follow-up:

1. Android trace bundle (enhanced):
   - `/tmp/termux-pymd3-remote-pair-trace-20260309-213755`
2. Android trace bundle (after imported-record A/B):
   - `/tmp/termux-pymd3-remote-pair-trace-20260309-214413`
3. macOS parity trace:
   - `/tmp/macos-pymd3-remote-pair-trace-2.json`

### Continuation update (2026-03-09, deeper protocol-state trace)

This follow-up instrumented method-level RemotePairing state transitions to verify exactly which branch fails.

Repo scripts added:

1. `scripts/termux-pymd3-remote-wire-trace.py`
2. `scripts/termux-pymd3-remote-wire-trace.sh`

What this trace captures:

1. method enter/exit/error sequence for:
   - `_attempt_pair_verify`
   - `_validate_pairing`
   - `_pair`
   - `_request_pair_consent`
   - `receive_response`
2. return values for key methods (not just exceptions).

Latest critical findings from Android trace:

1. For `_remotepairing` endpoint (`identifier=AE51125E-6010-436A-B4F1-EF0EAAF6A003` in this run), both paths show:
   - `_attempt_pair_verify` succeeds,
   - `_validate_pairing` returns `False` (explicitly),
   - so direct remotepairing connect fails with `ConnectionTerminatedError` by design.
2. Manual pairing helper path then attempts `_pair`, but consent response read fails with:
   - `IncompleteReadError: 0 bytes read on a total of 9 expected bytes`.
3. `_remotepairing-manual-pairing` service remains absent, so there is no dedicated manual-pairing endpoint currently advertised.

Important interpretation update:

1. This is now strongly split into two gates:
   - Pair-verify validation gate: current pair record does not validate (`_validate_pairing=False`).
   - Pair-consent bootstrap gate: fallback `_pair` attempt over `_remotepairing` is terminated before consent payload is read.
2. Option 2 import path only helps if the imported record is truly valid for the current remote identifier/session context.
   - Synthetic record import was explicitly tested and did **not** change `_validate_pairing=False` / `start-tunnel` failure.

Artifact for this trace run:

1. `/tmp/termux-pymd3-remote-wire-trace-20260309-214825.json`

Updated immediate next step:

1. Obtain a genuine `remote_*` record for the currently advertised remote identifier and test whether `_validate_pairing` flips to `True`.
2. If genuine record still fails validation, instrument compare fields (`public_key`, `remote_unlock_host_key`) against pair-verify expectations and inspect remote identifier churn across reconnects.

### Continuation update (2026-03-09, remote identifier churn + manual-service watcher)

This follow-up pushed harder on remote-record generation by testing additional triggers and adding an auto-watch bootstrap script.

New scripts added:

1. `scripts/termux-pymd3-trigger-manual-service.py`
   - toggles `EnableWifiConnections` off/on via USB lockdown and then re-checks `_remotepairing*` services.
2. `scripts/termux-pymd3-remote-pair-watch.py`
3. `scripts/termux-pymd3-remote-pair-watch.sh`
   - poll `_remotepairing-manual-pairing` for a configurable window and immediately attempt manual pair if it appears.

Important additional findings:

1. Remote identifier is not stable across state changes in this runtime:
   - observed sequence in this session included values like:
     - `AE51125E-...`
     - `26908012-...`
     - `D7692E6D-...`
2. Toggling `EnableWifiConnections` off/on did not surface `_remotepairing-manual-pairing`.
3. USB unpair/re-pair (`idevicepair unpair` + `idevicepair pair`) also did not surface `_remotepairing-manual-pairing`.
4. 45s watch run via new watcher script found:
   - `_remotepairing` present continuously,
   - `_remotepairing-manual-pairing` never present,
   - no `remote_*` file generated.
5. Synthetic record import A/B from earlier still stands: non-empty identifier list alone is insufficient; transport still fails if record is not actually valid to peer.

Interpretation refinement:

1. Current hard gate to real record generation is still absent manual-pairing service availability (or equivalent consent-capable path).
2. Remote identifier churn further weakens naive import-based fallback unless record generation can be aligned with the active identifier and accepted by peer.

Practical next step from this state:

1. Keep `termux-pymd3-remote-pair-watch.sh` running during any iPhone-side actions that might open a manual pairing window.
2. As soon as manual service appears, let watcher attempt pairing immediately and verify `remote_*` creation before the window closes.

Latest watcher artifact:

1. `/tmp/termux-pymd3-remote-pair-watch-20260309-215719.json`

### Continuation update (2026-03-09, phase-1 trace instrumentation added and validated)

This follow-up started the Option 3 path (fix RemotePairing handshake) and collected fresh assumption-test artifacts with iPhone attached to Android.

What was added:

1. New Python trace runner:
   - `scripts/termux-pymd3-remote-pair-trace.py`
   - captures:
     - `_remotepairing` and `_remotepairing-manual-pairing` browse snapshots
     - `get_remote_pairing_tunnel_services()` output
     - direct manual-pair helper attempt against discovered service endpoints
     - full traceback payloads and timing for failures
2. New Android wrapper:
   - `scripts/termux-pymd3-remote-pair-trace.sh`
   - pushes runner via ADB, executes as both `su 10210` and `su -c`, pulls JSON artifacts to host `/tmp/...`.

Assumption tests run in this follow-up:

1. `./scripts/termux-network-transport-probe.sh`
2. `./scripts/termux-pymd3-tunnel-probe.sh`
3. `./scripts/termux-pymd3-remote-pair-trace.sh`
4. Local parity run on macOS:
   - `python3 scripts/termux-pymd3-remote-pair-trace.py --output /tmp/macos-pymd3-remote-pair-trace.json`

Latest observed results:

1. Android assumptions remain unchanged:
   - `_remotepairing` visible
   - `_remotepairing-manual-pairing` absent
   - `remote_pair_identifiers=[]`
   - `start-tunnel -t wifi --script-mode` still returns `Device is not connected`
2. New trace runner confirms direct RemotePairing helper failure point in Termux UID path:
   - `_pair()` -> `_request_pair_consent()` -> `_receive_plain_response()`
   - fails with `ConnectionResetError: [Errno 104] Connection reset by peer`
3. macOS parity run shows the same phase failure signature:
   - same call-path around pair-consent
   - fails with `ConnectionResetError: [Errno 54] Connection reset by peer`
4. Root-context Android run can fail earlier with connection timeout; Termux UID run is the reliable diagnostic context.

Interpretation update:

1. This strengthens the hypothesis that the blocker is protocol/state at RemotePairing consent/tunnel bootstrap stage, not Android transport reachability or qh3 linkage.
2. Missing `remote_*` records remains true, but this trace now shows active pairing attempts are being reset during consent in both Android and macOS contexts.

Immediate next step (Option 3 execution target):

1. Instrument and patch `pymobiledevice3` RemotePairing consent path (or service selection path leading into it) to explain/avoid the consent-stage reset and allow `remote_*` record creation.
2. Keep Option 2 import path as fallback for A/B while patching, but do not treat import as the primary fix.

### Continuation update (2026-03-10, mac baseline pairing logic audit + reverse-engineering plan)

This follow-up answered a key strategy question: whether we can rely on old mac-only pairing logic or need to implement a new transport path ourselves.

What was audited:

1. Baseline `xtool` commit (`f7c9a33`) behavior was inspected directly:
   - `git show f7c9a33:Sources/XKit/Integration/IntegratedInstaller.swift`
   - `git show f7c9a33:Sources/XKit/Installation/ConnectionManager.swift`
2. Underlying dependency source was checked out at the pinned version from `Package.resolved`:
   - repo: `https://github.com/xtool-org/SwiftyMobileDevice`
   - commit: `280d0dc8153469944491aee2f19af29e9c7a77f0`
   - relevant files:
     - `/tmp/SwiftyMobileDevice/Sources/SwiftyMobileDevice/Device/Lockdown/LockdownClient.swift`
     - `/tmp/SwiftyMobileDevice/Sources/SwiftyMobileDevice/USBMux/USBMux.swift`

Verified mac baseline pairing flow (important):

1. It is classic lockdownd/usbmux pairing, not RemotePairing `remote_*` generation.
2. In baseline installer flow:
   - sets wireless lockdown keys (`WirelessBuddyID`, `EnableWifiConnections`)
   - reads existing USB pair record (`USBMux.pairRecord`)
   - mutates `HostID` + `SystemBUID`
   - calls `LockdownClient.pair(withRecord:)`
3. In SwiftyMobileDevice internals this maps to:
   - `lockdownd_pair_with_options(...)`
   - usbmux pair record read/write APIs (`usbmuxd_read_pair_record`, `usbmuxd_save_pair_record_with_device_id`)

Implication for Android strategy:

1. Porting old mac baseline pairing logic to Android is feasible, but it does not solve modern RemoteXPC tunnel bootstrap by itself.
2. The current blocker (`remote_*` creation + usable Wi-Fi tunnel candidates) is in newer RemotePairing/CoreDevice semantics, not legacy lockdownd pairing APIs.

Decision and next steps (reverse-engineering direction):

1. Perform protocol-level reverse engineering (clean-room style) of working mac sessions:
   - capture and diff successful mac transport sequences vs Android failures.
   - focus on RemotePairing state machine transitions (`pair-verify`, consent, tunnel-establish), not binary internals.
2. Build/patch an Android-native implementation path in our own code (`pymobiledevice3` bridge or direct backend):
   - objective is reproducible `remote_*` generation and tunnel candidate usability without macOS runtime dependency.
3. Keep old lockdownd pairing as prerequisite plumbing only (USB trust, wireless lockdown enable), not the final solution layer.

Concrete execution checklist for next developer:

1. Capture one successful mac wireless session artifact bundle (command timeline + service snapshots + tunnel endpoint details).
2. Capture matching Android failure bundle with the same target and close timing.
3. Diff at state-transition boundaries:
   - where `_validate_pairing` diverges
   - where consent read closes
   - where tunnel establish returns `IncompleteReadError`.
4. Implement one focused patch at a time in the Android backend and re-run existing probes:
   - `scripts/termux-pymd3-remote-wire-trace.sh`
   - `scripts/termux-pymd3-tunnel-probe.sh`
   - `scripts/termux-network-e2e-smoke.sh`

Success condition for this direction:

1. Android generates a genuine accepted `remote_*` record for the active remotepairing identifier.
2. `python3 -m pymobiledevice3 remote start-tunnel -t wifi --script-mode` returns usable endpoint metadata without USB bootstrap tunnel dependency.
3. `xtool dev run --network -u <UDID> --no-attach --no-logs` succeeds on Android without requiring pre-launched lockdown tunnel helper.

### Continuation update (2026-03-10, next-step replay with iPhone on macOS USB)

This follow-up executed the end-of-file reverse-engineering checklist in current device state (iPhone connected to macOS over USB, Android reachable over Wi-Fi ADB).

What was run:

1. Android baseline probes (from repo root on macOS):
   - `./scripts/termux-network-transport-probe.sh`
   - `./scripts/termux-pymd3-tunnel-probe.sh`
2. Parallel protocol-state artifacts (same active `_remotepairing` identifier observed on both hosts):
   - macOS: `python3 scripts/termux-pymd3-remote-wire-trace.py --timeout 25 > /tmp/macos-pymd3-remote-wire-trace-20260310.json`
   - Android: `./scripts/termux-pymd3-remote-wire-trace.sh 192.168.111.253:5555 /tmp/termux-pymd3-remote-wire-trace-20260310.json`
3. macOS wireless parity check:
   - `DEVELOPER_DIR=/Applications/Xcode-26.1.1.app/Contents/Developer /Users/stephan/environments/external/xtool/.build/debug/xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs`

Validated outcomes:

1. Android transport baseline remains unchanged:
   - `_apple-mobdev2` and `_remotepairing` visible
   - TCP to iPhone ports `49152` and `62078` reachable
   - `idevice_id -n` still empty
   - `remote_pair_identifiers=[]`
   - `pymobiledevice3 remote start-tunnel -t wifi --script-mode` still returns `Device is not connected`
2. New side-by-side wire traces (macOS + Android) show matching failure state transitions for the same identifier `C48A741C-5093-4793-9361-463258C8C281`:
   - `_attempt_pair_verify` succeeds
   - `_validate_pairing` returns `False`
   - direct remotepairing connect terminates (`ConnectionTerminatedError`)
   - manual-pair fallback enters `_pair` and then fails during consent read
     - macOS: `ConnectionResetError [Errno 54]`
     - Android: `IncompleteReadError` / connection close
3. macOS `xtool dev run --network` still succeeds end-to-end for install + launch in this state.
4. `python3 -m pymobiledevice3 remote pair` on macOS still fails with `No devices were found during bonjour browse`, reinforcing that working `xtool` wireless path and failing `pymobiledevice3` RemotePairing path are currently divergent.

Artifacts captured:

1. `/tmp/macos-pymd3-remote-wire-trace-20260310.json`
2. `/tmp/termux-pymd3-remote-wire-trace-20260310.json`

Interpretation update:

1. The checklist goal (capture matching mac success + Android failure bundles) is now satisfied with fresh artifacts.
2. The highest-signal common blocker remains RemotePairing validation/consent state (not raw discovery/reachability and no longer qh3 import/linking).
3. The current Android bridge path still depends on either:
   - valid RemotePairing records/candidates, or
   - an externally active lockdown tunnel endpoint (`XTOOL_PYMD3_RSD`).

Immediate next step from this point:

1. Instrument `pymobiledevice3` pair-verify inputs/outputs for this identifier on both hosts (record fields used in `_validate_pairing`) and diff them against an accepted session to isolate why validation remains `False`.

### Continuation update (2026-03-10, pair-verify field instrumentation on both hosts)

This follow-up implemented and ran the next planned step: collect explicit `_validate_pairing` request/response evidence from macOS and Android for the same active `_remotepairing` identifier.

Repo scripts added:

1. `scripts/termux-pymd3-validate-pairing-inspect.py`
   - browses `_remotepairing._tcp.local`, picks one target, runs `RemotePairingTunnelService.connect(autopair=True)`
   - intercepts `verifyManualPairing` exchanges and records:
     - `startNewSession`
     - request TLV type list
     - response TLV type list
     - response length
   - records runtime metadata:
     - host identifier (`self.identifier`)
     - ephemeral x25519 public key hash
     - resolved pair-record path and existence
2. `scripts/termux-pymd3-validate-pairing-inspect.sh`
   - pushes/runs the same inspector on Android via ADB as Termux UID `10210`
   - stores JSON artifact to host `/tmp/...`

Commands run:

1. macOS inspector:
   - `python3 scripts/termux-pymd3-validate-pairing-inspect.py --timeout 25 --output /tmp/macos-pymd3-validate-pairing-inspect-20260310.json`
2. Android inspector:
   - `./scripts/termux-pymd3-validate-pairing-inspect.sh 192.168.111.253:5555 /tmp/termux-pymd3-validate-pairing-inspect-20260310.json`

Artifacts captured:

1. `/tmp/macos-pymd3-validate-pairing-inspect-20260310.json`
2. `/tmp/termux-pymd3-validate-pairing-inspect-20260310.json`

Critical findings from the diff:

1. Both hosts hit the same target identifier:
   - `C48A741C-5093-4793-9361-463258C8C281`
2. `verifyManualPairing` exchange shape is identical on macOS and Android:
   - stage 1 (`startNewSession=true`):
     - request TLV types: `[6, 3]`
     - response TLV types: `[5, 6, 3]`
     - response length: `159`
   - stage 2 (`startNewSession=false`):
     - request TLV types: `[6, 5]`
     - response TLV types: `[7, 6]`
     - response length: `6`
3. Both hosts end with:
   - `validate_result=false`
   - `ConnectionTerminatedError`
4. Pair-record state is still empty on both hosts for this identifier:
   - macOS: `/Users/stephan/.pymobiledevice3/remote_C48A741C-5093-4793-9361-463258C8C281.plist` (missing)
   - Android: `/data/data/com.termux/files/home/.pymobiledevice3/remote_C48A741C-5093-4793-9361-463258C8C281.plist` (missing)

Interpretation update:

1. This narrows the failure further: there is no host-specific divergence in `verifyManualPairing` packet structure at this stage.
2. The unresolved gate is still semantic acceptance (`validate_result=false`) rather than connectivity or platform-specific parser/linker behavior.
3. A true accepted-session comparator is still missing because no genuine `remote_*` record currently exists for the active identifier on either host.

Immediate next step:

1. Capture an accepted RemotePairing session (or genuine `remote_*` record) for this identifier, then re-run the new inspector and diff the stage-2 `[7,6]` response semantics against the current failing baseline.

### Continuation update (2026-03-10, accepted-session bootstrap attempts in current USB topology)

Current topology during this follow-up:

1. iPhone connected to macOS via USB (not to Android).
2. Android remains reachable over Wi-Fi ADB.

Additional attempts and outcomes:

1. macOS direct forced remotepairing bootstrap attempt:
   - command: `python3 scripts/macos-force-remote-pair-record.py --udid 00008130-001C4CA030A1401C --timeout 8`
   - result: `_attempt_pair_verify` succeeds, then `_pair()` fails during consent read with:
     - `IncompleteReadError: 0 bytes read on a total of 9 expected bytes`
   - no `remote_*` pair record created.
2. Android manual-pairing watch in wireless-only state:
   - command: `./scripts/termux-pymd3-remote-pair-watch.sh 192.168.111.253:5555 60 /tmp/termux-pymd3-remote-pair-watch-20260310.json`
   - result:
     - `_remotepairing` present throughout polling
     - `_remotepairing-manual-pairing` remained absent (`manual_count=0` on all polls)
     - `before=[]`, `after=[]` for `remote_*` identifiers
3. Root export helper remains blocked in this CLI context due sudo password prompt requirement:
   - `./scripts/macos-remote-record-export.sh`
   - fails at `sudo` because no interactive password path is available from this run context.

Artifacts added:

1. `/tmp/termux-pymd3-remote-pair-watch-20260310.json`

Interpretation update:

1. Keeping iPhone on macOS USB is sufficient for the current diagnostic lane (no need to move cable yet).
2. The same consent-stage close still occurs even when forcing the path directly on macOS.
3. In this wireless-only Android observation window, there is still no manual-pairing service window to bootstrap `remote_*` records.

Practical operator note for live sessions:

1. Only plug iPhone into Android when specifically testing USB-bootstrapped tunnel fallback (`pymobiledevice3 lockdown start-tunnel ...`) or USB trust/pair recovery scripts.
2. For current RemotePairing consent/validation diagnostics, keeping iPhone on macOS USB is fine.

### Continuation update (2026-03-10, deeper verifyManualPairing decode + cross-host trigger test)

This follow-up continued without moving the cable to Android and focused on extracting higher-signal pairing validation data.

Repo/script updates:

1. Enhanced `scripts/termux-pymd3-validate-pairing-inspect.py` to decode full TLV entries (type id/name, length, data hex), not just TLV type lists.
2. Added/used `scripts/termux-pymd3-validate-pairing-inspect.sh` for Android ADB execution parity.

New artifacts:

1. `/tmp/macos-pymd3-validate-pairing-inspect-20260310b.json`
2. `/tmp/termux-pymd3-validate-pairing-inspect-20260310b.json`
3. `/tmp/termux-pymd3-remote-pair-watch-during-macos-xtool-20260310.json`

Critical new finding (high confidence):

1. On both macOS and Android, `verifyManualPairing` stage-2 response is explicitly:
   - `ERROR (type 0x07) = 0x02`
   - `STATE (type 0x06) = 0x04`
2. This is now directly observed from decoded TLV payload, not inferred from exceptions.
3. Both hosts still report `validate_result=false` and terminate with `ConnectionTerminatedError` after the same response shape.

Cross-host trigger test performed:

1. Ran Android manual-pair watcher concurrently while macOS successfully completed wireless `xtool dev run --network ...`.
2. During that window:
   - `_remotepairing` remained visible.
   - `_remotepairing-manual-pairing` remained absent (`manual_count=0` for all polls).
   - Android `remote_pair_identifiers` remained empty before/after watch.

Interpretation update:

1. A successful macOS `xtool` wireless install/launch run does not, by itself, open a manual-pairing mDNS window visible to Android in this state.
2. The strongest current protocol signal is now the stable stage-2 pair-verify rejection (`ERROR=0x02`, `STATE=0x04`) observed identically on both hosts.

Immediate next step:

1. Determine semantic meaning of `verifyManualPairing` error code `0x02` for this protocol/version and map it to concrete record/identity mismatch hypotheses (identifier, host key, or record trust material), then run one controlled A/B patch at a time.

### Continuation update (2026-03-10, synthetic remote-record A/B on macOS)

This follow-up ran one controlled A/B to test whether merely having a local `remote_*` file changes the stage-2 rejection.

A/B steps:

1. Created synthetic local record on macOS for active identifier `C48A741C-5093-4793-9361-463258C8C281`:
   - path: `/Users/stephan/.pymobiledevice3/remote_C48A741C-5093-4793-9361-463258C8C281.plist`
   - contents: generated ed25519 keypair + empty `remote_unlock_host_key`.
2. Re-ran inspector:
   - `python3 scripts/termux-pymd3-validate-pairing-inspect.py --timeout 25 --output /tmp/macos-pymd3-validate-pairing-inspect-20260310c-synthetic.json`
3. Removed synthetic record immediately after test to restore baseline.

Artifact:

1. `/tmp/macos-pymd3-validate-pairing-inspect-20260310c-synthetic.json`

Result:

1. Even with `pair_record.exists=true`, `verifyManualPairing` stage-2 response remains exactly:
   - `ERROR=0x02`, `STATE=0x04`
2. `validate_result` stays `false` and connect ends with `ConnectionTerminatedError`.

Interpretation refinement:

1. Presence of a local `remote_*` file by itself is not sufficient.
2. This strengthens the earlier conclusion that the peer is rejecting trust material semantics, not just missing-file state.

### Continuation update (2026-03-10, manual-service visibility re-check + remote-pair parity)

This follow-up kept the iPhone on macOS USB and continued Android-side observation in wireless-only mode.

Additional checks run:

1. Android service browse parity (same script under both contexts):
   - Termux UID (`su 10210`) and root (`su -c`) both see:
     - `_apple-mobdev2` entries
     - `_remotepairing` entries (identifier `C48A741C-5093-4793-9361-463258C8C281`)
     - no `_remotepairing-manual-pairing` entries (`0`)
2. Android CLI manual pair check:
   - `python3 -m pymobiledevice3 remote pair`
   - still returns: `No devices were found during bonjour browse`
3. Re-confirmed A/B invariance in macOS inspector output:
   - compared baseline vs synthetic-record run
   - stage-2 verify response is byte-equivalent in both:
     - `ERROR=0x02`, `STATE=0x04`

Interpretation update:

1. Lack of `_remotepairing-manual-pairing` is stable across Android runtime contexts (Termux UID and root).
2. The `remote pair` command remains gated by that manual-pair browse path in this state.
3. The synthetic-record A/B confirms stage-2 rejection payload is unchanged, reinforcing that record presence alone does not satisfy peer validation.

### Continuation update (2026-03-10, host-identifier A/B and Android synthetic-record replay)

This follow-up continued protocol A/B testing without moving the iPhone cable.

Script enhancement:

1. Updated `scripts/termux-pymd3-validate-pairing-inspect.py` to support:
   - `--host-identifier <UUID>` override (forces `RemotePairingTunnelService.identifier` before connect).

Host-identifier swap tests:

1. macOS run forced to Android host identifier (`DD8A91F6-CA32-30E0-983C-8F309D653045`):
   - artifact: `/tmp/macos-pymd3-validate-pairing-inspect-20260310e-hostswap.json`
2. Android run forced to macOS host identifier (`DAC15754-32E4-3909-985B-496FD6D1B38F`):
   - artifact: `/tmp/termux-pymd3-validate-pairing-inspect-20260310e-hostswap.json`

Result:

1. Host-identifier swapping does not change failure semantics on either host.
2. Stage-2 response remains exactly:
   - `ERROR=0x02`
   - `STATE=0x04`
3. `validate_result` stays `false` and connect still ends at `ConnectionTerminatedError`.

Android synthetic-record replay (fresh check):

1. Injected synthetic `remote_C48A741C-5093-4793-9361-463258C8C281.plist` on Android again.
2. Re-ran:
   - `./scripts/termux-pymd3-tunnel-probe.sh`
   - `scripts/termux-pymd3-validate-pairing-inspect.sh ...`
3. Observed:
   - `remote_pair_identifiers` becomes non-empty as expected.
   - `remote start-tunnel -t wifi --script-mode` still returns `Device is not connected`.
   - inspect still shows stage-2 `ERROR=0x02` / `STATE=0x04` and `validate_result=false`.
4. Removed synthetic record after test to restore baseline.

Interpretation refinement:

1. Rejection is not resolved by:
   - adding a local `remote_*` file,
   - or forcing host identifier to match the other host.
2. Current highest-signal hypothesis remains deeper trust-material mismatch for verify stage-2 (peer rejects proof material with stable error `0x02`).
