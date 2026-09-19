"""Probe v4: see what is really on screen after typing :open, and which Enter
byte submits the command line in this ConPTY."""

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
ANSI = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]|\x1b\][^\x07]*\x07|\x1b[=>]")

os.makedirs(TMP, exist_ok=True)
SCRATCH = os.path.join(TMP, "muse-warm-scratch.md")
PLAIN = os.path.join(TMP, "probe-doc.md")
for path, body in ((SCRATCH, "# scratch\n"), (PLAIN, f"# Warm pool probe\n\n{MARKER}\n\nline 5\n")):
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(body)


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

    def text_since(self, since):
        with self._lock:
            parts = [data for stamp, data in self.chunks if stamp >= since]
        return ANSI.sub("", "".join(parts)).replace("\r", "\n")

    def bytes_since(self, since):
        with self._lock:
            return sum(len(data) for stamp, data in self.chunks if stamp >= since)

    def stop(self):
        self._stop.set()


env = dict(os.environ)
env.update({"HELIX_RUNTIME": RUNTIME, "XDG_CONFIG_HOME": XDG, "XDG_DATA_HOME": XDG,
            "TERM": "xterm-256color", "COLORTERM": "truecolor"})

proc = PtyProcess.spawn([HX, "--working-dir", TMP, SCRATCH], cwd=TMP, env=env, dimensions=(30, 100))
reader = Reader(proc)
try:
    time.sleep(1.5)
    boot = reader.text_since(0)
    print(f"boot: {reader.bytes_since(0)} bytes, scratch_in_status={'muse-warm-scratch' in boot}")
    lines = [line for line in boot.splitlines() if line.strip()]
    print("  boot tail:")
    for line in lines[-4:]:
        print(f"    | {line.strip()[:130]}")

    steps = (("type only", b""), ("CR", b"\r"), ("LF", b"\n"), ("CR again", b"\r"))
    for label, terminator in steps:
        issued = time.time()
        if label == "type only":
            proc.write(f":open {PLAIN}")
        else:
            proc.write(terminator)
        time.sleep(1.2)
        text = reader.text_since(issued)
        print(f"{label}: {reader.bytes_since(issued)} bytes, "
              f"marker={MARKER in text}, status_doc={'probe-doc' in text}")
        tail = [line for line in text.splitlines() if line.strip()]
        for line in tail[-3:]:
            print(f"    | {line.strip()[:130]}")
        if MARKER in text:
            break
finally:
    reader.stop()
    try:
        proc.terminate(force=True)
    except Exception:  # noqa: BLE001 - best effort
        pass
    print("done")
