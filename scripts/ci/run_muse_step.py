#!/usr/bin/env python3
"""Run one build step from frontend/client/scripts/lib/muse_windows.py.

The packaging library already owns the Windows specifics (vcvars, Flutter 3.27
discovery, node/pnpm staging, the Muse package build). Driving it from a tiny
Python file keeps the PowerShell entry points readable and avoids quoting a
Python one-liner inside a shell script.
"""
from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path


def load_library(root: Path):
    client = root / "frontend" / "client"
    lib = client / "scripts" / "lib"
    if not (lib / "muse_windows.py").is_file():
        raise SystemExit(f"muse_windows.py not found under {lib}")
    sys.path.insert(0, str(lib))
    import muse_windows  # noqa: PLC0415  (path is only valid after the insert)

    return muse_windows


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("step", choices=("info", "core", "packages"))
    parser.add_argument("--root", type=Path, default=None, help="repository root")
    parser.add_argument(
        "--cargo-profile",
        default="production-windows-x86",
        help="cargo-make profile for the Rust core",
    )
    parser.add_argument("--skip-tests", action="store_true")
    args = parser.parse_args()

    root = (args.root or Path(__file__).resolve().parents[2]).resolve()
    mw = load_library(root)
    muse_root = mw.find_muse_root(root)

    if args.step == "info":
        print(f"repository root : {root}")
        print(f"muse root       : {muse_root}")
        print(f"client dir      : {mw.client_dir(root)}")
        print(f"frontend dir    : {mw.frontend_dir(root)}")
        print(f"flutter dir     : {mw.flutter_dir(root)}")
        print(f"dist dir        : {mw.dist_dir(root)}")
        print(f"harness dir     : {mw.harness_dir(root)}")
        print(f"flutter sdk     : {mw.flutter_home()}")
        return 0

    if args.step == "core":
        # cargo make must run from frontend/, where Makefile.toml lives.
        # Windows also needs the MSVC environment (vcvars); macOS/Linux do not.
        mw.require_flutter_327()
        frontend = mw.frontend_dir(root)
        if os.name == "nt":
            mw.run_vs(
                f"cargo make --profile {args.cargo_profile} appflowy-core-release",
                cwd=frontend,
            )
        else:
            mw.run(
                ["cargo", "make", "--profile", args.cargo_profile, "appflowy-core-release"],
                cwd=frontend,
            )
        return 0

    if args.step == "packages":
        mw.build_muse_packages(skip_tests=args.skip_tests, root=muse_root)
        return 0

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
