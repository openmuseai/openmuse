"""Make the OpenMuse window the visible, front window for capture and clicks.

Other applications park themselves above it (the desktop is fully covered by a
maximized Chrome window), and Desktop Duplication/WGC then only ever show the
covering window. This script records the covering window's rectangle, moves it
off-screen, and restores it afterwards with --restore.
"""

import argparse
import ctypes
import json
import os
import subprocess
import sys
from ctypes import wintypes

user32 = ctypes.windll.user32

SWP_NOSIZE = 0x0001
SWP_NOMOVE = 0x0002
SWP_NOZORDER = 0x0004
SWP_NOACTIVATE = 0x0010
SWP_SHOWWINDOW = 0x0040
HWND_TOPMOST = -1
HWND_NOTOPMOST = -2
SW_RESTORE = 9

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
STATE_FILE = os.path.join(ROOT, "tmp", "ui-verify", "parked-window.json")


def window_title(hwnd):
    length = user32.GetWindowTextLengthW(hwnd)
    buffer = ctypes.create_unicode_buffer(length + 1)
    user32.GetWindowTextW(hwnd, buffer, length + 1)
    return buffer.value


def window_pid(hwnd):
    pid = wintypes.DWORD()
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return pid.value


def window_rect(hwnd):
    rect = wintypes.RECT()
    if not user32.GetWindowRect(hwnd, ctypes.byref(rect)):
        return None
    return rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top


def openmuse_hwnd():
    pid = None
    for name in ("OpenMuse.exe", "OpenMuse"):
        result = subprocess.run(
            ["tasklist", "/FI", f"IMAGENAME eq {name}", "/FO", "CSV", "/NH"],
            capture_output=True,
            text=True,
        )
        for line in result.stdout.splitlines():
            parts = [part.strip('"') for part in line.split('","')]
            if len(parts) >= 2 and parts[0].lower().startswith("openmuse"):
                pid = int(parts[1])
                break
        if pid:
            break
    if pid is None:
        raise SystemExit("OpenMuse is not running")

    found = []

    @ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM)
    def callback(hwnd, _lparam):
        if window_pid(hwnd) == pid and user32.IsWindowVisible(hwnd):
            rect = window_rect(hwnd)
            if rect and rect[2] > 400 and rect[3] > 300:
                found.append((hwnd, rect, window_title(hwnd)))
        return True

    user32.EnumWindows(callback, 0)
    if not found:
        raise SystemExit("no visible OpenMuse window")
    hwnd, rect, title = max(found, key=lambda item: item[1][2] * item[1][3])
    return pid, hwnd, rect, title


def top_windows(exclude_pid):
    windows = []

    @ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM)
    def callback(hwnd, _lparam):
        if user32.IsWindowVisible(hwnd) and not user32.IsIconic(hwnd):
            pid = window_pid(hwnd)
            if pid != exclude_pid:
                rect = window_rect(hwnd)
                if rect and rect[2] > 200 and rect[3] > 200:
                    windows.append((hwnd, pid, rect, window_title(hwnd)))
        return True

    user32.EnumWindows(callback, 0)
    return windows


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--restore", action="store_true")
    args = parser.parse_args()

    pid, hwnd, rect, title = openmuse_hwnd()

    if args.restore:
        if os.path.exists(STATE_FILE):
            with open(STATE_FILE, encoding="utf-8") as handle:
                saved = json.load(handle)
            user32.SetWindowPos(
                wintypes.HWND(saved["hwnd"]),
                None,
                saved["left"],
                saved["top"],
                saved["width"],
                saved["height"],
                SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW,
            )
            user32.ShowWindow(wintypes.HWND(saved["hwnd"]), SW_RESTORE)
            print(f"restored 0x{saved['hwnd']:x} '{saved['title']}' to {saved['left']},{saved['top']}")
        user32.SetWindowPos(wintypes.HWND(hwnd), wintypes.HWND(HWND_NOTOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE)
        print("OpenMuse no longer topmost")
        return 0

    covering = [item for item in top_windows(pid) if item[2][2] >= rect[2] * 0.6]
    parked = []
    for other, other_pid, other_rect, other_title in covering:
        parked.append(
            {
                "hwnd": other,
                "pid": other_pid,
                "left": other_rect[0],
                "top": other_rect[1],
                "width": other_rect[2],
                "height": other_rect[3],
                "title": other_title,
            }
        )
        user32.SetWindowPos(wintypes.HWND(other), None, -4000, 0, 0, 0, SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE)
        print(f"parked 0x{other:x} pid={other_pid} '{other_title}' was {other_rect[0]},{other_rect[1]} {other_rect[2]}x{other_rect[3]}")

    os.makedirs(os.path.dirname(STATE_FILE), exist_ok=True)
    with open(STATE_FILE, "w", encoding="utf-8") as handle:
        json.dump(parked, handle, ensure_ascii=False, indent=2)

    user32.ShowWindow(wintypes.HWND(hwnd), SW_RESTORE)
    user32.SetWindowPos(
        wintypes.HWND(hwnd),
        wintypes.HWND(HWND_TOPMOST),
        0,
        0,
        0,
        0,
        SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW,
    )
    user32.SetForegroundWindow(wintypes.HWND(hwnd))
    print(f"OpenMuse hwnd=0x{hwnd:x} pid={pid} '{title}' rect={rect} raised topmost")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
