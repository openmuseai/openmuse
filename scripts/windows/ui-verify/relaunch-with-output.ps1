# Relaunch the packed client with stdout/stderr captured, then sample the window
# region several times so a slow first paint can be told apart from a stuck UI.
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
public class W2 {
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
}
'@

$app = Join-Path $repoRoot 'frontend\client\dist\windows\OpenMuse\OpenMuse.exe'
$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$out = Join-Path $repoRoot 'tmp\ui-verify'
New-Item -ItemType Directory -Force -Path $out | Out-Null

Write-Output "==> stopping previous instance"
Get-Process -Name OpenMuse -ErrorAction SilentlyContinue | ForEach-Object { "  kill pid=$($_.Id)"; $_ | Stop-Process -Force }
Start-Sleep -Seconds 4

$stdout = Join-Path $out 'app-stdout.log'
$stderr = Join-Path $out 'app-stderr.log'
Remove-Item $stdout, $stderr -Force -ErrorAction SilentlyContinue
$started = Get-Date
Write-Output "==> launching with redirected output"
$proc = Start-Process -FilePath $app -WorkingDirectory (Split-Path $app) `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru
Write-Output "  pid=$($proc.Id)"

function Capture-Window([string]$tag) {
    $p = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue
    if (-not $p) { Write-Output "  [$tag] process gone"; return }
    $p.Refresh()
    $h = $p.MainWindowHandle
    if ($h -eq [IntPtr]::Zero) { Write-Output "  [$tag] no window yet"; return }
    [void][W2]::ShowWindow($h, 9)
    [void][W2]::SetForegroundWindow($h)
    Start-Sleep -Milliseconds 600
    $r = New-Object RECT
    if (-not [W2]::GetWindowRect($h, [ref]$r)) { return }
    $w = $r.Right - $r.Left; $hh = $r.Bottom - $r.Top
    $bmp = New-Object System.Drawing.Bitmap $w, $hh
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.Left, $r.Top, 0, 0, $bmp.Size)
    $file = Join-Path $out "sample-$tag.png"
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    "  [$tag] ${w}x${hh} cpu=$([math]::Round($p.TotalProcessorTime.TotalSeconds,1))s title='$($p.MainWindowTitle)' -> $(Split-Path $file -Leaf)"
}

foreach ($t in @(20, 45, 90, 150)) {
    while (((Get-Date) - $started).TotalSeconds -lt $t) { Start-Sleep -Seconds 2 }
    Capture-Window $t
}

Write-Output ""
Write-Output "==> app stdout"
if (Test-Path $stdout) { Get-Content $stdout -Tail 40 | ForEach-Object { "  $_" } } else { Write-Output "  (none)" }
Write-Output "==> app stderr"
if (Test-Path $stderr) { Get-Content $stderr -Tail 40 | ForEach-Object { "  $_" } } else { Write-Output "  (none)" }

Write-Output ""
Write-Output "==> OpenMuse process tree"
Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -in @('OpenMuse.exe', 'node.exe') } |
    ForEach-Object {
        $parent = $_.ParentProcessId
        "  pid=$($_.ProcessId) ppid=$parent name=$($_.Name) cmd=$($_.CommandLine)".Substring(0, [Math]::Min(190, "  pid=$($_.ProcessId) ppid=$parent name=$($_.Name) cmd=$($_.CommandLine)".Length))
    }

Write-Output ""
Write-Output "==> files written under APPDATA\OpenMuse in this run"
$data = Join-Path $env:APPDATA 'OpenMuse'
Get-ChildItem $data -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -gt $started.AddSeconds(-5) } |
    Sort-Object LastWriteTime |
    ForEach-Object { "  {0} {1}KB {2}" -f $_.LastWriteTime.ToString('HH:mm:ss'), [int]($_.Length / 1KB), $_.FullName.Replace($data, '') }
