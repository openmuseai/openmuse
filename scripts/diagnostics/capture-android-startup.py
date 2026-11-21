#!/usr/bin/env python3
"""Measure normal Mobile process-cold startup or same-PID foreground recovery.
Does not clear account data. Only SDK timing events are retained, never raw logs.
UI visibility and successful remote reads still require separate UI acceptance.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import time

PACKAGE = 'com.openmuseai.mobile'
FIELDS = {'flow', 'stage', 'elapsedMs', 'processElapsedMs', 'ok', 'v',
          'traceId', 'spanId', 'parentSpanId', 'phase', 'elapsedUs', 'tsUs',
          'bytes', 'status', 'reused'}


def timings(raw):
    events = []
    for line in raw.splitlines():
        for prefix, kind in [('OMSTART ', 'startup'), ('OMTRACE ', 'connection')]:
            if prefix not in line:
                continue
            try:
                event = json.loads(line.split(prefix, 1)[1])
                if not isinstance(event, dict) or not set(event) <= FIELDS:
                    continue
                if not re.fullmatch(r'[a-z][a-z0-9_.]{0,79}', event.get('stage', '')):
                    continue
                events.append({'kind': kind, **event})
            except (ValueError, TypeError):
                continue
    return events


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--adb', default='adb')
    parser.add_argument('--serial', required=True)
    parser.add_argument('--mode', choices=['cold', 'warm'], required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--settle-seconds', type=float, default=4)
    args = parser.parse_args()
    if args.output.exists() or not 0 <= args.settle_seconds <= 20:
        parser.error('Use a new output file and settle time between 0 and 20 seconds')
    base = [args.adb, '-s', args.serial]

    def adb(*command):
        result = subprocess.run(base + list(command), capture_output=True,
                                text=True, timeout=25)
        if result.returncode:
            raise RuntimeError('ADB command failed; inspect the device connection')
        return result.stdout

    package = adb('shell', 'cmd', 'package', 'list', 'packages',
                  '--user', '0', '-U', PACKAGE)
    match = re.search(r'^package:' + re.escape(PACKAGE) + r' uid:(\d+)$',
                      package, re.MULTILINE)
    if match is None:
        parser.error('Install the normal app for user 0 before measuring')
    app_uid = match.group(1)

    def pid():
        # Some OEMs retain a root-owned preload with the same process name.
        # Measure the installed app UID, never that preload or another user.
        rows = adb('shell', 'ps', '-A', '-o', 'UID,PID,NAME').splitlines()
        matches = [parts[1] for row in rows if len(parts := row.split()) == 3
                   and parts[0] == app_uid and parts[2] == PACKAGE]
        return matches[0] if len(matches) == 1 else ''

    previous = pid()
    if args.mode == 'cold':
        adb('shell', 'am', 'force-stop', PACKAGE)
    else:
        if not previous.isdigit():
            parser.error('Warm measurement requires an already running normal app')
        adb('shell', 'input', 'keyevent', 'KEYCODE_HOME')
    start = time.monotonic()
    activity = adb('shell', 'am', 'start', '-W', '-n', PACKAGE + '/.MainActivity')
    call_ms = (time.monotonic() - start) * 1000
    current = pid()
    if not current.isdigit() or (args.mode == 'warm' and current != previous):
        raise RuntimeError('Unexpected process change; no warm result is reported')
    time.sleep(args.settle_seconds)
    events = timings(adb('logcat', '-d', '--pid=' + current, '-v', 'raw'))
    data = {'mode': args.mode, 'pid': int(current), 'activityManager': activity,
            'observedStartCallMs': round(call_ms, 3),
            'settleSeconds': args.settle_seconds, 'events': events}
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with args.output.open('x') as output:
        args.output.chmod(0o600)
        output.write(json.dumps(data, indent=2) + '\n')
    print(json.dumps({'mode': args.mode, 'pid': int(current), 'events': len(events)}))


if __name__ == '__main__':
    main()
