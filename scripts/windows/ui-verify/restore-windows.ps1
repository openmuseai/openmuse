# Restore windows that the capture helper parked off-screen (x = -4000).
#
# focus-app.py saved the original rectangles, but a second run overwrote that
# state file, so this script puts each parked window back to a sensible place:
# the DSH desktop window and browsers are maximized again, everything else is
# cascaded on the primary monitor.
$ErrorActionPreference = 'Continue'

Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct R10 { public int Left; public int Top; public int Right; public int Bottom; }
public class Rst10 {
    public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out R10 r);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
'@

$SWP_NOZORDER = 0x0004
$SWP_NOACTIVATE = 0x0010
$SWP_SHOWWINDOW = 0x0040
$SWP_FRAMECHANGED = 0x0020
$SW_MAXIMIZE = 3
$SW_RESTORE = 9

$parked = New-Object System.Collections.ArrayList
$cb = [Rst10+EnumProc]{
    param($h, $l)
    if (-not [Rst10]::IsWindowVisible($h)) { return $true }
    $r = New-Object R10
    [void][Rst10]::GetWindowRect($h, [ref]$r)
    if ($r.Left -gt -3000) { return $true }
    $w = $r.Right - $r.Left
    $ht = $r.Bottom - $r.Top
    if ($w -lt 400 -or $ht -lt 300) { return $true }
    $t = New-Object System.Text.StringBuilder 256; [void][Rst10]::GetWindowTextW($h, $t, 256)
    $c = New-Object System.Text.StringBuilder 256; [void][Rst10]::GetClassNameW($h, $c, 256)
    $p = [uint32]0; [void][Rst10]::GetWindowThreadProcessId($h, [ref]$p)
    $null = $parked.Add([pscustomobject]@{ hwnd = $h; pid = $p; proc = (Get-Process -Id $p -ErrorAction SilentlyContinue).ProcessName; class = $c.ToString(); title = $t.ToString(); w = $w; h = $ht })
    return $true
}
[void][Rst10]::EnumWindows($cb, [IntPtr]::Zero)

Write-Output "parked windows found: $($parked.Count)"

$cascadeX = 40
$cascadeY = 40
foreach ($item in $parked) {
    $isBrowser = $item.class -eq 'Chrome_WidgetWin_1' -or $item.proc -eq 'chrome' -or $item.proc -eq 'DSH Desktop' -or $item.proc -eq 'msedge'
    if ($isBrowser) {
        [void][Rst10]::ShowWindow($item.hwnd, $SW_RESTORE)
        [void][Rst10]::ShowWindow($item.hwnd, $SW_MAXIMIZE)
        Write-Output "  maximized 0x$('{0:x}' -f $item.hwnd) $($item.proc) '$($item.title)'"
    } else {
        $cx = [Math]::Min($item.w, 1400)
        $cy = [Math]::Min($item.h, 900)
        [void][Rst10]::SetWindowPos($item.hwnd, [IntPtr]::Zero, $cascadeX, $cascadeY, $cx, $cy, $SWP_NOZORDER -bor $SWP_NOACTIVATE -bor $SWP_SHOWWINDOW -bor $SWP_FRAMECHANGED)
        [void][Rst10]::ShowWindow($item.hwnd, $SW_RESTORE)
        Write-Output "  placed 0x$('{0:x}' -f $item.hwnd) $($item.proc) '$($item.title)' at $cascadeX,$cascadeY ${cx}x${cy}"
        $cascadeX += 40
        $cascadeY += 40
        if ($cascadeX -gt 400) { $cascadeX = 40; $cascadeY = 40 }
    }
}

# Put the agent desktop window back in front so the user sees the session again.
$dsh = $parked | Where-Object { $_.proc -eq 'DSH Desktop' } | Select-Object -First 1
if ($dsh) {
    [void][Rst10]::SetForegroundWindow($dsh.hwnd)
    Write-Output "brought DSH Desktop to front"
}
