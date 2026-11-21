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

    def pid():
        result = subprocess.run(base + ['shell', 'pidof', PACKAGE],
                                capture_output=True, text=True, timeout=5)
        return result.stdout.strip()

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
