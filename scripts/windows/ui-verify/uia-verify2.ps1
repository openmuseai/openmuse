# ASCII-only rework of uia-verify.ps1: the harness shell decodes non-ASCII script
# literals with the ANSI code page, so every string here is ASCII and the UIA dump
# is written to a UTF-8 file to be read with the file tools.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class W5 {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder text, int max);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool RedrawWindow(IntPtr hWnd, IntPtr updateRect, IntPtr updateRgn, uint flags);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();
}
'@

$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$out = Join-Path $repoRoot 'tmp\ui-verify'
$report = Join-Path $out 'uia-report.txt'
$lines = New-Object System.Collections.ArrayList
function Say([string]$text) { Write-Output $text; $null = $lines.Add($text) }

$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Say "OpenMuse not running"; $lines | Out-File $report -Encoding utf8; exit 1 }
Say "pid=$($proc.Id)"

$wins = New-Object System.Collections.ArrayList
$cb = [W5+EnumWindowsProc]{
    param($hwnd, $lparam)
    $p = [uint32]0
    [void][W5]::GetWindowThreadProcessId($hwnd, [ref]$p)
    if ($p -eq [uint32]$proc.Id) {
        $t = New-Object System.Text.StringBuilder 256
        [void][W5]::GetWindowTextW($hwnd, $t, 256)
        $c = New-Object System.Text.StringBuilder 256
        [void][W5]::GetClassNameW($hwnd, $c, 256)
        $r = New-Object RECT
        [void][W5]::GetWindowRect($hwnd, [ref]$r)
        $null = $wins.Add([pscustomobject]@{
            hwnd = $hwnd; title = $t.ToString(); class = $c.ToString()
            left = $r.Left; top = $r.Top; w = $r.Right - $r.Left; h = $r.Bottom - $r.Top
        })
    }
    return $true
}
[void][W5]::EnumWindows($cb, [IntPtr]::Zero)
foreach ($w in ($wins | Where-Object { $_.w -gt 100 })) {
    Say ("win hwnd={0} class={1} titleLen={2} {3}x{4} at {5},{6}" -f $w.hwnd, $w.class, $w.title.Length, $w.w, $w.h, $w.left, $w.top)
    if ($w.title.Length -gt 0) { Say ("    title=" + $w.title) }
}

$main = $wins | Where-Object { $_.class -eq 'FLUTTER_RUNNER_WIN32_WINDOW' } | Select-Object -First 1
$dialog = $wins | Where-Object { $_.class -eq '#32770' } | Select-Object -First 1

try {
    $uia = New-Object -ComObject UIAutomationClient.CUIAutomation
    Say "UIA available"

    if ($dialog) {
        $de = $uia.ElementFromHandle([IntPtr]$dialog.hwnd)
        $cond = $uia.CreateTrueCondition()
        $kids = $de.FindAll(4, $cond)
        Say "dialog descendants: $($kids.Length)"
        $buttons = @()
        for ($i = 0; $i -lt $kids.Length; $i++) {
            $k = $kids.GetElement($i)
            $ct = $k.CurrentControlType
            $r = $k.CurrentBoundingRectangle
            Say ("  dlg[{0}] type={1} nameLen={2} rect={3},{4} {5}x{6}" -f $i, $ct, $k.CurrentName.Length, [int]$r.Left, [int]$r.Top, [int]$r.Width, [int]$r.Height)
            if ($k.CurrentName.Length -gt 0) { Say ("        name=" + $k.CurrentName) }
            if ($ct -eq 50000) { $buttons += , @{ el = $k; left = [int]$r.Left } }
        }
        if ($buttons.Count -gt 0) {
            $pick = ($buttons | Sort-Object { $_.left } | Select-Object -Last 1).el
            Say "invoking rightmost button (nameLen=$($pick.CurrentName.Length))"
            try { $pick.GetCurrentPattern(10000).Invoke(); Say "invoke ok" }
            catch { Say "invoke failed: $($_.Exception.Message)" }
            Start-Sleep -Seconds 2
        }
    }

    if ($main) {
        $me = $uia.ElementFromHandle([IntPtr]$main.hwnd)
        $cond = $uia.CreateTrueCondition()
        $nodes = $me.FindAll(4, $cond)
        Say "main window UIA descendants: $($nodes.Length)"
        $shown = 0
        for ($i = 0; $i -lt $nodes.Length -and $shown -lt 60; $i++) {
            $n = $nodes.GetElement($i)
            if ($n.CurrentName.Length -eq 0) { continue }
            $shown++
            $r = $n.CurrentBoundingRectangle
            Say ("  ui[{0}] type={1} name={2} rect={3},{4} {5}x{6} offscreen={7}" -f $i, $n.CurrentControlType, $n.CurrentName, [int]$r.Left, [int]$r.Top, [int]$r.Width, [int]$r.Height, $n.CurrentIsOffscreen)
        }
    }
} catch {
    Say "UIA failed: $($_.Exception.Message)"
}

if ($main) {
    Say "forcing repaint and re-capturing main window"
    [void][W5]::SetForegroundWindow($main.hwnd)
    [void][W5]::RedrawWindow($main.hwnd, [IntPtr]::Zero, [IntPtr]::Zero, 0x0001 -bor 0x0100 -bor 0x0080 -bor 0x0400)
    Start-Sleep -Milliseconds 500
    [void][W5]::DwmFlush()
    Start-Sleep -Milliseconds 800
    $r = New-Object RECT
    [void][W5]::GetWindowRect($main.hwnd, [ref]$r)
    $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
    $file = Join-Path $out 'main-window-flushed.png'
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Say ("saved {0} ({1}x{2} at {3},{4})" -f $file, $w, $h, $r.Left, $r.Top)
}

$lines | Out-File $report -Encoding utf8
Write-Output "report: $report"
