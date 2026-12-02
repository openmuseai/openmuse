#!/usr/bin/env python3
"""Check block-style Dart path dependencies before building a release.

Read-only diagnostic for the repository's pubspec style, not a substitute for
pub resolution, pinned provenance or the final artifact closure scan.
"""
import argparse
import json
from pathlib import Path
import re


def inspect(manifest):
    manifest = Path(manifest).resolve()
    if not manifest.is_file():
        return [{'consumer': str(manifest), 'reason': 'manifest-missing'}]
    problems = []
    for number, line in enumerate(manifest.read_text().splitlines(), 1):
        match = re.fullmatch(r'\s+path:\s*(.*?)\s*', line)
        if not match:
            continue
        value = match[1]
        if value.startswith(('"', "'")):
            quote = value[0]
            end = value.find(quote, 1)
            if end < 0:
                problems.append({'consumer': str(manifest), 'line': number,
                                 'reason': 'unclosed-path-quote'})
                continue
            value = value[1:end]
        else:
            value = value.split(' #', 1)[0].strip()
        # `path: ^1.9.1` is a hosted package, not a path dependency.
        if not value.startswith(('./', '../', '/')):
            continue
        target = (manifest.parent / value).resolve()
        if not (target / 'pubspec.yaml').is_file():
            problems.append({'consumer': str(manifest), 'line': number,
                             'dependency': value, 'resolved': str(target),
                             'reason': 'package-manifest-missing'})
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('manifests', nargs='+', type=Path)
    args = parser.parse_args()
    problems = [issue for manifest in args.manifests for issue in inspect(manifest)]
    print(json.dumps({'profile': 'openmuse.local-package-inputs/1',
                      'passed': not problems, 'problems': problems}, indent=2))
    return 1 if problems else 0


if __name__ == '__main__':
    raise SystemExit(main())
