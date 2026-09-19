"""Faithful screen capture through DXGI Desktop Duplication.

GDI BitBlt / CopyFromScreen misses GPU-composited layers (Flutter renders through
ANGLE), while desktop duplication returns exactly what the DWM composites, so it
can tell an app that really paints black apart from a capture artifact.
"""

import argparse
import ctypes
import os
import subprocess
import sys
import time

import dxcam
from PIL import Image

FLASH_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "force-frame.ps1")


def nudge_desktop() -> None:
    """Force a new composited frame when the desktop is otherwise static.

    Desktop Duplication only hands out a frame after the composed image changed.
    Moving the pointer does not help (the cursor is not part of the duplicated
    image), so flash a 6x6 topmost window in the far corner from a real child
    process: that dirties the composition without covering the application.
    """
    try:
        subprocess.Popen(
            [
                "powershell",
                "-NoProfile",
                "-ExecutionPolicy",
                "Bypass",
                "-File",
                FLASH_SCRIPT,
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except OSError:
        pass


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("output")
    parser.add_argument("--region", help="left,top,right,bottom")
    parser.add_argument("--timeout", type=float, default=8.0)
    args = parser.parse_args()

    region = None
    if args.region:
        left, top, right, bottom = (int(v) for v in args.region.split(","))
        region = (left, top, right, bottom)

    camera = dxcam.create(
        output_idx=0, output_color="RGB", processor_backend="numpy"
    )
    if camera is None:
        print("dxcam could not create a camera", file=sys.stderr)
        return 1

    deadline = time.time() + args.timeout
    frame = None
    while time.time() < deadline:
        frame = camera.grab(region=region)
        if frame is not None:
            break
        nudge_desktop()
        time.sleep(0.4)

    if frame is None:
        print("no frame captured (desktop unchanged?)", file=sys.stderr)
        return 1

    Image.fromarray(frame).save(args.output)
    height, width = frame.shape[0], frame.shape[1]
    print(f"saved {args.output} ({width}x{height})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
