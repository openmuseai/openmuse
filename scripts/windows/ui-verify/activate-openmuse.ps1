Add-Type @'
using System;
using System.Runtime.InteropServices;
public class WinActivate {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool f);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int c);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
}
'@

$app = Get-Process -Name OpenMuse -ErrorAction Stop | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $app) { throw "OpenMuse has no main window" }

$handle = $app.MainWindowHandle
$current = [WinActivate]::GetForegroundWindow()
$windowPid = 0
$foreThread = [WinActivate]::GetWindowThreadProcessId($current, [ref]$windowPid)
$ownThread = [WinActivate]::GetCurrentThreadId()

if ($foreThread -ne $ownThread) {
    [void][WinActivate]::AttachThreadInput($ownThread, $foreThread, $true)
}

[void][WinActivate]::ShowWindow($handle, 9)
[void][WinActivate]::BringWindowToTop($handle)
[void][WinActivate]::SetWindowPos($handle, [IntPtr]::Zero, 0, 0, 0, 0, 0x0043)
[void][WinActivate]::SetForegroundWindow($handle)

if ($foreThread -ne $ownThread) {
    [void][WinActivate]::AttachThreadInput($ownThread, $foreThread, $false)
}

Start-Sleep -Milliseconds 700
$now = [WinActivate]::GetForegroundWindow()
Write-Output "foreground now = $now ; OpenMuse = $handle ; match = $($now -eq $handle)"
