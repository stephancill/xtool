# iOS `print(...)` Logs Not Visible in `xtool dev run`

## Problem

`xtool dev run` can build/install/launch/attach to an iOS app on a real device, but **Swift `print(...)` output is not visible** in terminal logs.

The app runs and debugger attach works, but only system/os-log noise appears (many `<private>` entries). The requirement is to see plain `print` output without switching app code to `Logger`/`NSLog`.

## Current Behavior

- App builds, installs, launches, and LLDB attaches successfully.
- App is interactive (touch freeze issue was fixed by attach flow changes).
- `print("[xtool-test] ...")` in SwiftUI `onAppear` and button tap does not appear in terminal output.
- Terminal output mostly includes system logs and redacted/private entries.

## Requirements

- Keep using plain Swift `print(...)` in app code.
- Do not require `Logger` or `NSLog` for developer prints.
- Keep always-on debugger attach.
- Keep crash backtraces for unhandled exceptions.
- Keep logs focused/low-noise.

## Environment / Pipeline

- Real iOS device (not simulator).
- Launch via:
  - `xcrun devicectl device process launch`
- Attach via LLDB remote device attach to PID.
- Logs currently collected via syslog relay / console integration in `xtool`.

## What Was Already Tried

1. Syslog relay streaming with process/pid filtering.
2. `devicectl ... launch --console` mode.
3. Launch env vars:
   - `OS_ACTIVITY_DT_MODE=1`
   - `NSUnbufferedIO=YES`
   - `CFLOG_FORCE_STDERR=YES`
   - `IDEPreferLogStreaming=YES`
4. LLDB attach sequencing fixes (`attach -c`, SIGSTOP handling, stop hooks).
5. Direct stdout/stderr forwarding attempt (reverted to honor plain `print` requirement).

Result: attach stability improved, but `print` still does not surface.

## Suspected Root Cause

The devicectl + LLDB attach pipeline is likely not forwarding app stdout/stderr for this device/iOS/runtime combination (or not in a way equivalent to Xcode debug console behavior).

## Ask

Need the correct launch + attach flow (devicectl/LLDB command sequence and options) that reliably surfaces plain Swift `print(...)` output from a real iOS device app to host terminal while preserving debugger attach and crash backtraces.
