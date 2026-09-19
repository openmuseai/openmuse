# Capture the OpenMuse window while it is NOT the foreground window: the earlier
# dialog screenshot showed the app's own chrome (workspace label, settings) behind
# the WinSparkle prompt, so a background composited window captures correctly.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class W7 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
}
'@

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$out = Join-Path $repoRoot 'tmp\ui-verify'
$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Write-Output "OpenMuse not running"; exit 1 }

function Find-Window([uint32]$targetPid, [string]$className) {
    $script:found = [IntPtr]::Zero
    $cb = [W7+EnumWindowsProc]{
        param($hwnd, $lparam)
        $p = [uint32]0
        [void][W7]::GetWindowThreadProcessId($hwnd, [ref]$p)
        if ($p -eq $targetPid) {
            $c = New-Object System.Text.StringBuilder 256
            [void][W7]::GetClassNameW($hwnd, $c, 256)
            if ($c.ToString() -eq $className) { $script:found = $hwnd }
        }
        return $true
    }
    [void][W7]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:found
}

$main = Find-Window ([uint32]$proc.Id) 'FLUTTER_RUNNER_WIN32_WINDOW'
if ($main -eq [IntPtr]::Zero) { Write-Output "main window not found"; exit 1 }
[void][W7]::ShowWindow($main, 9)
[void][W7]::SetWindowPos($main, [IntPtr]::Zero, 0, 0, 1280, 800, 0x0040)
Start-Sleep -Seconds 2

Write-Output "==> raising a helper window next to it so OpenMuse goes to the background"
$helper = Start-Process notepad -PassThru
Start-Sleep -Seconds 3
$helper.Refresh()
$hh = $helper.MainWindowHandle
if ($hh -ne [IntPtr]::Zero) {
    [void][W7]::SetWindowPos($hh, [IntPtr]::Zero, 1350, 150, 520, 320, 0x0040)
    [void][W7]::SetForegroundWindow($hh)
}
Start-Sleep -Seconds 3

$r = New-Object RECT
[void][W7]::GetWindowRect($main, [ref]$r)
$w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
Write-Output "capturing $w x $h at $($r.Left),$($r.Top)"
$bmp = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
$f1 = Join-Path $out 'background-capture.png'
$bmp.Save($f1, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()
Write-Output "saved $f1"

$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
Add-Type -AssemblyName System.Windows.Forms
$full = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
$fg = [System.Drawing.Graphics]::FromImage($full)
$fg.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
$f2 = Join-Path $out 'background-fullscreen.png'
$full.Save($f2, [System.Drawing.Imaging.ImageFormat]::Png)
$fg.Dispose(); $full.Dispose()
Write-Output "saved $f2"

if ($helper -and -not $helper.HasExited) { $helper | Stop-Process -Force; Write-Output "helper closed" }
