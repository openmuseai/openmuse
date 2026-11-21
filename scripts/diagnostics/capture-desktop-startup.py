#!/usr/bin/env python3
"""Launch a normal Desktop executable and capture only content-free timings.
Quit through the app UI to finish. Does not clear state, sign in, or kill apps.
A new process is process-cold; this does NOT claim a cold OS filesystem cache.
"""
import argparse
import json
import re
from pathlib import Path
import subprocess
import time


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--executable', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    args = parser.parse_args()
    if args.output.exists():
        parser.error('Use a new output path')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    start = time.monotonic()
    with args.output.open('x') as output:
        args.output.chmod(0o600)
        process = subprocess.Popen([str(args.executable)], stdout=subprocess.PIPE,
                                   stderr=subprocess.STDOUT, text=True)
        output.write(json.dumps({'kind': 'process_start', 'pid': process.pid}) + '\n')
        output.flush()
        for line in process.stdout:
            for prefix, kind in [('OMSTART ', 'startup'), ('OMTRACE ', 'connection')]:
                if prefix not in line:
                    continue
                try:
                    event = json.loads(line.split(prefix, 1)[1])
                    allowed = {'flow', 'stage', 'elapsedMs', 'processElapsedMs', 'ok',
                               'v', 'traceId', 'spanId', 'parentSpanId', 'phase',
                               'elapsedUs', 'tsUs', 'bytes', 'status', 'reused'}
                    if not isinstance(event, dict) or not set(event) <= allowed:
                        continue
                    if not re.fullmatch(r'[a-z][a-z0-9_.]{0,79}', event.get('stage', '')):
                        continue
                    output.write(json.dumps({**event, 'kind': kind,
                                 'observedMs': round((time.monotonic()-start)*1000, 3)}) + '\n')
                    output.flush()
                except (ValueError, KeyError, TypeError):
                    continue
        code = process.wait()
        output.write(json.dumps({'kind': 'process_exit', 'code': code}) + '\n')


if __name__ == '__main__':
    main()
