#!/usr/bin/env python3
"""Collect actual OpenMuse simulator E2E evidence alongside flutter test."""
import argparse
import json
import re
import subprocess
import time
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('--device', required=True)
parser.add_argument('--package', default='com.openmuseai.mobile')
parser.add_argument('--evidence', type=Path, required=True)
args = parser.parse_args()
args.evidence.mkdir(parents=True, exist_ok=True)
started = time.time()
captured = set()
while time.time() - started < 900:
    found = subprocess.run(
        ['xcrun', 'simctl', 'get_app_container', args.device, args.package, 'data'],
        capture_output=True, text=True, timeout=20,
    )
    if found.returncode == 0:
        support = Path(found.stdout.strip()) / 'Library/Application Support'
        stage_file = support / 'pdf-application-stage'
        if stage_file.is_file() and stage_file.stat().st_mtime >= started:
            stage = stage_file.read_text().strip()
            if re.fullmatch(r'[a-z0-9-]{1,64}', stage) and stage not in captured:
                subprocess.run(
                    ['xcrun', 'simctl', 'io', args.device, 'screenshot', str(args.evidence / (stage + '.png'))],
                    check=True, capture_output=True, timeout=20,
                )
                (support / ('pdf-application-release-' + stage)).touch()
                captured.add(stage)
                print('Captured actual OpenMuse simulator stage:', stage, flush=True)
        result = support / 'pdf-application-result.json'
        if result.is_file() and result.stat().st_mtime >= started:
            value = json.loads(result.read_text())
            if not isinstance(value.get('passed'), bool) or not value.get('tests'):
                raise SystemExit('Invalid native suite result')
            (args.evidence / 'application-result.json').write_text(json.dumps(value, indent=2) + '\n')
            print('Actual OpenMuse simulator suite passed:', value['passed'], flush=True)
            raise SystemExit(0 if value['passed'] else 1)
    time.sleep(1)
raise SystemExit('Actual OpenMuse simulator suite did not complete within fifteen minutes')
