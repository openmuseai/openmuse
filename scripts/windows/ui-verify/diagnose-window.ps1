# Diagnose the OpenMuse window: enumerate top-level windows, re-capture with
# PrintWindow (works for GPU-composited Flutter surfaces), and zoom the left edge
# of the earlier capture so any rendered text can be read.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class Win32 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hWnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
'@

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$out = Join-Path $repoRoot 'tmp\ui-verify'

Write-Output "==> OpenMuse processes"
$procs = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue
foreach ($p in $procs) {
    $p.Refresh()
    "pid=$($p.Id) responding=$($p.Responding) cpu=$([math]::Round($p.TotalProcessorTime.TotalSeconds,1))s ws=$([int]($p.WorkingSet64/1MB))MB hwnd=$($p.MainWindowHandle) title='$($p.MainWindowTitle)'"
}

Write-Output ""
Write-Output "==> top-level windows of those processes (and children)"
$targets = @{}
foreach ($p in $procs) { $targets[[uint32]$p.Id] = $true }
$rows = New-Object System.Collections.ArrayList
$cb = [Win32+EnumWindowsProc]{
    param($hwnd, $lparam)
    $pid2 = [uint32]0
    [void][Win32]::GetWindowThreadProcessId($hwnd, [ref]$pid2)
    if ($targets.ContainsKey($pid2)) {
        $t = New-Object System.Text.StringBuilder 256
        [void][Win32]::GetWindowTextW($hwnd, $t, 256)
        $c = New-Object System.Text.StringBuilder 256
        [void][Win32]::GetClassNameW($hwnd, $c, 256)
        $wr = New-Object RECT
        [void][Win32]::GetWindowRect($hwnd, [ref]$wr)
        $null = $rows.Add([pscustomobject]@{
            hwnd = $hwnd; pid = $pid2; visible = [Win32]::IsWindowVisible($hwnd)
            class = $c.ToString(); title = $t.ToString()
            rect = "$($wr.Left),$($wr.Top) $($wr.Right - $wr.Left)x$($wr.Bottom - $wr.Top)"
        })
    }
    return $true
}
[void][Win32]::EnumWindows($cb, [IntPtr]::Zero)
$rows | Format-Table -AutoSize | Out-String -Width 200

Write-Output "==> PrintWindow capture"
foreach ($row in $rows) {
    if (-not $row.visible) { continue }
    $w = 0; $h = 0
    $r = New-Object RECT
    if (-not [Win32]::GetWindowRect($row.hwnd, [ref]$r)) { continue }
    $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
    if ($w -lt 200 -or $h -lt 200) { continue }
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $hdc = $g.GetHdc()
    $ok = [Win32]::PrintWindow($row.hwnd, $hdc, 2)   # PW_RENDERFULLCONTENT
    $g.ReleaseHdc($hdc)
    $file = Join-Path $out ("printwindow-{0}.png" -f $row.hwnd)
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Write-Output "  hwnd=$($row.hwnd) class='$($row.class)' ${w}x${h} ok=$ok -> $file"
}

Write-Output "==> zoom left edge of the earlier window capture"
$src = Join-Path $out 'openmuse-window.png'
if (Test-Path $src) {
    $img = [System.Drawing.Image]::FromFile($src)
    $crop = New-Object System.Drawing.Rectangle 0, 130, 60, 730
    $part = New-Object System.Drawing.Bitmap 60, 730
    $pg = [System.Drawing.Graphics]::FromImage($part)
    $pg.DrawImage($img, (New-Object System.Drawing.Rectangle 0, 0, 60, 730), $crop, [System.Drawing.GraphicsUnit]::Pixel)
    $pg.Dispose()
    $big = New-Object System.Drawing.Bitmap 480, 2920
    $bg = [System.Drawing.Graphics]::FromImage($big)
    $bg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
    $bg.DrawImage($part, 0, 0, 480, 2920)
    $bg.Dispose()
    $file = Join-Path $out 'left-edge-zoom.png'
    $big.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $img.Dispose(); $part.Dispose(); $big.Dispose()
    Write-Output "  saved $file"
}

Write-Output ""
Write-Output "==> dsh sidecar log tail"
$log = Join-Path $env:APPDATA 'OpenMuse\dsh-sidecar.log'
if (Test-Path $log) {
    "  mtime: $((Get-Item $log).LastWriteTime)  size: $([int]((Get-Item $log).Length/1KB))KB"
    Get-Content $log -Tail 25 | ForEach-Object { "  $_" }
} else { Write-Output "  no sidecar log" }
