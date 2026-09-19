"""Click at absolute screen coordinates (LEFTDOWN/LEFTUP via mouse_event)."""
import ctypes
import sys
import time

user32 = ctypes.windll.user32

if len(sys.argv) < 3:
    raise SystemExit("usage: click_at.py X Y [count]")

x = int(sys.argv[1])
y = int(sys.argv[2])
count = int(sys.argv[3]) if len(sys.argv) > 3 else 1

user32.SetCursorPos(x, y)
time.sleep(0.3)

for _ in range(count):
    user32.mouse_event(0x0002, 0, 0, 0, 0)
    time.sleep(0.06)
    user32.mouse_event(0x0004, 0, 0, 0, 0)
    time.sleep(0.3)

print(f"clicked {x},{y} x{count}")
