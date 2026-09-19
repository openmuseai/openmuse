# Verify the rendered UI without relying on screen pixels:
#  - force the Flutter window to repaint and flush DWM, then capture again
#  - dump the window's UI Automation tree (Flutter publishes semantics to UIA),
#    which proves which widgets/labels are actually on screen
#  - dismiss the WinSparkle prompt through UIA if it is still up
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class W4 {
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
$proc = Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $proc) { Write-Output "OpenMuse not running"; exit 1 }

$wins = New-Object System.Collections.ArrayList
$cb = [W4+EnumWindowsProc]{
    param($hwnd, $lparam)
    $p = [uint32]0
    [void][W4]::GetWindowThreadProcessId($hwnd, [ref]$p)
    if ($p -eq [uint32]$proc.Id) {
        $t = New-Object System.Text.StringBuilder 256
        [void][W4]::GetWindowTextW($hwnd, $t, 256)
        $c = New-Object System.Text.StringBuilder 256
        [void][W4]::GetClassNameW($hwnd, $c, 256)
        $r = New-Object RECT
        [void][W4]::GetWindowRect($hwnd, [ref]$r)
        $null = $wins.Add([pscustomobject]@{
            hwnd = $hwnd; title = $t.ToString(); class = $c.ToString()
            left = $r.Left; top = $r.Top; w = $r.Right - $r.Left; h = $r.Bottom - $r.Top
        })
    }
    return $true
}
[void][W4]::EnumWindows($cb, [IntPtr]::Zero)
$wins | Where-Object { $_.w -gt 100 } | ForEach-Object { "win hwnd=$($_.hwnd) class=$($_.class) '$($_.title)' $($_.w)x$($_.h) at $($_.left),$($_.top)" }

$main = $wins | Where-Object { $_.class -eq 'FLUTTER_RUNNER_WIN32_WINDOW' } | Select-Object -First 1
$dialog = $wins | Where-Object { $_.title -like '*更新*' } | Select-Object -First 1

# ---- UI Automation -------------------------------------------------------
try {
    $uia = New-Object -ComObject UIAutomationClient.CUIAutomation
    Write-Output "UIA OK"

    if ($dialog) {
        $de = $uia.ElementFromHandle([IntPtr]$dialog.hwnd)
        $cond = $uia.CreateTrueCondition()
        $kids = $de.FindAll(4, $cond)   # 4 = TreeScope_Descendants
        Write-Output "==> update prompt buttons"
        for ($i = 0; $i -lt $kids.Length; $i++) {
            $k = $kids.GetElement($i)
            $name = $k.CurrentName
            $ct = $k.CurrentControlType
            if ($name) { "  [$i] type=$ct name='$name'" }
        }
        for ($i = 0; $i -lt $kids.Length; $i++) {
            $k = $kids.GetElement($i)
            if ($k.CurrentName -eq '不检查' -or $k.CurrentName -eq '自动检查更新') {
                try {
                    $pat = $k.GetCurrentPattern(10000)   # InvokePattern
                    $pat.Invoke()
                    Write-Output "  invoked '$($k.CurrentName)'"
                    if ($k.CurrentName -eq '不检查') { break }
                } catch { Write-Output "  invoke failed: $($_.Exception.Message)" }
            }
        }
        Start-Sleep -Seconds 2
    }

    if ($main) {
        $me = $uia.ElementFromHandle([IntPtr]$main.hwnd)
        $cond = $uia.CreateTrueCondition()
        $nodes = $me.FindAll(4, $cond)
        Write-Output "==> main window UIA elements: $($nodes.Length)"
        $shown = 0
        for ($i = 0; $i -lt $nodes.Length -and $shown -lt 45; $i++) {
            $n = $nodes.GetElement($i)
            $name = $n.CurrentName
            $ct = $n.CurrentControlType
            $r = $n.CurrentBoundingRectangle
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            $shown++
            "  type=$ct name='$name' rect=$([int]$r.Left),$([int]$r.Top) $([int]$r.Width)x$([int]$r.Height) offscreen=$($n.CurrentIsOffscreen)"
        }
    }
} catch {
    Write-Output "UIA failed: $($_.Exception.Message)"
}

# ---- forced repaint + capture -------------------------------------------
if ($main) {
    Write-Output "==> forcing repaint and re-capturing"
    [void][W4]::SetForegroundWindow($main.hwnd)
    # RDW_INVALIDATE | RDW_UPDATENOW | RDW_ALLCHILDREN | RDW_FRAME
    [void][W4]::RedrawWindow($main.hwnd, [IntPtr]::Zero, [IntPtr]::Zero, 0x0001 -bor 0x0100 -bor 0x0080 -bor 0x0400)
    Start-Sleep -Milliseconds 500
    [void][W4]::DwmFlush()
    Start-Sleep -Milliseconds 800
    $r = New-Object RECT
    [void][W4]::GetWindowRect($main.hwnd, [ref]$r)
    $w = $r.Right - $r.Left; $h = $r.Bottom - $r.Top
    $bmp = New-Object System.Drawing.Bitmap $w, $h
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
    $file = Join-Path $out 'main-window-flushed.png'
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Write-Output "  saved $file (${w}x${h} at $($r.Left),$($r.Top))"
}
