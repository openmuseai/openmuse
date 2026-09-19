# Defocus the app by clicking empty taskbar space, capture its window region while
# it is a background (fully composited) window, and quantify what is painted in
# each region so an empty shell can be told apart from a capture artifact.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class W8 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, IntPtr extra);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
}
'@

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$out = Join-Path $repoRoot 'tmp\ui-verify'
$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Write-Output "OpenMuse not running"; exit 1 }

$script:main = [IntPtr]::Zero
$cb = [W8+EnumWindowsProc]{
    param($hwnd, $lparam)
    $p = [uint32]0
    [void][W8]::GetWindowThreadProcessId($hwnd, [ref]$p)
    if ($p -eq [uint32]$proc.Id) {
        $c = New-Object System.Text.StringBuilder 256
        [void][W8]::GetClassNameW($hwnd, $c, 256)
        if ($c.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW') { $script:main = $hwnd }
    }
    return $true
}
[void][W8]::EnumWindows($cb, [IntPtr]::Zero)
$main = $script:main
if ($main -eq [IntPtr]::Zero) { Write-Output "main window not found"; exit 1 }

[void][W8]::ShowWindow($main, 9)
[void][W8]::SetWindowPos($main, [IntPtr]::Zero, 0, 0, 1280, 800, 0x0040)
Start-Sleep -Seconds 2

$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
Write-Output "screen: $($screen.Width)x$($screen.Height)"

Write-Output "==> clicking empty taskbar space to drop foreground"
[void][W8]::SetCursorPos([int]($screen.Width / 2), $screen.Height - 8)
Start-Sleep -Milliseconds 400
[W8]::mouse_event(0x0002, 0, 0, 0, [IntPtr]::Zero)
Start-Sleep -Milliseconds 120
[W8]::mouse_event(0x0004, 0, 0, 0, [IntPtr]::Zero)
Start-Sleep -Seconds 3

$fg = [W8]::GetForegroundWindow()
if ($fg -eq $main) { Write-Output "still foreground (capture may stay lossy)" } else { Write-Output "app is now a background window" }

$r = New-Object RECT
[void][W8]::GetWindowRect($main, [ref]$r)
$w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
Write-Output "capturing $w x $h at $($r.Left),$($r.Top)"
$bmp = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
Start-Sleep -Seconds 3
$g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
$file = Join-Path $out 'defocused-capture.png'
$bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
Write-Output "saved $file"

# region analysis on the capture
$img = [System.Drawing.Image]::FromFile($file)
$bm = New-Object System.Drawing.Bitmap $img
$regions = @(
    @{ name = 'topbar';  x0 = 5;   y0 = 5;   x1 = 1270; y1 = 135 },
    @{ name = 'sidebar'; x0 = 5;   y0 = 150; x1 = 200;  y1 = 750 },
    @{ name = 'content'; x0 = 225; y0 = 150; x1 = 1260; y1 = 750 },
    @{ name = 'bottombar'; x0 = 5; y0 = 760; x1 = 1270; y1 = 795 }
)
foreach ($rg in $regions) {
    $counts = @{}
    $total = 0
    for ($x = $rg.x0; $x -lt $rg.x1; $x += 2) {
        for ($y = $rg.y0; $y -lt $rg.y1; $y += 2) {
            $c = $bm.GetPixel($x, $y)
            $key = '{0:X2}{1:X2}{2:X2}' -f $c.R, $c.G, $c.B
            if ($counts.ContainsKey($key)) { $counts[$key]++ } else { $counts[$key] = 1 }
            $total++
        }
    }
    $top = $counts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5
    $distinct = $counts.Count
    Write-Output ("region {0,-9} sampled={1,-6} distinctColors={2,-5} top: {3}" -f $rg.name, $total, $distinct, (($top | ForEach-Object { "$($_.Key)x$($_.Value)" }) -join ' '))
}
$bm.Dispose(); $img.Dispose()
