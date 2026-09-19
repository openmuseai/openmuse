# Move and resize the OpenMuse window to a known geometry, then capture it both
# ways, so the earlier odd framing can be attributed either to the window itself
# or to the capture path.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class W6 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
}
'@

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$out = Join-Path $repoRoot 'tmp\ui-verify'
$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Write-Output "not running"; exit 1 }

$main = [IntPtr]::Zero
$cb = [W6+EnumWindowsProc]{
    param($hwnd, $lparam)
    $p = [uint32]0
    [void][W6]::GetWindowThreadProcessId($hwnd, [ref]$p)
    if ($p -eq [uint32]$proc.Id) {
        $c = New-Object System.Text.StringBuilder 256
        [void][W6]::GetClassNameW($hwnd, $c, 256)
        if ($c.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW') { $script:main = $hwnd }
    }
    return $true
}
[void][W6]::EnumWindows($cb, [IntPtr]::Zero)
if ($main -eq [IntPtr]::Zero) { Write-Output "main window not found"; exit 1 }

[void][W6]::ShowWindow($main, 9)
[void][W6]::SetWindowPos($main, [IntPtr]::Zero, 0, 0, 1280, 800, 0x0040)   # SWP_SHOWWINDOW
Start-Sleep -Seconds 4
[void][W6]::SetForegroundWindow($main)
Start-Sleep -Seconds 2

$r = New-Object RECT
[void][W6]::GetWindowRect($main, [ref]$r)
$w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
Write-Output "window now $w x $h at $($r.Left),$($r.Top)"

$bmp = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
$f1 = Join-Path $out 'moved-copyfromscreen.png'
$bmp.Save($f1, [System.Drawing.Imaging.ImageFormat]::Png)
$g.Dispose(); $bmp.Dispose()
Write-Output "saved $f1"

$bmp2 = New-Object System.Drawing.Bitmap $w, $h
$g2 = [System.Drawing.Graphics]::FromImage($bmp2)
$hdc = $g2.GetHdc()
[void][W6]::PrintWindow($main, $hdc, 2)
$g2.ReleaseHdc($hdc)
$f2 = Join-Path $out 'moved-printwindow.png'
$bmp2.Save($f2, [System.Drawing.Imaging.ImageFormat]::Png)
$g2.Dispose(); $bmp2.Dispose()
Write-Output "saved $f2"

# a few pixels sampled across the window, to describe the real content areas
$img = [System.Drawing.Image]::FromFile($f1)
$b = New-Object System.Drawing.Bitmap $img
foreach ($pt in @(@(5, 5), @(20, 400), @(60, 400), @(200, 60), @(700, 400), @(1270, 700), @(700, 790))) {
    $c = $b.GetPixel($pt[0], $pt[1])
    Write-Output ("  pixel {0},{1} = #{2:X2}{3:X2}{4:X2}" -f $pt[0], $pt[1], $c.R, $c.G, $c.B)
}
$b.Dispose(); $img.Dispose()
