# Launch the packed portable client, wait for its window, screenshot it, and
# report the process tree plus any runtime log so the UI can be verified.
param(
    # Defaults to the portable tree built by scripts/ci/build-windows.ps1. Point
    # it at an extracted CI artifact to verify that build instead.
    [string]$Exe = '',
    [string]$Out = ''
)
$ErrorActionPreference = 'Continue'
$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class Win32 {
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
}
'@

$app = if ($Exe) { $Exe } else { Join-Path $repoRoot 'frontend\client\dist\windows\OpenMuse\OpenMuse.exe' }
if (-not (Test-Path -LiteralPath $app)) { throw "no OpenMuse.exe at $app; pass -Exe <path>" }
$out = if ($Out) { $Out } else { Join-Path $repoRoot 'tmp\ui-verify' }
New-Item -ItemType Directory -Force -Path $out | Out-Null

Write-Output "==> launching $app"
$proc = Start-Process -FilePath $app -WorkingDirectory (Split-Path $app) -PassThru
Write-Output "pid=$($proc.Id)"

$handle = [IntPtr]::Zero
$deadline = (Get-Date).AddSeconds(120)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 3
    $p = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue
    if (-not $p) { Write-Output "process exited early"; break }
    $p.Refresh()
    if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
        $handle = $p.MainWindowHandle
        Write-Output "window after $([int]((Get-Date) - $proc.StartTime).TotalSeconds)s: handle=$handle title='$($p.MainWindowTitle)'"
        break
    }
}
# keep waiting a little so the first frame is painted and the sidecar boots
Start-Sleep -Seconds 20

if ($handle -ne [IntPtr]::Zero) {
    [void][Win32]::ShowWindow($handle, 9)   # SW_RESTORE
    [void][Win32]::SetForegroundWindow($handle)
    Start-Sleep -Milliseconds 1200
    $rect = New-Object RECT
    if ([Win32]::GetWindowRect($handle, [ref]$rect)) {
        $w = $rect.Right - $rect.Left
        $h = $rect.Bottom - $rect.Top
        Write-Output "window rect ${w}x${h} at ($($rect.Left),$($rect.Top))"
        if ($w -gt 50 -and $h -gt 50) {
            $bmp = New-Object System.Drawing.Bitmap $w, $h
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.CopyFromScreen($rect.Left, $rect.Top, 0, 0, $bmp.Size)
            $windowPng = Join-Path $out 'openmuse-window.png'
            $bmp.Save($windowPng, [System.Drawing.Imaging.ImageFormat]::Png)
            $g.Dispose(); $bmp.Dispose()
            Write-Output "saved $windowPng"
        }
    }
}

# full screen as a fallback view of the desktop
$bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$screen = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
$sg = [System.Drawing.Graphics]::FromImage($screen)
$sg.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
$screenPng = Join-Path $out 'screen.png'
$screen.Save($screenPng, [System.Drawing.Imaging.ImageFormat]::Png)
$sg.Dispose(); $screen.Dispose()
Write-Output "saved $screenPng"

Write-Output "==> process tree"
Get-CimInstance Win32_Process -Filter "Name='OpenMuse.exe' OR Name='node.exe' OR Name='dsh.exe'" -ErrorAction SilentlyContinue |
    Select-Object ProcessId, ParentProcessId, Name, @{n = 'cmd'; e = { $_.CommandLine.Substring(0, [Math]::Min(110, $_.CommandLine.Length)) } } |
    Format-Table -AutoSize | Out-String -Width 240

Write-Output "==> runtime data dir"
$data = Join-Path $env:APPDATA 'OpenMuse'
if (Test-Path $data) {
    Get-ChildItem $data -Recurse -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 12 |
        ForEach-Object { "{0}  {1}KB  {2}" -f $_.LastWriteTime.ToString('HH:mm:ss'), [int]($_.Length / 1KB), $_.FullName.Replace($data, '') }
} else {
    Write-Output "not created yet: $data"
}
