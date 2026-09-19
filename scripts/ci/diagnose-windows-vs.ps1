# Report how Windows toolchain discovery looks from a GitHub windows-latest
# runner (or any Windows machine), because `flutter build windows` picks its
# CMake generator from a vswhere query and prints nothing when detection fails.
#
#   pwsh scripts/ci/diagnose-windows-vs.ps1
#   pwsh scripts/ci/diagnose-windows-vs.ps1 -CheckBuild
#
# -CheckBuild additionally runs `flutter create` + `flutter build windows` in a
# scratch directory, which separates "this machine cannot be detected" from
# "this project cannot be built".
[CmdletBinding()]
param(
    [string] $FlutterHome = '',
    [string] $WorkDir = '',
    [switch] $CheckBuild
)

$ErrorActionPreference = 'Continue'
$script:Problems = 0

function Write-Section {
    param([string] $Title)
    Write-Host ''
    Write-Host "==> $Title" -ForegroundColor Cyan
}

function Write-Line {
    param([string] $Text)
    Write-Host "  $Text"
}

function Get-VswherePath {
    if (-not ${env:ProgramFiles(x86)}) { return '' }
    return (Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe')
}

function Invoke-Vswhere {
    param([string[]] $Arguments)
    $vswhere = Get-VswherePath
    if (-not $vswhere -or -not (Test-Path -LiteralPath $vswhere)) { return $null }
    $output = & $vswhere @Arguments 2>&1
    return @{ Code = $LASTEXITCODE; Lines = @($output | ForEach-Object { [string] $_ }) }
}

function Get-JsonInstallations {
    param($Result)
    if (-not $Result -or -not $Result.Lines) { return @() }
    $text = ($Result.Lines -join "`n").Trim()
    if (-not $text) { return @() }
    try { return @($text | ConvertFrom-Json) } catch { return @() }
}

Write-Section 'environment'
Write-Line "ProgramFiles(x86) = ${env:ProgramFiles(x86)}"
Write-Line "ProgramFiles     = $env:ProgramFiles"
Write-Line "PSVersion        = $($PSVersionTable.PSVersion)"
Write-Line 'environment variables whose name contains PROGRAMFILES:'
Get-ChildItem env: | Where-Object { $_.Name -like '*PROGRAMFILES*' } | ForEach-Object {
    Write-Line "  $($_.Name) = $($_.Value)"
}

Write-Section 'vswhere'
$vswhere = Get-VswherePath
Write-Line "path   : $vswhere"
Write-Line "exists : $(Test-Path -LiteralPath $vswhere)"
if (Test-Path -LiteralPath $vswhere) {
    $banner = & $vswhere '-version' 2>&1
    Write-Line "version: $($banner -join ' ')"
    $all = Invoke-Vswhere -Arguments @('-format', 'json', '-products', '*', '-utf8', '-all')
    $installs = Get-JsonInstallations $all
    Write-Line "installations found (-all): $($installs.Count)"
    foreach ($i in $installs) {
        Write-Line ("  {0}" -f $i.displayName)
        Write-Line ("    installationVersion: {0}" -f $i.installationVersion)
        Write-Line ("    installationPath   : {0}" -f $i.installationPath)
        Write-Line ("    isComplete/isLaunchable/isRebootRequired/isPrerelease: {0}/{1}/{2}/{3}" -f $i.isComplete, $i.isLaunchable, $i.isRebootRequired, $i.isPrerelease)
    }
}

$queries = @(
    @{
        Name = 'A: what flutter asks first (>=16 with both components)'
        Args = @('-format', 'json', '-products', '*', '-utf8', '-latest', '-version', '16', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64', 'Microsoft.VisualStudio.Component.VC.CMake.Project')
    },
    @{
        Name = 'B: the components one at a time'
        Args = @('-format', 'json', '-products', '*', '-utf8', '-latest', '-version', '16', '-requires', 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64')
    },
    @{
        Name = 'C: the fallback flutter uses when A finds nothing'
        Args = @('-format', 'json', '-products', '*', '-utf8', '-latest', '-prerelease', '-all')
    }
)

foreach ($q in $queries) {
    Write-Section "vswhere query $($q.Name)"
    $r = Invoke-Vswhere -Arguments $q.Args
    if (-not $r) { Write-Line 'vswhere not available'; continue }
    Write-Line "exit code: $($r.Code)"
    Write-Line "stdout   : $($r.Lines.Count) line(s)"
    $items = Get-JsonInstallations $r
    Write-Line "parsed   : $($items.Count) installation(s)"
    foreach ($i in $items) {
        Write-Line ("  {0} | installationVersion={1}" -f $i.displayName, $i.installationVersion)
    }
    if ($items.Count -eq 0) {
        Write-Line 'raw output (first 15 lines):'
        $r.Lines | Select-Object -First 15 | ForEach-Object { Write-Line "  | $_" }
        $script:Problems++
    }
}

Write-Section 'cmake'
$cmakes = @(Get-Command cmake -All -ErrorAction SilentlyContinue)
if ($cmakes.Count -eq 0) { Write-Line 'cmake not on PATH' } else {
    foreach ($c in $cmakes) { Write-Line "found: $($c.Source)" }
    $cmakeVersion = & cmake --version 2>&1 | Select-Object -First 2
    $cmakeVersion | ForEach-Object { Write-Line "  $_" }
    $vsBundled = ''
    $vswhere = Get-VswherePath
    if (Test-Path -LiteralPath $vswhere) {
        $latest = Invoke-Vswhere -Arguments @('-latest', '-products', '*', '-property', 'installationPath')
        if ($latest -and $latest.Lines.Count -gt 0) {
            $vsBundled = Join-Path $latest.Lines[0].Trim() 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
            Write-Line "vs-bundled cmake: $vsBundled (exists: $(Test-Path -LiteralPath $vsBundled))"
        }
    }
}

Write-Section 'flutter doctor -v (windows toolchain lines)'
if ($FlutterHome) {
    $env:PATH = "$(Join-Path $FlutterHome 'bin');$env:PATH"
    Write-Line "prepended $(Join-Path $FlutterHome 'bin') to PATH"
}
$flutter = Get-Command flutter -ErrorAction SilentlyContinue
if (-not $flutter) { Write-Line 'flutter not on PATH'; $script:Problems++ } else {
    Write-Line "flutter: $($flutter.Source)"
    $doctor = & flutter doctor -v 2>&1
    $doctor | Where-Object { $_ -match 'Visual Studio|Windows Version|Windows SDK|cmake|CMake|Unable|not installed|No devices' } | ForEach-Object { Write-Line $_ }
}

if ($CheckBuild) {
    Write-Section 'flutter create + flutter build windows in a scratch project'
    if (-not $WorkDir) { $WorkDir = Join-Path $env:TEMP ('vs-diagnose-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)) }
    Write-Line "scratch: $WorkDir"
    New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
    Push-Location $WorkDir
    try {
        & flutter create --platforms=windows --project-name vs_diag probe 2>&1 | Select-Object -Last 6 | ForEach-Object { Write-Line $_ }
        Push-Location (Join-Path $WorkDir 'probe')
        try {
            $build = & flutter build windows --release 2>&1
            $code = $LASTEXITCODE
            Write-Line "flutter build windows exit code: $code"
            $build | Select-Object -Last 25 | ForEach-Object { Write-Line $_ }
            if ($code -ne 0) { $script:Problems++ }
        } finally { Pop-Location }
    } finally { Pop-Location }
}

Write-Section 'summary'
if ($script:Problems -eq 0) {
    Write-Host '  toolchain discovery looks healthy' -ForegroundColor Green
} else {
    Write-Host "  $script:Problems check(s) failed; see the sections above" -ForegroundColor Yellow
}
exit 0
