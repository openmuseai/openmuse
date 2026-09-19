"""Probe the exact warm-pool contract against the bundled hx.exe.

1. Start hx with no file: time to first byte and time until the UI settles.
2. `:open <raw path>` (unquoted): does the document paint, and how fast.
3. `:open <path with spaces>`: does the raw form survive spaces.

Reading happens on a thread because pywinpty's read() blocks until data arrives.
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
TMP = os.path.join(os.environ["TEMP"], "helix-warm-probe")
MARKER = "warmpoolmarkerxyz"
SPACE_MARKER = "spacemarkerabc"
ANSI = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]|\x1b\][^\x07]*\x07|\x1b[=>]")

os.makedirs(TMP, exist_ok=True)
PLAIN = os.path.join(TMP, "probe-doc.md")
SPACED = os.path.join(TMP, "probe doc with space.md")
with open(PLAIN, "w", encoding="utf-8") as handle:
    handle.write(f"# Warm pool probe\n\n{MARKER}\n\nline 5\n")
with open(SPACED, "w", encoding="utf-8") as handle:
    handle.write(f"# Spaced probe\n\n{SPACE_MARKER}\n")


def env():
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
        self._thread = threading.Thread(target=self._run, daemon=True)

    def start(self):
        self._thread.start()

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

    def snapshot(self):
        with self._lock:
            return list(self.chunks)

    def bytes_since(self, since):
        return sum(len(data) for stamp, data in self.snapshot() if stamp >= since)

    def marker_at(self, since, marker):
        """Return ms from `since` to the chunk that first shows `marker`."""
        text = ""
        for stamp, data in self.snapshot():
            if stamp < since:
                continue
            text += data
            if marker in ANSI.sub("", text):
                return (stamp - since) * 1000
        return None

    def stop(self):
        self._stop.set()


proc = PtyProcess.spawn([HX, "--working-dir", TMP], cwd=TMP, env=env(), dimensions=(30, 100))
reader = Reader(proc)
reader.start()
try:
    started = time.time()
    time.sleep(6.0)
    chunks = reader.snapshot()
    first = None if not chunks else round((chunks[0][0] - started) * 1000)
    text = ANSI.sub("", "".join(data for _, data in chunks))
    print(f"file-less start: first byte {first}ms, {reader.bytes_since(started)} bytes, "
          f"shows_picker={'probe-doc' in text}")

    for label, target, marker in (("plain", PLAIN, MARKER), ("spaced", SPACED, SPACE_MARKER)):
        issued = time.time()
        proc.write(f":open {target}\r")
        found = None
        deadline = issued + 5.0
        while found is None and time.time() < deadline:
            time.sleep(0.05)
            found = reader.marker_at(issued, marker)
        total = reader.bytes_since(issued)
        if found is None:
            print(f":open {label}: MISSING after 5000ms, {total} bytes")
        else:
            print(f":open {label}: painted after {found:.0f}ms, {total} bytes")
        time.sleep(0.5)
finally:
    reader.stop()
    try:
        proc.terminate(force=True)
    except Exception:  # noqa: BLE001 - best effort
        pass
    print("done")
