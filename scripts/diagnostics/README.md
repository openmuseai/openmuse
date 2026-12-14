# Normal-build startup diagnostics

These probes keep existing accounts and caches. They do not install a test
entry, clear app data, sign in, or manipulate unrelated processes. Reserve the
Android device before running a probe: cold mode stops the normal Mobile app;
warm mode sends Home and brings that same process to the foreground.

Both scripts retain only the SDK's `OMSTART` / `OMTRACE` timing fields, rejecting
unknown fields and invalid stage names. They never save raw application logs.
Outputs are created exclusively with mode `0600`; use a new output filename for
every run. Review evidence before checking it into source control.

```sh
python3 scripts/diagnostics/capture-desktop-startup.py \
  --executable /absolute/path/OpenMuse.app/Contents/MacOS/OpenMuse \
  --output /private/tmp/desktop-cold-1.jsonl
```

Quit Desktop normally through its UI to finish capture. `observedMs` starts
immediately before process creation and includes native initialization and
stdout delivery. `processElapsedMs` starts with the first Dart startup trace.
Do not compare these two clocks as if they had the same origin.

```sh
python3 scripts/diagnostics/capture-android-startup.py \
  --adb /absolute/path/platform-tools/adb --serial DEVICE_SERIAL \
  --mode cold --output /private/tmp/mobile-cold-1.json
python3 scripts/diagnostics/capture-android-startup.py \
  --adb /absolute/path/platform-tools/adb --serial DEVICE_SERIAL \
  --mode warm --output /private/tmp/mobile-warm-1.json
```

The Android package is the normal `com.openmuseai.mobile`. Warm mode verifies
the PID is unchanged; it selects user 0's installed package UID and excludes
OEM root-owned preloads with the same process name. ActivityManager may call this `UNKNOWN` rather than
`HOT` because it only brings the existing activity forward. The logcat result
contains all retained events for that PID, so compare successive warm captures
by their new lifecycle flow IDs rather than counting cumulative events again.

Use a normal release build with `OPENMUSE_CONNECTION_TRACE=true` for connection
stages. Startup stages are emitted independently. First frames, account-ready,
DSH HTTP-ready, and remote catalog-ready measure different outcomes. Verify the
visible UI separately; a cached catalog is not proof of a successful reconnect.

For a reconnect probe, keep Mobile in the foreground, quit/restart its selected
Desktop normally, then request its catalog. Require successful native catalog
responses and `mobile.catalog_load` success after recovery. Record HTTP header
status alongside the matching span's end; do not infer status from an end event
alone. Never replay session creation or message commands to obtain timings.

Report individual samples and build IDs. Process-cold probes preserve OS caches,
and three samples do not establish a P95 or a network availability guarantee.
