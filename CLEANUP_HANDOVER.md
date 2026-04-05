# Cleanup Handover (Minimization Pass)

Updated: 2026-03-10

Primary operational runbook remains:

- `THREE_DEVICE_TERMUX_IOS_HANDOFF.md`

Use that doc for end-to-end Android+iPhone workflow. This file is only for the code minimization/cleanup pass.

## Branch and baseline

- Branch: `chore/android-wireless-minimize-pass`
- Snapshot commit (pre-cleanup): `4b48e2e` (`chore: snapshot android wireless research state`)
- Parent baseline commit from feature branch: `f7c9a33`

## Cleanup goal

Reduce the large research-era diff to only required code and docs for the working Android wireless path.

## What has already been removed in this pass

Large research/debug surface deleted from working tree:

- `THREE_DEVICE_TERMUX_IOS_HANDOFF.backup-20260310.md`
- most ad-hoc Python/shell research scripts under `scripts/` (pair tracing, remote wire tracing, tunnel probes, bridge experiments)

Core code simplifications already applied:

- Removed `devices --raw-debug` CLI flag and related raw discovery plumbing.
- Removed unused `MountedDeveloperImage`/`mountedDeveloperImage()` from `Sources/XKit/Installation/Connection.swift`.
- Removed legacy tcp/pair-record branch from `PyMobileDevice3NetworkBridge` install mode.
- Removed non-essential env-override branches in bridge that were no longer used.
- Kept only timeout wrapping around bridge Python invocation on non-macOS to reduce lingering subprocess hangs.
- Further minimized `ConnectionManager` wireless-lockdown cache payload/hint shape to only required `supportsWirelessConnection` and removed dead snapshot/debug fields.
- Rewrote `THREE_DEVICE_TERMUX_IOS_HANDOFF.md` into a compact post-cleanup operator runbook that only references scripts/flows still present in repo.
- Removed `XTOOL_DISABLE_UNXIP` manifest toggle from `Package.swift`; unxip package linkage is no longer conditionally toggled by env var.
- Guarded XIP extraction codepaths behind compile-time `XTOOL_HAS_UNXIP` so default minimized builds do not require/link `libunxip`.

## Files still intentionally modified (core)

- `Package.swift`
- `Package.resolved`
- `Sources/XKit/GrandSlam/Anisette/ADIDataProvider.swift`
- `Sources/XKit/GrandSlam/Anisette/XADIProvider.swift`
- `Sources/XKit/Installation/Connection.swift`
- `Sources/XKit/Installation/ConnectionManager.swift`
- `Sources/XKit/Integration/PyMobileDevice3NetworkBridge.swift`
- `Sources/XToolSupport/DevicesCommand.swift`
- `THREE_DEVICE_TERMUX_IOS_HANDOFF.md`
- `scripts/termux-ios-usb-pair-retry.sh` (kept as canonical trust/pair trigger)

## Known unstable behavior during cleanup validation

Intermittent install-stage hangs still occur (`[Installing] 0%`) on some runs.

When this happens, the chain often leaves these lingering processes on Android:

- `timeout ... xtool dev run ...`
- `xtool`
- `timeout ... python3 ... xtool-pymd3-bridge-*.py --mode install ...`
- `python3 ... xtool-pymd3-bridge-*.py --mode install ...`

## Mandatory process cleanup before/after every validation run

Use this exact command from macOS:

```bash
adb -s 192.168.111.253:5555 shell "su -c 'ps -A -o PID,PPID,USER,ARGS | grep -E \"xtool|pymobiledevice3|xtool-pymd3-bridge|timeout [0-9]+ xtool\" | grep -v grep || true; pkill -9 -f xtool || true; pkill -9 -f pymobiledevice3 || true; pkill -9 -f xtool-pymd3-bridge || true; pkill -9 -f \"timeout [0-9]+ xtool\" || true; sleep 1; ps -A -o PID,PPID,USER,ARGS | grep -E \"xtool|pymobiledevice3|xtool-pymd3-bridge|timeout [0-9]+ xtool\" | grep -v grep || true'"
```

Then run validation:

```bash
adb -s 192.168.111.253:5555 shell "su -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd; cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool; timeout 420 xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs'"
```

Latest run in this session completed successfully:

- build complete (`Build complete! (5.66s)`)
- install complete (`[Installing] 100%`)
- launch complete (`Launched hello_world_ios_xtool`)

Intermittent behavior was reproduced again in a subsequent run:

- failed once with `Install timed out after 180s`
- lingering bridge install processes observed on Android (`timeout ... python3 ... xtool-pymd3-bridge-*.py --mode install ...`)
- immediate retry after mandatory cleanup succeeded end-to-end

Latest re-validation during `Package.swift` toggle cleanup:

- build still succeeds locally after manifest changes
- Android wireless validation timed out twice at install start (`[Installing] 0%` -> `Install timed out after 180s`)
- mandatory cleanup command remains required between attempts

## Remaining cleanup work

1. Split cleanup into one commit (per current direction) after final review.
