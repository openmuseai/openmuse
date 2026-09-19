"""Measure how long hx.exe takes to paint inside a ConPTY, like the app does.

Run with no arguments to measure the bundled Helix against the real app
environment, and with --no-lsp to see what the language servers cost.
"""

import argparse
import os
import time
from winpty import PtyProcess

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
PACKED = os.path.join(ROOT, "frontend", "client", "dist", "windows", "OpenMuse")
HELIX_DIR = os.path.join(PACKED, "data", "flutter_assets", "assets", "engines", "helix")
HX = os.path.join(HELIX_DIR, "hx.exe")
RUNTIME = os.path.join(HELIX_DIR, "runtime")
APPDATA = os.path.join(os.environ["APPDATA"], "openmuseai", "OpenMuse")
XDG = os.path.join(APPDATA, "helix-xdg")
WORKSPACE = os.path.join(ROOT, "frontend", "client")


def measure(label, argv, env, cwd, target_bytes=2048, timeout=60.0):
    start = time.time()
    try:
        proc = PtyProcess.spawn(argv, cwd=cwd, env=env, dimensions=(30, 100))
    except Exception as error:  # noqa: BLE001 - report and continue
        print(f"{label}: spawn failed: {error}")
        return None

    first = None
    total = 0
    chunks = []
    try:
        while time.time() - start < timeout:
            try:
                data = proc.read(65536)
            except EOFError:
                break
            if not data:
                break
            if first is None:
                first = (time.time() - start) * 1000
            total += len(data)
            chunks.append(data)
            if total >= target_bytes:
                break
    finally:
        try:
            proc.terminate(force=True)
        except Exception:  # noqa: BLE001 - best effort cleanup
            pass

    first_ms = "n/a" if first is None else f"{first:.0f}ms"
    print(f"{label}: first output {first_ms}, {total} bytes in {(time.time() - start) * 1000:.0f}ms")
    text = "".join(chunks)
    for line in text.splitlines()[:6]:
        cleaned = line.strip()
        if cleaned:
            print(f"    | {cleaned[:150]}")
    return first


def build_env(extra=None):
    env = {
        "HELIX_RUNTIME": RUNTIME,
        "XDG_CONFIG_HOME": XDG,
        "XDG_DATA_HOME": XDG,
        "TERM": "xterm-256color",
        "COLORTERM": "truecolor",
        "PATH": os.environ.get("PATH", ""),
        "USERPROFILE": os.environ.get("USERPROFILE", ""),
        "APPDATA": os.environ.get("APPDATA", ""),
        "LOCALAPPDATA": os.environ.get("LOCALAPPDATA", ""),
        "TEMP": os.environ.get("TEMP", ""),
        "TMP": os.environ.get("TMP", ""),
        "SYSTEMROOT": os.environ.get("SYSTEMROOT", ""),
        "WINDIR": os.environ.get("WINDIR", ""),
        "COMSPEC": os.environ.get("COMSPEC", ""),
        "PATHEXT": os.environ.get("PATHEXT", ""),
    }
    if extra:
        env.update(extra)
    return env


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default="", help="file to open (default: the workspace README)")
    parser.add_argument(
        "--packed",
        default="",
        help="packaged OpenMuse tree to probe, e.g. an extracted CI artifact "
        "(default: this checkout's frontend/client/dist/windows/OpenMuse)",
    )
    parser.add_argument("--workspace", default="", help="working directory for the editor sessions")
    parser.add_argument("--no-lsp", action="store_true", help="run with an empty languages.toml")
    parser.add_argument("--repeat", type=int, default=2)
    args = parser.parse_args()

    global HELIX_DIR, HX, RUNTIME, WORKSPACE
    if args.packed:
        HELIX_DIR = os.path.join(args.packed, "data", "flutter_assets", "assets", "engines", "helix")
        HX = os.path.join(HELIX_DIR, "hx.exe")
        RUNTIME = os.path.join(HELIX_DIR, "runtime")
    if args.workspace:
        WORKSPACE = args.workspace

    if not os.path.exists(HX):
        raise SystemExit(f"missing {HX}; pass --packed pointing at a packaged OpenMuse tree")

    target = args.file or os.path.join(WORKSPACE, "README.md")
    if not os.path.exists(target):
        raise SystemExit(f"missing target file {target}")

    languages = os.path.join(XDG, "helix", "languages.toml")
    print(f"hx        : {HX}")
    print(f"runtime   : {RUNTIME} (exists={os.path.isdir(RUNTIME)})")
    print(f"xdg       : {XDG}")
    print(f"languages : {languages} (exists={os.path.exists(languages)})")
    if os.path.exists(languages):
        with open(languages, encoding="utf-8", errors="replace") as handle:
            servers = [line.strip() for line in handle if line.startswith("[language-server.")]
        print(f"  enabled language servers: {servers}")
    print(f"target    : {target}")

    env = build_env()
    if args.no_lsp:
        probe_xdg = os.path.join(os.environ["TEMP"], "helix-probe-nolsp")
        os.makedirs(os.path.join(probe_xdg, "helix"), exist_ok=True)
        with open(os.path.join(probe_xdg, "helix", "languages.toml"), "w", encoding="utf-8") as handle:
            handle.write('use-grammars = { only = ["markdown"] }\n')
        env["XDG_CONFIG_HOME"] = probe_xdg
        env["XDG_DATA_HOME"] = probe_xdg

    for index in range(args.repeat):
        measure(f"run {index + 1} (version)", [HX, "--version"], env, WORKSPACE, target_bytes=32)
    for index in range(args.repeat):
        measure(f"run {index + 1} (open file)", [HX, "--working-dir", os.path.dirname(target), target], env, os.path.dirname(target))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
