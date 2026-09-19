"""Screen/window capture through Windows.Graphics.Capture (WGC).

The DXGI Desktop Duplication path used earlier stopped yielding frames on this
machine (AcquireNextFrame times out even after a forced composition change),
while WGC always delivers an initial frame and then updates, so it is the
reliable way to see what the application paints.
"""

import argparse
import ctypes
import sys
import threading
import time

from PIL import Image
from windows_capture import WindowsCapture, Frame, InternalCaptureControl


def find_window(title_substring: str) -> int:
    user32 = ctypes.windll.user32
    found = []

    @ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
    def callback(hwnd, _lparam):
        length = user32.GetWindowTextLengthW(hwnd)
        if length:
            buffer = ctypes.create_unicode_buffer(length + 1)
            user32.GetWindowTextW(hwnd, buffer, length + 1)
            if title_substring.lower() in buffer.value.lower():
                found.append((hwnd, buffer.value))
        return True

    user32.EnumWindows(callback, None)
    if not found:
        raise SystemExit(f"no window matching {title_substring!r}")
    return found[0][0]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("output")
    parser.add_argument("--window", help="window title substring")
    parser.add_argument("--hwnd", type=int, help="window handle")
    parser.add_argument("--monitor", type=int, default=1)
    parser.add_argument("--region", help="left,top,right,bottom crop")
    parser.add_argument("--timeout", type=float, default=15.0)
    parser.add_argument("--delay", type=float, default=0.0, help="wait before grab")
    args = parser.parse_args()

    hwnd = args.hwnd or (find_window(args.window) if args.window else None)

    if hwnd:
        capture = WindowsCapture(
            cursor_capture=False,
            draw_border=False,
            window_hwnd=hwnd,
        )
    else:
        capture = WindowsCapture(
            cursor_capture=False,
            draw_border=False,
            monitor_index=args.monitor,
        )

    if args.delay:
        time.sleep(args.delay)

    saved = threading.Event()
    errors = []

    @capture.event
    def on_frame_arrived(frame: Frame, capture_control: InternalCaptureControl):
        try:
            # frame_buffer is BGRA; cv2.imwrite via save_as_image handles it.
            frame.save_as_image(args.output)
            if args.region:
                left, top, right, bottom = (int(v) for v in args.region.split(","))
                with Image.open(args.output) as image:
                    image.convert("RGB").crop((left, top, right, bottom)).save(
                        args.output
                    )
            with Image.open(args.output) as image:
                size = image.size
            print(f"saved {args.output} ({size[0]}x{size[1]})")
        except Exception as error:  # noqa: BLE001 - report and stop
            errors.append(error)
            print(f"capture failed: {error}", file=sys.stderr)
        finally:
            saved.set()
            capture_control.stop()

    @capture.event
    def on_closed():
        saved.set()

    worker = threading.Thread(target=capture.start, daemon=True)
    worker.start()

    if not saved.wait(args.timeout):
        print("no frame arrived", file=sys.stderr)
        return 1
    worker.join(timeout=3)
    return 0 if not errors else 1


if __name__ == "__main__":
    raise SystemExit(main())
