# Temporarily move a window off-screen (and back) so the OpenMuse window is not
# occluded during capture/verification. The window's rectangle is saved to a
# state file so it can be restored exactly.
param(
    [ValidateSet('hide', 'restore')]
    [string]$State = 'hide',
    [int]$Hwnd = 0,
    [string]$StateFile = (Join-Path (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))) 'tmp\ui-verify') + '\hidden-window.json'
)

$ErrorActionPreference = 'Stop'

Add-Type @'
using System;
using System.Runtime.InteropServices;
public struct RECT7 { public int Left; public int Top; public int Right; public int Bottom; }
public class Hide7 {
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT7 rect);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
}
'@

$om = (Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | Select-Object -First 1).MainWindowHandle
$SWP_NOSIZE = 0x0001
$SWP_NOZORDER = 0x0004
$SWP_NOACTIVATE = 0x0010
$SWP_SHOWWINDOW = 0x0040
$HWND_TOPMOST = [IntPtr](-1)
$HWND_NOTOPMOST = [IntPtr](-2)

if ($State -eq 'hide') {
    $rect = New-Object RECT7
    if (-not [Hide7]::GetWindowRect([IntPtr]$Hwnd, [ref]$rect)) { throw "cannot read window rect" }
    @{
        hwnd = $Hwnd
        left = $rect.Left
        top = $rect.Top
        width = $rect.Right - $rect.Left
        height = $rect.Bottom - $rect.Top
    } | ConvertTo-Json | Set-Content -Path $StateFile -Encoding utf8
    # Park it off-screen: a topmost window cannot be covered, only moved away.
    [void][Hide7]::SetWindowPos([IntPtr]$Hwnd, [IntPtr]::Zero, -4000, 0, 0, 0, $SWP_NOSIZE -bor $SWP_NOZORDER -bor $SWP_NOACTIVATE)
    Start-Sleep -Milliseconds 500
    [void][Hide7]::SetWindowPos($om, $HWND_TOPMOST, 0, 0, 0, 0, $SWP_NOSIZE -bor $SWP_NOACTIVATE -bor $SWP_SHOWWINDOW)
    [void][Hide7]::SetForegroundWindow($om)
    Write-Output "hid hwnd=$Hwnd (saved to $StateFile); OpenMuse raised"
} else {
    $saved = Get-Content $StateFile -Raw | ConvertFrom-Json
    $target = [IntPtr]$saved.hwnd
    [void][Hide7]::SetWindowPos($target, [IntPtr]::Zero, $saved.left, $saved.top, $saved.width, $saved.height, $SWP_NOZORDER -bor $SWP_NOACTIVATE -bor $SWP_SHOWWINDOW)
    [void][Hide7]::ShowWindow($target, 9)   # SW_RESTORE
    if ($om -ne [IntPtr]::Zero) {
        [void][Hide7]::SetWindowPos($om, $HWND_NOTOPMOST, 0, 0, 0, 0, $SWP_NOSIZE -bor $SWP_NOACTIVATE)
    }
    Write-Output "restored hwnd=$($saved.hwnd) to $($saved.left),$($saved.top) $($saved.width)x$($saved.height)"
}
