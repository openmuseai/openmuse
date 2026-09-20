#!/usr/bin/env pwsh
<#
.SYNOPSIS
Print the fingerprint of every Windows build domain, and export it to CI.

.DESCRIPTION
The Windows job caches the output of a domain (codegen, assets, rust, flutter)
under a key derived from its inputs. This script computes those keys in one
place, using scripts/ci/lib/domains.ps1, so the workflow, the build script and a
developer machine all agree on what "unchanged" means.

Only committed content, the toolchain and the build parameters are hashed. Tree
objects (git rev-parse HEAD:<path>) make that cheap: no working-tree scan, no
dependence on generated or build output.

  pwsh scripts/ci/domain-fingerprints.ps1
  pwsh scripts/ci/domain-fingerprints.ps1 -Json
  pwsh scripts/ci/domain-fingerprints.ps1 -OutFile .muse-domain-cache/fingerprints.json

In GitHub Actions the values are appended to $GITHUB_OUTPUT, which is what the
cache keys in .github/workflows/windows-build.yml read.

.EXAMPLE
pwsh scripts/ci/domain-fingerprints.ps1 -Root . -CargoProfile production-windows-x86
#>
[CmdletBinding()]
param(
    [string] $Root = '',
    [string] $CargoProfile = 'production-windows-x86',
    [string] $RustTargets = 'x86_64-pc-windows-msvc',
    [string] $Selection = '',
    [string] $OutFile = '',
    [switch] $Json
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

if ([string]::IsNullOrWhiteSpace($Root)) {
    $Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}
$Root = (Resolve-Path -LiteralPath $Root).Path

. (Join-Path $PSScriptRoot 'lib\toolchain.ps1')
. (Join-Path $PSScriptRoot 'lib\domains.ps1')

# Flutter/dart may be installed without being exported; the SDK version is part
# of the codegen and flutter fingerprints, so resolve the toolchain first.
$toolchain = Resolve-MuseToolchain -Quiet
$msvcVersion = ''
if ($toolchain.ContainsKey('MsvcLinker') -and $toolchain.MsvcLinker) {
    # ...\VC\Tools\MSVC\<version>\bin\Hostx64\x64 -> <version>
    $parts = @($toolchain.MsvcLinker -split '\\')
    $index = [Array]::IndexOf($parts, 'MSVC')
    if ($index -ge 0 -and ($index + 1) -lt $parts.Count) { $msvcVersion = $parts[$index + 1] }
}

$targets = @($RustTargets -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($targets.Count -eq 0) { $targets = @('x86_64-pc-windows-msvc') }
if ([string]::IsNullOrWhiteSpace($Selection)) { $Selection = Get-MuseGrammarSelection }

$fingerprints = Get-MuseDomainFingerprints `
    -Root $Root `
    -CargoProfile $CargoProfile `
    -RustTarget $targets[0] `
    -Selection $Selection `
    -MsvcVersion $msvcVersion

if ($Json) {
    Write-Output ($fingerprints | ConvertTo-Json -Compress)
    return
}

Write-Host ''
Write-Host 'domain fingerprints' -ForegroundColor Cyan
foreach ($name in $fingerprints.Keys) {
    Write-Host ("  {0,-9} {1}" -f $name, $fingerprints[$name])
}
if ($msvcVersion) { Write-Host "  MSVC toolset: $msvcVersion" -ForegroundColor DarkGray }

# GitHub Actions reads step outputs from this file.
if ($env:GITHUB_OUTPUT) {
    foreach ($name in $fingerprints.Keys) {
        "$name=$($fingerprints[$name])" | Add-Content -Path $env:GITHUB_OUTPUT -Encoding ascii
    }
}

if (-not [string]::IsNullOrWhiteSpace($OutFile)) {
    $path = $OutFile
    if (-not [System.IO.Path]::IsPathRooted($path)) { $path = Join-Path $Root $path }
    $directory = Split-Path -Parent $path
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }
    $payload = [ordered]@{
        cargoProfile = $CargoProfile
        rustTarget   = $targets[0]
        msvc         = $msvcVersion
        domains      = $fingerprints
    }
    [System.IO.File]::WriteAllText($path, ($payload | ConvertTo-Json -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "  written: $path" -ForegroundColor DarkGray
}
