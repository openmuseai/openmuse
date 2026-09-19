#!/usr/bin/env pwsh
<#
.SYNOPSIS
Trigger the Windows build on GitHub and follow it from this terminal.

.DESCRIPTION
Turns the GitHub Windows runner into a remote Windows build machine without
needing the gh CLI: it dispatches .github/workflows/windows-build.yml through the
Actions REST API, waits for the run, prints step progress, and on failure lists
the failed steps (optionally downloading the log archive).

The token needs the repo and workflow scopes. Pass -Token, or set GH_TOKEN /
GITHUB_TOKEN. On this machine the credential is already stored in the Windows
Credential Manager, but that store is for git only, so export a token:

  $env:GH_TOKEN = '<token>'
  pwsh scripts/ci/remote-build-windows.ps1
  pwsh scripts/ci/remote-build-windows.ps1 -Push -Inputs @{ profile = 'debug' }
  pwsh scripts/ci/remote-build-windows.ps1 -DownloadLogs -Inputs @{ rebuild_closure = 'true' }

.EXAMPLE
pwsh scripts/ci/remote-build-windows.ps1 -Push
#>
[CmdletBinding()]
param(
    # owner/repo that hosts the workflow.
    [string] $Repository = 'openmuseai/openmuse',
    [string] $Workflow = 'windows-build.yml',
    # Branch or tag to build; defaults to the current branch.
    [string] $Ref = '',
    # workflow_dispatch inputs, e.g. @{ profile = 'debug'; rust_targets = 'x86_64-pc-windows-msvc' }
    [hashtable] $Inputs = @{},
    [string] $Token = '',
    # Watch an existing run instead of dispatching a new one.
    [string] $RunId = '',
    # Push the current branch to origin first.
    [switch] $Push,
    [string] $Remote = 'origin',
    # Do not wait for the run.
    [switch] $NoWatch,
    # Download the log archive of a failed run into tmp/ci-logs.
    [switch] $DownloadLogs,
    [int] $PollSeconds = 30,
    [int] $TimeoutMinutes = 240
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

# Windows PowerShell 5.1 defaults to TLS 1.0, which the GitHub API rejects.
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {
    Write-Host "note: could not pin TLS 1.2 ($($_.Exception.Message))" -ForegroundColor Yellow
}

function Write-Step {
    param([string] $Message)
    Write-Host "==> $Message" -ForegroundColor Cyan
}

if ([string]::IsNullOrWhiteSpace($Token)) {
    foreach ($candidate in @($env:GH_TOKEN, $env:GITHUB_TOKEN)) {
        if (-not [string]::IsNullOrWhiteSpace($candidate)) { $Token = $candidate; break }
    }
}
if ([string]::IsNullOrWhiteSpace($Token)) {
    throw 'no token: pass -Token or set GH_TOKEN / GITHUB_TOKEN (repo + workflow scopes)'
}

$headers = @{
    Authorization          = "token $Token"
    Accept                 = 'application/vnd.github+json'
    'User-Agent'           = 'openmuse-remote-build'
    'X-GitHub-Api-Version' = '2022-11-28'
}
$api = "https://api.github.com/repos/$Repository"

function Get-RepoRoot {
    return (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
}

if ([string]::IsNullOrWhiteSpace($Ref)) {
    $Ref = (& git -C (Get-RepoRoot) rev-parse --abbrev-ref HEAD).Trim()
    if ($Ref -eq 'HEAD') { throw 'detached HEAD: pass -Ref <branch>' }
}
Write-Host "repository: $Repository"
Write-Host "workflow:   $Workflow"
Write-Host "ref:        $Ref"

if ($Push) {
    Write-Step "git push $Remote $Ref"
    & git -C (Get-RepoRoot) push $Remote $Ref
    if ($LASTEXITCODE -ne 0) { throw "git push failed ($LASTEXITCODE)" }
}

if ([string]::IsNullOrWhiteSpace($RunId)) {
    # --- dispatch ------------------------------------------------------------
    Write-Step 'dispatching workflow_dispatch'
    $dispatchedAt = [DateTime]::UtcNow.AddSeconds(-5)
    $body = @{ ref = $Ref }
    if ($Inputs.Count -gt 0) { $body['inputs'] = $Inputs }
    $json = $body | ConvertTo-Json -Depth 5 -Compress
    Invoke-RestMethod -Method Post -Uri "$api/actions/workflows/$Workflow/dispatches" -Headers $headers -Body $json -ContentType 'application/json' | Out-Null
    Write-Host "    accepted (inputs: $(if ($Inputs.Count) { ($Inputs.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', ' } else { 'defaults' }))"

    if ($NoWatch) { exit 0 }

    # --- locate the run ------------------------------------------------------
    Write-Step 'waiting for the run to appear'
    $run = $null
    for ($attempt = 0; $attempt -lt 20 -and -not $run; $attempt++) {
        Start-Sleep -Seconds 3
        $runs = Invoke-RestMethod -Uri "$api/actions/runs?event=workflow_dispatch&branch=$Ref&per_page=10" -Headers $headers
        $run = $runs.workflow_runs |
            Where-Object { $_.path -like "*$Workflow" -and ([DateTime]$_.created_at) -ge $dispatchedAt } |
            Sort-Object created_at -Descending |
            Select-Object -First 1
    }
    if (-not $run) { throw "the run did not appear; check $api/actions/workflows/$Workflow" }
    $RunId = $run.id
    Write-Host "    run $RunId : $($run.html_url)"
} else {
    Write-Step "watching existing run $RunId"
    $existing = Invoke-RestMethod -Uri "$api/actions/runs/$RunId" -Headers $headers
    Write-Host "    $($existing.name) on $($existing.head_branch): $($existing.html_url)"
}

# --- watch -------------------------------------------------------------------
$deadline = (Get-Date).AddMinutes($TimeoutMinutes)
$seen = @{}
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds $PollSeconds
    try {
        $current = Invoke-RestMethod -Uri "$api/actions/runs/$RunId" -Headers $headers
        $jobs = (Invoke-RestMethod -Uri "$api/actions/runs/$RunId/jobs" -Headers $headers).jobs
    } catch {
        Write-Host "    (poll failed: $($_.Exception.Message))" -ForegroundColor Yellow
        continue
    }

    foreach ($job in $jobs) {
        foreach ($step in $job.steps) {
            $state = switch ($step.status) {
                'completed' { if ($step.conclusion -eq 'success') { 'ok' } elseif ($step.conclusion -eq 'skipped') { 'skipped' } else { $step.conclusion } }
                'in_progress' { 'running' }
                default { 'pending' }
            }
            $key = "$($job.name)/$($step.name)"
            if (-not $seen.ContainsKey($key) -or $seen[$key] -ne $state) {
                $seen[$key] = $state
                $colour = switch ($state) {
                    'ok' { 'Green' }
                    'running' { 'Cyan' }
                    'skipped' { 'DarkGray' }
                    'pending' { 'DarkGray' }
                    default { 'Red' }
                }
                Write-Host ("    [{0,-8}] {1}" -f $state, $step.name) -ForegroundColor $colour
            }
        }
    }

    if ($current.status -eq 'completed') {
        Write-Host ''
        $ok = $current.conclusion -eq 'success'
        Write-Host "run finished: $($current.status)/$($current.conclusion)" -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' })
        Write-Host "url: $($current.html_url)"
        if (-not $ok) {
            Write-Step 'failed steps'
            foreach ($job in $jobs) {
                foreach ($step in $job.steps) {
                    if ($step.status -eq 'completed' -and $step.conclusion -notin @('success', 'skipped')) {
                        Write-Host "    $($job.name) / $($step.name): $($step.conclusion)" -ForegroundColor Red
                    }
                }
            }
            Write-Host ''
            Write-Host 'inspect locally with:' -ForegroundColor Yellow
            Write-Host "    gh run view $runId --log-failed"
            Write-Host "    gh api /repos/$Repository/actions/runs/$runId/jobs --jq '.jobs[].steps[] | select(.conclusion!=\"success\") | .name'"
            if ($DownloadLogs) {
                $dir = Join-Path (Get-RepoRoot) 'tmp\ci-logs'
                New-Item -ItemType Directory -Force -Path $dir | Out-Null
                $zip = Join-Path $dir "run-$runId.zip"
                Write-Step "downloading logs -> $zip"
                Invoke-WebRequest -Uri "$api/actions/runs/$runId/logs" -Headers $headers -OutFile $zip -UseBasicParsing
                Write-Host "    $(if (Test-Path $zip) { [int]((Get-Item $zip).Length / 1KB) } else { 0 }) KB"
            }
            exit 1
        }
        exit 0
    }
}
Write-Host "timed out after $TimeoutMinutes minutes; run $runId is still going: $($run.html_url)" -ForegroundColor Yellow
exit 2
