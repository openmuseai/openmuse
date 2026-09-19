# Put the OpenMuse window above the other windows (and optionally back to normal).
#
# The DSH desktop window re-raises itself while the agent is working, which hid
# the OpenMuse window from screen capture and made synthetic clicks land on the
# wrong window. Setting HWND_TOPMOST keeps it visible until it is cleared.
param(
    [ValidateSet('on', 'off')]
    [string]$State = 'on'
)

$ErrorActionPreference = 'Stop'

Add-Type @'
using System;
using System.Runtime.InteropServices;
public class Top6 {
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
}
'@

$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Write-Output 'OpenMuse not running'; exit 1 }
$hwnd = $proc.MainWindowHandle
if ($hwnd -eq [IntPtr]::Zero) { Write-Output 'OpenMuse has no main window'; exit 1 }

$SWP_NOSIZE = 0x0001
$SWP_NOMOVE = 0x0002
$SWP_NOACTIVATE = 0x0010
$SWP_SHOWWINDOW = 0x0040
$HWND_TOPMOST = [IntPtr](-1)
$HWND_NOTOPMOST = [IntPtr](-2)

if ($State -eq 'on') {
    # SWP_NOACTIVATE keeps whatever the user is typing into focused; the window
    # only needs to be visible and clickable.
    [void][Top6]::SetWindowPos($hwnd, $HWND_TOPMOST, 0, 0, 0, 0, $SWP_NOMOVE -bor $SWP_NOSIZE -bor $SWP_SHOWWINDOW)
} else {
    [void][Top6]::SetWindowPos($hwnd, $HWND_NOTOPMOST, 0, 0, 0, 0, $SWP_NOMOVE -bor $SWP_NOSIZE -bor $SWP_NOACTIVATE)
}

$fg = [Top6]::GetForegroundWindow()
$fgPid = [uint32]0
[void][Top6]::GetWindowThreadProcessId($fg, [ref]$fgPid)
Write-Output "topmost=$State hwnd=$hwnd foregroundPid=$fgPid openmusePid=$($proc.Id) foregroundIsOpenMuse=$($fgPid -eq $proc.Id)"
