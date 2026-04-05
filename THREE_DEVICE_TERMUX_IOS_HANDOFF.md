# Three-Device Handoff (Cleanup-Minimized)

Last updated: 2026-03-10

This is the compact operator runbook after cleanup. Historical research notes and one-off scripts were intentionally removed from the repo.

## 1. Scope

- Host A (macOS): `stephan-m1` (`192.168.111.152`)
- Host B (Android Termux over Wi-Fi ADB): `192.168.111.253:5555`
- iPhone UDID: `00008130-001C4CA030A1401C`
- Goal: Android-native wireless `xtool dev run --network` without macOS runtime dependency.

## 2. Current known-good behavior

- Wireless deploy + launch is validated on Android when run under root context (`su -c ...`).
- iPhone can be unplugged from Android USB after trust is accepted.
- Primary failure mode during repeated testing is stale background processes, not pairing semantics.

## 3. Canonical operator flow

1. Verify ADB connectivity:
   - `adb -s 192.168.111.253:5555 shell getprop ro.product.model`
2. If trust/pair needs refresh (with iPhone physically USB-attached and unlocked):
   - `./scripts/termux-ios-usb-pair-retry.sh`
3. Kill stale Android-side processes before each validation run:

```bash
adb -s 192.168.111.253:5555 shell "su -c 'ps -A -o PID,PPID,USER,ARGS | grep -E \"xtool|pymobiledevice3|xtool-pymd3-bridge|timeout [0-9]+ xtool\" | grep -v grep || true; pkill -9 -f xtool || true; pkill -9 -f pymobiledevice3 || true; pkill -9 -f xtool-pymd3-bridge || true; pkill -9 -f \"timeout [0-9]+ xtool\" || true; sleep 1; ps -A -o PID,PPID,USER,ARGS | grep -E \"xtool|pymobiledevice3|xtool-pymd3-bridge|timeout [0-9]+ xtool\" | grep -v grep || true'"
```

4. Run wireless deploy/launch validation:

```bash
adb -s 192.168.111.253:5555 shell "su -c 'export PREFIX=/data/data/com.termux/files/usr HOME=/data/data/com.termux/files/home TMPDIR=/data/data/com.termux/files/usr/tmp PATH=/data/data/com.termux/files/home/bin:/data/data/com.termux/files/usr/bin:/system/bin:/system/xbin USBMUXD_SOCKET_ADDRESS=UNIX:/data/data/com.termux/files/usr/var/run/usbmuxd; cd /data/data/com.termux/files/home/projects/hello-world-ios-xtool; timeout 240 xtool dev run --network -u 00008130-001C4CA030A1401C --no-attach --no-logs'"
```

Expected success markers:

- `Building` completes
- `Installing ... 100%`
- `Launched hello_world_ios_xtool`

Latest clean validation in this session (after pre-kill cleanup):

- Build completed (`Build complete! (5.66s)`).
- Install reached `100%`.
- Launch succeeded (`Launched hello_world_ios_xtool`).
- A later run reproduced intermittent install timeout (`Install timed out after 180s`) and left bridge Python processes; immediate retry after cleanup succeeded (`[Installing] 100%`, launch success).
- Most recent validation attempts in the latest cleanup pass timed out twice at install start (`[Installing] 0%` -> `Install timed out after 180s`), so instability remains intermittent.

## 4. Rebuild + redeploy xtool (when source changes)

Build in Linux ARM64 container/runtime:

```bash
swift build -c release --product xtool -Xswiftc -static-stdlib
```

Deploy atomically to Android:

```bash
SERIAL=192.168.111.253:5555
LOCAL_BIN=".build/aarch64-unknown-linux-gnu/release/xtool"
REMOTE_BIN="/data/data/com.termux/files/home/bin/squashfs-root/usr/bin/xtool"
TS="$(date +%Y%m%d%H%M%S)"

adb -s "$SERIAL" push "$LOCAL_BIN" /data/local/tmp/xtool.new
adb -s "$SERIAL" shell "su -c 'cp -f \"$REMOTE_BIN\" \"${REMOTE_BIN}.bak-${TS}\" 2>/dev/null || true; mv /data/local/tmp/xtool.new \"$REMOTE_BIN\"; chmod 755 \"$REMOTE_BIN\"'"
```

## 5. Code behavior that must be preserved

- `PyMobileDevice3NetworkBridge` keeps direct remotepairing fallback bootstrap logic when `remote_*` records are absent.
- Non-macOS bridge execution remains wrapped with `timeout` to avoid lingering Python subprocess hangs.
- Android wireless flow assumes root-run invocation path for tunnel/TUN permissions in this environment.

## 6. Remaining cleanup target

- Keep minimizing Android wireless code paths while preserving the validated root-run wireless deploy flow.
