"""Capture a window with PrintWindow(PW_RENDERFULLCONTENT).

Flutter on Windows paints through ANGLE into its child view window. Plain
PrintWindow misses that surface, but PW_RENDERFULLCONTENT (0x2) asks the window
to render its DirectComposition content, which captures it even when Desktop
Duplication has no fresh frame to hand out.
"""

import ctypes
import sys
from ctypes import wintypes

from PIL import Image

user32 = ctypes.windll.user32
gdi32 = ctypes.windll.gdi32

PW_RENDERFULLCONTENT = 0x00000002
SRCCOPY = 0x00CC0020
BI_RGB = 0


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [
        ("biSize", wintypes.DWORD),
        ("biWidth", wintypes.LONG),
        ("biHeight", wintypes.LONG),
        ("biPlanes", wintypes.WORD),
        ("biBitCount", wintypes.WORD),
        ("biCompression", wintypes.DWORD),
        ("biSizeImage", wintypes.DWORD),
        ("biXPelsPerMeter", wintypes.LONG),
        ("biYPelsPerMeter", wintypes.LONG),
        ("biClrUsed", wintypes.DWORD),
        ("biClrImportant", wintypes.DWORD),
    ]


class BITMAPINFO(ctypes.Structure):
    _fields_ = [("bmiHeader", BITMAPINFOHEADER), ("bmiColors", wintypes.DWORD * 3)]


def window_pid(hwnd):
    pid = wintypes.DWORD()
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return pid.value


def find_windows(target_pid):
    found = []

    @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    def callback(hwnd, _lparam):
        if window_pid(hwnd) == target_pid and user32.IsWindowVisible(hwnd):
            rect = wintypes.RECT()
            user32.GetWindowRect(hwnd, ctypes.byref(rect))
            width = rect.right - rect.left
            height = rect.bottom - rect.top
            if width > 0 and height > 0:
                name = ctypes.create_unicode_buffer(256)
                user32.GetClassNameW(hwnd, name, 256)
                found.append((hwnd, name.value, width, height))
        return True

    user32.EnumWindows(callback, 0)
    return found


def find_child_windows(parent_hwnd):
    found = []

    @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    def callback(hwnd, _lparam):
        rect = wintypes.RECT()
        user32.GetWindowRect(hwnd, ctypes.byref(rect))
        width = rect.right - rect.left
        height = rect.bottom - rect.top
        name = ctypes.create_unicode_buffer(256)
        user32.GetClassNameW(hwnd, name, 256)
        found.append((hwnd, name.value, width, height))
        return True

    user32.EnumChildWindows(parent_hwnd, callback, 0)
    return found


def capture(hwnd, width, height, output):
    window_dc = user32.GetWindowDC(hwnd)
    memory_dc = gdi32.CreateCompatibleDC(window_dc)
    bitmap = gdi32.CreateCompatibleBitmap(window_dc, width, height)
    gdi32.SelectObject(memory_dc, bitmap)

    ok = user32.PrintWindow(hwnd, memory_dc, PW_RENDERFULLCONTENT)

    info = BITMAPINFO()
    info.bmiHeader.biSize = ctypes.sizeof(BITMAPINFOHEADER)
    info.bmiHeader.biWidth = width
    info.bmiHeader.biHeight = -height  # top-down
    info.bmiHeader.biPlanes = 1
    info.bmiHeader.biBitCount = 32
    info.bmiHeader.biCompression = BI_RGB

    buffer = ctypes.create_string_buffer(width * height * 4)
    gdi32.GetDIBits(memory_dc, bitmap, 0, height, buffer, ctypes.byref(info), 0)
    image = Image.frombuffer("RGBA", (width, height), buffer, "raw", "BGRA", 0, 1)
    image.convert("RGB").save(output)

    gdi32.DeleteObject(bitmap)
    gdi32.DeleteDC(memory_dc)
    user32.ReleaseDC(hwnd, window_dc)
    return ok


def main():
    if len(sys.argv) < 2:
        raise SystemExit("usage: printwindow-capture.py <pid> <output> [class-filter]")
    pid = int(sys.argv[1])
    output = sys.argv[2]
    class_filter = sys.argv[3] if len(sys.argv) > 3 else None

    candidates = find_windows(pid)
    for hwnd, cls, width, height in candidates:
        print(f"  window 0x{hwnd:x} class={cls} {width}x{height}")

    target = [
        item
        for item in candidates
        if class_filter is None or class_filter.lower() in item[1].lower()
    ]
    if not target:
        raise SystemExit("no matching window")

    parent, parent_class, _width, _height = max(
        target, key=lambda item: item[2] * item[3]
    )

    children = find_child_windows(parent)
    for hwnd, cls, width, height in children:
        print(f"  child  0x{hwnd:x} class={cls} {width}x{height}")

    # The Flutter view lives in a child window; PrintWindow on the parent only
    # yields the classic frame, but the child can render its own content.
    if children:
        hwnd, cls, width, height = max(children, key=lambda item: item[2] * item[3])
    else:
        hwnd, cls, width, height = parent, parent_class, _width, _height

    ok = capture(hwnd, width, height, output)
    print(f"captured class={cls} {width}x{height} PrintWindow={ok} -> {output}")


if __name__ == "__main__":
    main()
