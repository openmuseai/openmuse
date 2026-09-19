#!/usr/bin/env pwsh
<#
.SYNOPSIS
Download the artifacts of a Windows build run and check them against SHA256SUMS.

.DESCRIPTION
Pulls the installer and the portable zip that .github/workflows/windows-build.yml
uploaded, extracts them under tmp/ci-artifacts/<run>, and verifies every file
against the SHA256SUMS.txt the build produced. Use it after a green run, or to
fetch a specific one.

  pwsh scripts/ci/download-artifacts.ps1
  pwsh scripts/ci/download-artifacts.ps1 -RunId 35428710489
  pwsh scripts/ci/download-artifacts.ps1 -OutDir D:\ci\run5 -KeepZip

Exits non-zero when a checksum does not match, so it can gate a release.
#>
[CmdletBinding()]
param(
    [string] $Repository = 'openmuseai/openmuse',
    [string] $Workflow = 'windows-build.yml',
    # Empty = the newest successful run of the workflow.
    [string] $RunId = '',
    # Empty = tmp/ci-artifacts/<run id> under the repository root.
    [string] $OutDir = '',
    [string] $Token = '',
    # Only check what is already downloaded.
    [switch] $VerifyOnly,
    # Keep the artifact zips next to the extracted files.
    [switch] $KeepZip,
    # The portable zip is large; skip it when only the installer is wanted.
    [switch] $SkipPortable
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $PSScriptRoot 'lib\github.ps1')

function Write-Step {
    param([string] $Message)
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

$Token = Get-GitHubToken -Token $Token
if (-not $Token) {
    throw "no github token available; set OPENMUSE_TOKEN (see docs/windows-ci.md)$(if ($script:GitHubTokenError) { " [credential store: $script:GitHubTokenError]" })"
}
$headers = Get-GitHubHeaders -Token $Token
$api = "https://api.github.com/repos/$Repository"

# --- locate the run ----------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($RunId)) {
    Write-Step 'finding the newest successful run'
    $runs = Invoke-GitHubApi -Uri "$api/actions/workflows/$Workflow/runs?status=success&per_page=1" -Headers $headers
    if (-not $runs.workflow_runs -or $runs.workflow_runs.Count -eq 0) {
        throw "no successful run of $Workflow found; pass -RunId to fetch another one"
    }
    $RunId = $runs.workflow_runs[0].id
    Write-Host "    run $RunId : $($runs.workflow_runs[0].html_url)"
}

$run = Invoke-GitHubApi -Uri "$api/actions/runs/$RunId" -Headers $headers
Write-Host "run $RunId : $($run.status)/$($run.conclusion)  $($run.html_url)"
if ($run.status -ne 'completed') {
    Write-Host "    note: the run has not finished yet ($($run.status))" -ForegroundColor Yellow
}

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $repoRoot "tmp\ci-artifacts\$RunId"
}
Write-Host "output: $OutDir"

# --- download ----------------------------------------------------------------
if (-not $VerifyOnly) {
    Write-Step 'listing artifacts'
    $listed = Invoke-GitHubApi -Uri "$api/actions/runs/$RunId/artifacts" -Headers $headers
    $artifacts = @($listed.artifacts)
    if ($artifacts.Count -eq 0) {
        throw "run $RunId has no artifacts (the build did not reach the upload step)"
    }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    foreach ($artifact in $artifacts) {
        $sizeMb = [math]::Round($artifact.size_in_bytes / 1MB, 1)
        if ($SkipPortable -and $artifact.name -match 'portable') {
            Write-Host ("    skip  {0,-34} {1} MB" -f $artifact.name, $sizeMb) -ForegroundColor DarkGray
            continue
        }
        if ($artifact.expired) {
            Write-Host ("    stale {0,-34} (expired)" -f $artifact.name) -ForegroundColor Yellow
            continue
        }
        $zip = Join-Path $OutDir "$($artifact.name).zip"
        Write-Host ("    get   {0,-34} {1} MB" -f $artifact.name, $sizeMb)
        Save-GitHubArtifact -Uri "$api/actions/artifacts/$($artifact.id)/zip" -Headers $headers -Destination $zip
        $actualMb = [math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 1)
        Write-Host ("          -> {0} ({1} MB)" -f (Split-Path -Leaf $zip), $actualMb) -ForegroundColor DarkGray
        $target = Join-Path $OutDir $artifact.name
        if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
        Expand-Archive -LiteralPath $zip -DestinationPath $target -Force
        if (-not $KeepZip) { Remove-Item -LiteralPath $zip -Force }
    }
}

# --- verify ------------------------------------------------------------------
Write-Step 'verifying SHA256SUMS'
$sumsRoot = @(Get-ChildItem -LiteralPath $OutDir -Recurse -File -Filter 'SHA256SUMS.txt' -ErrorAction SilentlyContinue | Select-Object -First 1)
$failures = 0
if ($sumsRoot.Count -eq 0) {
    Write-Host '    no SHA256SUMS.txt in the artifacts' -ForegroundColor Yellow
} else {
    $dir = Split-Path -Parent $sumsRoot[0].FullName
    $results = Test-Sha256Sums -Directory $dir
    if (-not $results) {
        Write-Host '    SHA256SUMS.txt is empty' -ForegroundColor Yellow
    } else {
        $skipped = 0
        foreach ($result in $results) {
            switch ($result.Status) {
                'ok' { $mark = 'ok  '; $colour = 'Green' }
                'missing' { $mark = 'skip'; $colour = 'DarkGray'; $skipped++ }
                default { $mark = 'FAIL'; $colour = 'Red' }
            }
            Write-Host ("    [{0}] {1}" -f $mark, $result.Name) -ForegroundColor $colour
            if ($result.Status -eq 'mismatch') { $failures++ }
        }
        $summary = "    $($results.Count) files listed, $($results.Count - $skipped - $failures) verified, $skipped not part of the artifact"
        if ($failures -gt 0) { $summary += ", $failures mismatched" }
        Write-Host $summary
    }
}

Write-Step 'contents'
foreach ($item in @(Get-ChildItem -LiteralPath $OutDir -Recurse -File | Sort-Object Length -Descending | Select-Object -First 20)) {
    Write-Host ("    {0,10} MB  {1}" -f [math]::Round($item.Length / 1MB, 1), $item.FullName.Substring($OutDir.Length + 1))
}

if ($failures -gt 0) {
    Write-Host ''
    Write-Host "$failures file(s) did not match SHA256SUMS.txt" -ForegroundColor Red
    exit 1
}

Write-Host ''
Write-Host "artifacts are in $OutDir" -ForegroundColor Green
