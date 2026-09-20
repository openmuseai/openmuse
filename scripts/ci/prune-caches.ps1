#!/usr/bin/env pwsh
<#
.SYNOPSIS
Delete Actions caches that can never be reused, to stay inside the 10 GB budget.

.DESCRIPTION
GitHub keeps at most 10 GB of Actions caches per repository and evicts the least
recently used entries beyond that. The domain caches are keyed by fingerprint, so
every run whose inputs changed leaves the previous entry behind. Such an entry
can only be restored if exactly those inputs come back, which is rare and costs a
rebuild rather than a failure.

By default this script deletes:

  * win-<domain>-<fingerprint> entries whose fingerprint is not the one this
    checkout computes (the next run would miss them anyway)
  * legacy v0-rust-* entries from Swatinem/rust-cache, which the domain caches
    replaced

With -All it also deletes every other cache that is not a current domain cache
(Flutter SDK, pub, other platforms). That frees the most space, at the cost of a
slower first run afterwards.

.EXAMPLE
pwsh scripts/ci/prune-caches.ps1 -DryRun
pwsh scripts/ci/prune-caches.ps1
pwsh scripts/ci/prune-caches.ps1 -All -DryRun
#>
[CmdletBinding()]
param(
    [string] $Repository = 'openmuseai/openmuse',
    [string] $Root = '',
    [string] $Token = '',
    [string] $CargoProfile = 'production-windows-x86',
    # Also delete caches of unrelated prefixes (Flutter SDK, pub, macOS, ...).
    [switch] $All,
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

if ([string]::IsNullOrWhiteSpace($Root)) {
    $Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}
$Root = (Resolve-Path -LiteralPath $Root).Path

. (Join-Path $PSScriptRoot 'lib\github.ps1')
. (Join-Path $PSScriptRoot 'lib\toolchain.ps1')
. (Join-Path $PSScriptRoot 'lib\domains.ps1')

$toolchain = Resolve-MuseToolchain -Quiet
# The same toolset is hashed by domain-fingerprints.ps1 and build-windows.ps1, so
# the "keep" set here means the same thing as the cache keys the workflow uses.
$msvcVersion = ''
if ($toolchain.ContainsKey('MsvcLinker') -and $toolchain.MsvcLinker) {
    $parts = @($toolchain.MsvcLinker -split '\\')
    $index = [Array]::IndexOf($parts, 'MSVC')
    if ($index -ge 0 -and ($index + 1) -lt $parts.Count) { $msvcVersion = $parts[$index + 1] }
}
$fingerprints = Get-MuseDomainFingerprints -Root $Root -CargoProfile $CargoProfile -MsvcVersion $msvcVersion
$keep = [System.Collections.Generic.HashSet[string]]::new()
foreach ($domain in $fingerprints.Keys) {
    # Only the four cached domains have a key the workflow could restore.
    if (@('codegen', 'assets', 'rust', 'flutter') -contains $domain) {
        $null = $keep.Add("win-$domain-$($fingerprints[$domain])")
    }
}

$token = Get-GitHubToken -Token $Token
$headers = Get-GitHubHeaders -Token $token
$api = "https://api.github.com/repos/$Repository"

$caches = [System.Collections.Generic.List[object]]::new()
$page = 1
while ($true) {
    $response = Invoke-GitHubApi -Uri "$api/actions/caches?per_page=100&page=$page" -Headers $headers
    $batch = @($response.actions_caches)
    foreach ($entry in $batch) { $caches.Add($entry) }
    if ($batch.Count -eq 0) { break }
    if ($caches.Count -ge [int]$response.total_count) { break }
    $page++
    if ($page -gt 20) { break }
}

$totalMegabytes = 0
foreach ($entry in $caches) { $totalMegabytes += ($entry.size_in_bytes / 1MB) }
Write-Host ("{0} caches, {1} MB in total" -f $caches.Count, [int]$totalMegabytes) -ForegroundColor Cyan
Write-Host 'keeping the current fingerprints:' -ForegroundColor DarkGray
foreach ($key in ($keep | Sort-Object)) { Write-Host "  $key" -ForegroundColor DarkGray }

$doomed = [System.Collections.Generic.List[object]]::new()
foreach ($entry in $caches) {
    $key = "$($entry.key)"
    if ($keep.Contains($key)) { continue }
    $isDomain = $key -like 'win-*'
    $isLegacyRust = $key -like 'v0-rust-*'
    if ($isDomain -or $isLegacyRust -or $All) { $doomed.Add($entry) }
}

$freedMegabytes = 0
foreach ($entry in $doomed) { $freedMegabytes += ($entry.size_in_bytes / 1MB) }
Write-Host ''
Write-Host ("{0} caches to delete, {1} MB" -f $doomed.Count, [int]$freedMegabytes) -ForegroundColor Yellow
foreach ($entry in ($doomed | Sort-Object { -$_.size_in_bytes })) {
    $accessed = "$($entry.last_accessed_at)"
    if ($accessed.Length -ge 10) { $accessed = $accessed.Substring(0, 10) }
    Write-Host ("  {0,8} MB  {1}  {2}" -f [int]($entry.size_in_bytes / 1MB), $accessed, $entry.key)
}

if ($DryRun) {
    Write-Host ''
    Write-Host 'dry run: nothing was deleted' -ForegroundColor Yellow
    return
}

$deleted = 0
foreach ($entry in $doomed) {
    try {
        Invoke-GitHubApi -Uri "$api/actions/caches/$($entry.id)" -Headers $headers -Method 'Delete' | Out-Null
        $deleted++
    } catch {
        Write-Host "  could not delete $($entry.key): $($_.Exception.Message)" -ForegroundColor Yellow
    }
}
Write-Host ''
Write-Host ("deleted {0} of {1} caches ({2} MB freed)" -f $deleted, $doomed.Count, [int]$freedMegabytes) -ForegroundColor Green
