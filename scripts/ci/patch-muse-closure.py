#!/usr/bin/env python3
"""Make build-muse-closure.py actually delete package-lock.json on --skip-pack.

shutil.rmtree() cannot remove a file; ignore_errors=True hid that, so the
Windows-recorded lockfile survived and `npm install` EINTEGRITY-failed on
macOS-packed @muse tarballs (run 35483234069). Idempotent: a tree that is
already patched is left alone.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

OLD = """        for stale in ('node_modules', 'package-lock.json'):
            target = out / stale
            if target.exists() or target.is_symlink():
                shutil.rmtree(target, ignore_errors=True)
"""

NEW = """        for stale in ('node_modules', 'package-lock.json'):
            target = out / stale
            if target.is_symlink() or target.is_file():
                target.unlink()
            elif target.is_dir():
                shutil.rmtree(target)
"""


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=None)
    args = parser.parse_args()
    root = (args.root or Path(__file__).resolve().parents[2]).resolve()
    path = root / "frontend" / "client" / "scripts" / "build-muse-closure.py"
    if not path.is_file():
        print(f"not found: {path}", file=sys.stderr)
        return 1
    text = path.read_text(encoding="utf-8")
    if NEW in text:
        print(f"already patched: {path}")
        return 0
    if OLD not in text:
        print(
            f"unexpected skip-pack cleanup in {path}; "
            "macOS will still delete package-lock.json from build-macos.sh",
            file=sys.stderr,
        )
        return 0
    path.write_text(text.replace(OLD, NEW), encoding="utf-8")
    print(f"patched {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
