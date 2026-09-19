# Dismiss the WinSparkle first-run "check for updates?" prompt and capture the
# real OpenMuse main window.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class W3 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, IntPtr extra);
    [DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
}
'@

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$out = Join-Path $repoRoot 'tmp\ui-verify'
$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Write-Output "OpenMuse not running"; exit 1 }
Write-Output "pid=$($proc.Id)"

function Get-AppWindows([uint32]$targetPid) {
    $list = New-Object System.Collections.ArrayList
    $cb = [W3+EnumWindowsProc]{
        param($hwnd, $lparam)
        $p = [uint32]0
        [void][W3]::GetWindowThreadProcessId($hwnd, [ref]$p)
        if ($p -eq $targetPid) {
            $t = New-Object System.Text.StringBuilder 256
            [void][W3]::GetWindowTextW($hwnd, $t, 256)
            $c = New-Object System.Text.StringBuilder 256
            [void][W3]::GetClassNameW($hwnd, $c, 256)
            $r = New-Object RECT
            [void][W3]::GetWindowRect($hwnd, [ref]$r)
            $null = $list.Add([pscustomobject]@{
                hwnd = $hwnd; title = $t.ToString(); class = $c.ToString()
                left = $r.Left; top = $r.Top; w = $r.Right - $r.Left; h = $r.Bottom - $r.Top
            })
        }
        return $true
    }
    [void][W3]::EnumWindows($cb, [IntPtr]::Zero)
    return $list
}

$wins = Get-AppWindows ([uint32]$proc.Id)
Write-Output "==> windows before"
$wins | Where-Object { $_.w -gt 0 } | ForEach-Object { "  hwnd=$($_.hwnd) class=$($_.class) '$($_.title)' $($_.w)x$($_.h) at $($_.left),$($_.top)" }

$dialog = $wins | Where-Object { $_.title -like '*更新*' } | Select-Object -First 1
if ($dialog) {
    Write-Output "==> dismissing '$($dialog.title)' by clicking its right-hand button"
    [void][W3]::ShowWindow($dialog.hwnd, 9)
    [void][W3]::SetForegroundWindow($dialog.hwnd)
    Start-Sleep -Milliseconds 700
    $x = $dialog.left + [int]($dialog.w * 0.868)
    $y = $dialog.top + [int]($dialog.h * 0.813)
    Write-Output "  click at $x,$y"
    [void][W3]::SetCursorPos($x, $y)
    Start-Sleep -Milliseconds 300
    [W3]::mouse_event(0x0002, 0, 0, 0, [IntPtr]::Zero)   # LEFTDOWN
    Start-Sleep -Milliseconds 120
    [W3]::mouse_event(0x0004, 0, 0, 0, [IntPtr]::Zero)   # LEFTUP
    Start-Sleep -Seconds 2
}

$wins = Get-AppWindows ([uint32]$proc.Id)
if ($wins | Where-Object { $_.title -like '*更新*' }) {
    Write-Output "==> prompt still open, sending WM_CLOSE"
    ($wins | Where-Object { $_.title -like '*更新*' } | Select-Object -First 1) |
        ForEach-Object { [void][W3]::SendMessageW($_.hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) }
    Start-Sleep -Seconds 2
}

$wins = Get-AppWindows ([uint32]$proc.Id)
Write-Output "==> windows after"
$wins | Where-Object { $_.w -gt 0 } | ForEach-Object { "  hwnd=$($_.hwnd) class=$($_.class) '$($_.title)' $($_.w)x$($_.h) at $($_.left),$($_.top)" }

$main = $wins | Where-Object { $_.class -eq 'FLUTTER_RUNNER_WIN32_WINDOW' } | Select-Object -First 1
if ($main) {
    Write-Output "==> capturing main window"
    [void][W3]::ShowWindow($main.hwnd, 9)
    [void][W3]::SetForegroundWindow($main.hwnd)
    Start-Sleep -Seconds 3
    $bmp = New-Object System.Drawing.Bitmap $main.w, $main.h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($main.left, $main.top, 0, 0, $bmp.Size)
    $file = Join-Path $out 'main-window.png'
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Write-Output "  saved $file"
} else {
    Write-Output "no FLUTTER_RUNNER_WIN32_WINDOW found"
}
