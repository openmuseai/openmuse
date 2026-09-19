"""Probe v5: is the threaded reader reliable?

Spawns the known-good case (hx README.md with the minimal env used earlier) and
the scratch case, both under the threaded reader, and reports byte counts.
"""

import os
import re
import threading
import time
from winpty import PtyProcess

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
PACKED = os.path.join(ROOT, "frontend", "client", "dist", "windows", "OpenMuse")
HELIX_DIR = os.path.join(PACKED, "data", "flutter_assets", "assets", "engines", "helix")
HX = os.path.join(HELIX_DIR, "hx.exe")
RUNTIME = os.path.join(HELIX_DIR, "runtime")
APPDATA = os.path.join(os.environ["APPDATA"], "openmuseai", "OpenMuse")
XDG = os.path.join(APPDATA, "helix-xdg")
CLIENT = os.path.join(ROOT, "frontend", "client")
TMP = os.path.join(os.environ["TEMP"], "helix-warm-probe")
SCRATCH = os.path.join(TMP, "muse-warm-scratch.md")
ANSI = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]|\x1b\][^\x07]*\x07|\x1b[=>]")

os.makedirs(TMP, exist_ok=True)
with open(SCRATCH, "w", encoding="utf-8") as handle:
    handle.write("# scratch marker scratchfilemarker\n")


def minimal_env():
    return {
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


class Reader:
    def __init__(self, proc):
        self.proc = proc
        self.chunks = []
        self._lock = threading.Lock()
        self._stop = threading.Event()
        threading.Thread(target=self._run, daemon=True).start()

    def _run(self):
        while not self._stop.is_set():
            try:
                data = self.proc.read(65536)
            except (EOFError, OSError):
                return
            if not data:
                return
            with self._lock:
                self.chunks.append((time.time(), data))

    def text(self):
        with self._lock:
            return ANSI.sub("", "".join(data for _, data in self.chunks))

    def total(self):
        with self._lock:
            return sum(len(data) for _, data in self.chunks)

    def stop(self):
        self._stop.set()


def run(label, argv, cwd, needle, wait=3.0, env=None):
    proc = PtyProcess.spawn(argv, cwd=cwd, env=env or minimal_env(), dimensions=(30, 100))
    reader = Reader(proc)
    try:
        time.sleep(wait)
        text = reader.text()
        print(f"{label}: {reader.total()} bytes, found={needle in text}")
        tail = [line for line in text.replace("\r", "\n").splitlines() if line.strip()]
        for line in tail[-3:]:
            print(f"    | {line.strip()[:120]}")
    finally:
        reader.stop()
        try:
            proc.terminate(force=True)
        except Exception:  # noqa: BLE001 - best effort
            pass


run("A known-good README (threaded)", [HX, "--working-dir", CLIENT, os.path.join(CLIENT, "README.md")], CLIENT, "Muse")
run("B scratch in TEMP (threaded)", [HX, "--working-dir", TMP, SCRATCH], TMP, "scratchfilemarker")
print("done")
