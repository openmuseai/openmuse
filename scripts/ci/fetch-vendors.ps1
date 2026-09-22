#!/usr/bin/env pwsh
<#
.SYNOPSIS
Materialize the gitignored vendors/ tree from pinned, public sources.

.DESCRIPTION
/vendors/ is listed in the repository .gitignore: the Windows build consumes it
but does not carry it. This script recreates exactly the tree the verified build
used, from public upstreams plus the patches kept under scripts/ci/patches:

  vendors/helix             github.com/helix-editor/helix at a pinned commit
  vendors/open-file-viewer  github.com/xushanpei/open-file-viewer at a pinned commit
  vendors/AppFlowy-Collab   github.com/AppFlowy-IO/AppFlowy-Collab at the pinned
                            rev, plus the Muse office-layout patch
  vendors/flutter_pty       flutter_pty 0.4.2 from pub.dev, plus the Windows
                            command-line patch
  vendors/ioffice           the stand-in packages under scripts/ci/vendors/ioffice
  vendors/deepseek-harness  only with -WithHarness (needed to repack the closure)

Idempotent: an up-to-date directory is left alone. Use -Verify to only report
what is present, -Force to discard and re-fetch.

.EXAMPLE
pwsh scripts/ci/fetch-vendors.ps1 -Verify
pwsh scripts/ci/fetch-vendors.ps1
#>
[CmdletBinding()]
param(
    # Repository root; defaults to the parent of scripts/ci.
    [string] $Root = '',
    # Only report what is present or missing; exits 1 when something is missing.
    [switch] $Verify,
    # Discard and re-fetch every managed directory.
    [switch] $Force,
    # Also fetch vendors/deepseek-harness, which is only needed to repack the
    # npm closure from source instead of reusing tmp/muse-closure/tarballs.
    [switch] $WithHarness,
    # Directory for downloaded archives (defaults to frontend/client/dist/cache).
    [string] $CacheDir = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

# --- pins --------------------------------------------------------------------
# Keep these in sync with the build recorded in WINDOWS-BUILD-REPORT.md.
$Pins = [ordered]@{
    'helix'            = @{ Url = 'https://github.com/helix-editor/helix.git';           Sha = '079a789e8cb08ead67f19e1971a1b7438b37354b'; Ref = '079a789e8cb08ead67f19e1971a1b7438b37354b'; Tag = $false }
    'open-file-viewer' = @{ Url = 'https://github.com/xushanpei/open-file-viewer.git';   Sha = 'f37c9e487b776af852a3e47f94c5161ac4c9870d'; Ref = 'f37c9e487b776af852a3e47f94c5161ac4c9870d'; Tag = $false }
    'AppFlowy-Collab'  = @{ Url = 'https://github.com/AppFlowy-IO/AppFlowy-Collab.git';  Sha = '4dfccefb9e4fd35240107b93fb4b5966295b452e'; Ref = '4dfccefb9e4fd35240107b93fb4b5966295b452e'; Tag = $false }
    'deepseek-harness' = @{ Url = 'https://github.com/deepseek-ai/deepseek-harness.git'; Sha = 'dd6322d604e00eec1ba5e0c8541159906a21094a'; Ref = 'dsh-v0.1.2-alpha.3'; Tag = $true }
}
$FlutterPtyVersion = '0.4.2'

if ([string]::IsNullOrWhiteSpace($Root)) {
    $Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}
$Root = (Resolve-Path -LiteralPath $Root).Path
$VendorsDir = Join-Path $Root 'vendors'
if ([string]::IsNullOrWhiteSpace($CacheDir)) {
    $CacheDir = Join-Path $Root 'frontend\client\dist\cache'
}
$PatchDir = Join-Path $PSScriptRoot 'patches'
$StubDir = Join-Path $PSScriptRoot 'vendors\ioffice'

function Write-Step {
    param([string] $Message)
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Note {
    param([string] $Message)
    Write-Host "    $Message"
}

function Invoke-Native {
    param(
        [Parameter(Mandatory)][string] $Command,
        [string[]] $Arguments = @(),
        [string] $WorkingDirectory = '',
        [switch] $AllowFailure
    )
    $previous = $null
    if ($WorkingDirectory) {
        $previous = $PWD.Path
        Set-Location -LiteralPath $WorkingDirectory
    }
    # git reports progress on stderr, which Windows PowerShell 5.1 turns into an
    # ErrorRecord under -ErrorActionPreference Stop; relax it around the call and
    # judge success by the exit code.
    $savedPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Command @Arguments
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $savedPreference
        if ($previous) { Set-Location -LiteralPath $previous }
    }
    # Keep the native output on the pipeline and report the exit code through a
    # script-scoped variable, so callers never mistake output for a status.
    $script:NativeExitCode = $code
    if ($code -ne 0 -and -not $AllowFailure) {
        throw "$Command $($Arguments -join ' ') failed with exit code $code"
    }
}

function Get-PythonLauncher {
    foreach ($candidate in @('python', 'python3', 'py')) {
        $found = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($found) { return $candidate }
    }
    return $null
}

function Invoke-Git {
    param(
        [string[]] $Arguments,
        [string] $WorkingDirectory = '',
        [switch] $AllowFailure
    )
    Invoke-Native -Command 'git' -Arguments $Arguments -WorkingDirectory $WorkingDirectory -AllowFailure:$AllowFailure
}

function Sync-GitCheckout {
    param(
        [string] $Name,
        [hashtable] $Pin,
        [string] $Directory
    )
    $gitDir = Join-Path $Directory '.git'
    if ($Force -and (Test-Path -LiteralPath $Directory)) {
        Write-Step "removing $Directory"
        Remove-Item -LiteralPath $Directory -Recurse -Force
    }

    if (-not (Test-Path -LiteralPath $gitDir)) {
        Write-Step "cloning $Name <- $($Pin.Url)"
        if (Test-Path -LiteralPath $Directory) {
            Remove-Item -LiteralPath $Directory -Recurse -Force
        }
        # Blobless + no-checkout keeps the download small while still making an
        # exact commit reachable, which a --depth 1 branch clone cannot do.
        Invoke-Git -Arguments @('clone', '--filter=blob:none', '--no-checkout', $Pin.Url, $Directory) -AllowFailure
        if ($script:NativeExitCode -ne 0) {
            Write-Note 'blobless clone failed; falling back to a full clone'
            if (Test-Path -LiteralPath $Directory) {
                Remove-Item -LiteralPath $Directory -Recurse -Force
            }
            Invoke-Git -Arguments @('clone', $Pin.Url, $Directory) | Out-Null
        }
    }

    Write-Step "checking out $Name at $($Pin.Ref)"
    if ($Pin.Tag) {
        Invoke-Git -Arguments @('fetch', '--depth', '1', 'origin', 'tag', $Pin.Ref) -WorkingDirectory $Directory -AllowFailure
    } else {
        Invoke-Git -Arguments @('fetch', '--depth', '1', 'origin', $Pin.Ref) -WorkingDirectory $Directory -AllowFailure
    }
    if ($script:NativeExitCode -ne 0) {
        Write-Note 'shallow fetch by ref failed; fetching full history'
        Invoke-Git -Arguments @('fetch', '--tags', 'origin') -WorkingDirectory $Directory | Out-Null
    }
    Invoke-Git -Arguments @('checkout', '--force', '--detach', 'FETCH_HEAD') -WorkingDirectory $Directory | Out-Null

    $head = (git -C $Directory rev-parse HEAD).Trim()
    if ($head -ne $Pin.Sha) {
        # A tag or shallow fetch can land on a different object; retry by SHA.
        Write-Note "HEAD is $head, expected $($Pin.Sha); checking out the commit directly"
        Invoke-Git -Arguments @('fetch', '--depth', '1', 'origin', $Pin.Sha) -WorkingDirectory $Directory | Out-Null
        Invoke-Git -Arguments @('checkout', '--force', '--detach', 'FETCH_HEAD') -WorkingDirectory $Directory | Out-Null
        $head = (git -C $Directory rev-parse HEAD).Trim()
    }
    if ($head -ne $Pin.Sha) {
        throw "$Name is at $head but the pin is $($Pin.Sha)"
    }
    Write-Note "$Name -> $head"
}

function Install-FlutterPty {
    $directory = Join-Path $VendorsDir 'flutter_pty'
    $patched = Join-Path $directory 'src\flutter_pty_win.c'
    $dartApi = Join-Path $directory 'lib\flutter_pty.dart'
    $alreadyPatched = (Test-Path -LiteralPath $patched) -and
        (Select-String -LiteralPath $patched -Pattern 'MultiByteToWideChar' -Quiet) -and
        (Test-Path -LiteralPath $dartApi) -and
        (Select-String -LiteralPath $dartApi -Pattern 'startAsync' -Quiet)
    if (-not $Force -and $alreadyPatched) {
        Write-Step 'vendors/flutter_pty already patched'
        return
    }
    if ($Force -and (Test-Path -LiteralPath $directory)) {
        Remove-Item -LiteralPath $directory -Recurse -Force
    }
    Write-Step "vendors/flutter_pty <- pub.dev/flutter_pty $FlutterPtyVersion + Windows patch"
    New-Item -ItemType Directory -Force -Path $directory | Out-Null

    if (-not (Test-Path -LiteralPath $CacheDir)) {
        New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    }
    $archive = Join-Path $CacheDir "flutter_pty-$FlutterPtyVersion.tar.gz"
    if (-not (Test-Path -LiteralPath $archive)) {
        $url = "https://pub.dev/api/archives/flutter_pty-$FlutterPtyVersion.tar.gz"
        Write-Note "downloading $url"
        Invoke-WebRequest -Uri $url -OutFile $archive -UseBasicParsing
    } else {
        Write-Note "reusing $archive"
    }

    Invoke-Native -Command 'tar' -Arguments @('-xzf', $archive, '-C', $directory) | Out-Null

    # pub archives are rooted at the package contents, but tolerate a single
    # wrapping directory if that ever changes.
    $entries = @(Get-ChildItem -LiteralPath $directory -Force)
    if ($entries.Count -eq 1 -and $entries[0].PSIsContainer) {
        $inner = $entries[0].FullName
        foreach ($item in @(Get-ChildItem -LiteralPath $inner -Force)) {
            Move-Item -LiteralPath $item.FullName -Destination $directory -Force
        }
        Remove-Item -LiteralPath $inner -Recurse -Force
    }

    # git apply needs an index; use a throwaway repository inside the directory.
    Invoke-Git -Arguments @('init', '-q') -WorkingDirectory $directory | Out-Null

    # Line endings: core.autocrlf=true (the GitHub runner image default) checks
    # this patch out as CRLF, and git apply then refuses it against the LF file
    # that came out of the pub.dev tarball. Normalize both sides to LF and pin
    # the apply so a host git config cannot change the outcome.
    $source = Join-Path $directory 'src\flutter_pty_win.c'
    $patchLf = Join-Path ([System.IO.Path]::GetTempPath()) ("flutter_pty-win-{0}.patch" -f [guid]::NewGuid().ToString('N'))
    try {
        $patchText = ([System.IO.File]::ReadAllText((Join-Path $PatchDir 'flutter_pty-win.patch'))) -replace "`r`n", "`n"
        [System.IO.File]::WriteAllText($patchLf, $patchText, (New-Object System.Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $source) {
            $sourceText = ([System.IO.File]::ReadAllText($source)) -replace "`r`n", "`n"
            [System.IO.File]::WriteAllText($source, $sourceText, (New-Object System.Text.UTF8Encoding($false)))
        }
        if (Test-Path -LiteralPath $dartApi) {
            $dartApiText = ([System.IO.File]::ReadAllText($dartApi)) -replace "`r`n", "`n"
            [System.IO.File]::WriteAllText($dartApi, $dartApiText, (New-Object System.Text.UTF8Encoding($false)))
        }
        Invoke-Git -Arguments @(
            '-c', 'core.autocrlf=false', '-c', 'core.eol=lf',
            'apply', '-p1', '--whitespace=nowarn', $patchLf
        ) -WorkingDirectory $directory | Out-Null
    } finally {
        Remove-Item -LiteralPath $patchLf -Force -ErrorAction SilentlyContinue
    }
    Remove-Item -LiteralPath (Join-Path $directory '.git') -Recurse -Force

    if (-not (Select-String -LiteralPath $patched -Pattern 'MultiByteToWideChar' -Quiet)) {
        throw 'the flutter_pty patch did not apply'
    }
    if (-not (Select-String -LiteralPath $dartApi -Pattern 'startAsync' -Quiet)) {
        throw 'the flutter_pty async Dart API patch did not apply'
    }
    Write-Note 'patched flutter_pty Windows process creation and async Dart API'
}

function Install-IofficeStubs {
    $directory = Join-Path $VendorsDir 'ioffice'
    $target = Join-Path $directory 'word\word_editor\lib\word_editor.dart'
    if (Test-Path -LiteralPath $target) {
        if (Select-String -LiteralPath $target -Pattern 'Placeholder for the vendored iOffice' -Quiet) {
            Write-Step 'vendors/ioffice stand-ins already present'
        } else {
            Write-Step 'vendors/ioffice holds a real iOffice tree; leaving it untouched'
        }
        return
    }
    Write-Step 'vendors/ioffice <- scripts/ci/vendors/ioffice stand-ins'
    if ($Force -and (Test-Path -LiteralPath $directory)) {
        Remove-Item -LiteralPath $directory -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $directory | Out-Null
    Copy-Item -Path (Join-Path $StubDir '*') -Destination $directory -Recurse -Force
}

function Invoke-CollabPatch {
    $view = Join-Path $VendorsDir 'AppFlowy-Collab\collab-folder\src\view.rs'
    if (-not (Test-Path -LiteralPath $view)) {
        throw "collab source not found at $view"
    }
    if (Select-String -LiteralPath $view -Pattern 'fn is_office_blob' -Quiet) {
        Write-Step 'vendors/AppFlowy-Collab already carries the office-layout patch'
        return
    }
    # The patch below matches text exactly, so a CRLF checkout (core.autocrlf on
    # Windows runners) has to be normalized first or nothing matches.
    $viewText = [System.IO.File]::ReadAllText($view)
    $viewLf = $viewText -replace "`r`n", "`n"
    if ($viewLf -ne $viewText) {
        [System.IO.File]::WriteAllText($view, $viewLf, (New-Object System.Text.UTF8Encoding($false)))
    }
    $python = Get-PythonLauncher
    if (-not $python) { throw 'python is required to apply the collab office-layout patch' }
    Write-Step 'applying the collab office-layout patch (UTF-8 safe)'
    Invoke-Native -Command $python -Arguments @((Join-Path $PatchDir 'patch_collab_word_layout_utf8.py'), $view) | Out-Null
}

function Sync-ParentVendorLink {
    <#
    The client's appflowy_flutter/pubspec.yaml declares

        flutter_pty:
          path: ../../../../../vendors/flutter_pty

    which resolves one level ABOVE the repository root: the developer layout is
    <parent>/openmuse next to <parent>/vendors, and the local junction mirrors
    exactly that. GitHub checks this repository out at D:\a\openmuse\openmuse,
    where the sibling is D:\a\openmuse\vendors and does not exist, so
    `flutter pub get` fails with "could not find package flutter_pty".

    Mirror the developer layout with a junction so the relative path resolves.
    #>
    param([string] $RootPath, [string] $Target)
    $parent = Split-Path -Parent $RootPath
    if (-not $parent) { return $false }
    $link = Join-Path $parent 'vendors'
    if (Test-Path -LiteralPath $link) {
        $item = Get-Item -LiteralPath $link -Force
        if ($item.LinkType) {
            Write-Note "$link -> $(@($item.Target)[0])"
        } else {
            Write-Note "$link already exists"
        }
        return $true
    }
    # Junction is a Windows NTFS object. GitHub macOS/Linux runners and pwsh 7
    # on Unix need a regular symlink for the same relative pubspec path.
    $onWindows = $env:OS -eq 'Windows_NT'
    $linkType = if ($onWindows) { 'Junction' } else { 'SymbolicLink' }
    try {
        New-Item -ItemType $linkType -Path $link -Target $Target -ErrorAction Stop | Out-Null
        Write-Note "created $linkType $link -> $Target"
        return $true
    } catch {
        if (-not $onWindows) {
            $ln = Get-Command 'ln' -ErrorAction SilentlyContinue
            if ($ln) {
                $result = & ln -sfn $Target $link 2>&1
                if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $link)) {
                    Write-Note "created symlink $link -> $Target"
                    return $true
                }
                Write-Host "  ln -sfn failed: $result" -ForegroundColor Yellow
            }
        }
        Write-Host "  could not create $link -> $Target : $($_.Exception.Message)" -ForegroundColor Yellow
        return $false
    }
}

function Test-VendorTree {
    param([switch] $Quiet)
    $checks = [System.Collections.Generic.List[object]]::new()
    function Add-Check {
        param([string] $Name, [bool] $Ok, [string] $Hint)
        $checks.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; Hint = $Hint })
    }

    $helix = Join-Path $VendorsDir 'helix'
    Add-Check 'vendors/helix' ((Test-Path (Join-Path $helix 'Cargo.toml')) -and (Test-Path (Join-Path $helix 'runtime\queries'))) 'fetch-vendors.ps1'
    $viewer = Join-Path $VendorsDir 'open-file-viewer'
    Add-Check 'vendors/open-file-viewer' (Test-Path (Join-Path $viewer 'packages\core\package.json')) 'fetch-vendors.ps1'
    $collab = Join-Path $VendorsDir 'AppFlowy-Collab\collab-folder\src\view.rs'
    $collabOk = (Test-Path $collab) -and (Select-String -LiteralPath $collab -Pattern 'fn is_office_blob' -Quiet)
    Add-Check 'vendors/AppFlowy-Collab (office layouts)' $collabOk 'fetch-vendors.ps1'
    $pty = Join-Path $VendorsDir 'flutter_pty\src\flutter_pty_win.c'
    $ptyOk = (Test-Path $pty) -and (Select-String -LiteralPath $pty -Pattern 'MultiByteToWideChar' -Quiet)
    Add-Check 'vendors/flutter_pty (Windows patch)' $ptyOk 'fetch-vendors.ps1'
    $ioffice = Join-Path $VendorsDir 'ioffice\word\word_editor\lib\word_editor.dart'
    Add-Check 'vendors/ioffice' (Test-Path $ioffice) 'fetch-vendors.ps1'
    # The client pubspec reaches vendors through ../../../../../vendors, so the
    # same tree has to be visible one level above the repository root
    # (flutter_pty and the two ioffice word packages).
    $parentLink = Join-Path (Split-Path -Parent $Root) 'vendors'
    Add-Check 'vendors beside the repository root (client pubspec path)' `
        ((Test-Path -LiteralPath (Join-Path $parentLink 'flutter_pty')) -and
         (Test-Path -LiteralPath (Join-Path $parentLink 'ioffice'))) `
        'fetch-vendors.ps1'
    if ($WithHarness) {
        $harness = Join-Path $VendorsDir 'deepseek-harness'
        # Presence of the checkout only. Whether its dependencies are installed
        # is a build-input question and is checked by bootstrap (which installs
        # them) and by build-windows.ps1's preflight -- never here, because this
        # script runs before the install.
        Add-Check 'vendors/deepseek-harness' (Test-Path (Join-Path $harness 'package.json')) 'fetch-vendors.ps1 -WithHarness'
    }

    if (-not $Quiet) {
        Write-Host ''
        foreach ($check in $checks) {
            $mark = if ($check.Ok) { 'OK  ' } else { 'MISS' }
            $colour = if ($check.Ok) { 'Green' } else { 'Yellow' }
            Write-Host ("  [{0}] {1}" -f $mark, $check.Name) -ForegroundColor $colour
        }
        Write-Host ''
    }
    return ($checks | Where-Object { -not $_.Ok })
}

# --- main --------------------------------------------------------------------
Write-Host "vendors root: $VendorsDir"
Write-Host "cache:        $CacheDir"

if ($Verify) {
    Write-Step 'verifying the vendor tree'
    $missing = Test-VendorTree
    if ($missing) {
        Write-Host "missing: $($missing.Name -join ', ')" -ForegroundColor Yellow
        Write-Host 'run: pwsh scripts/ci/fetch-vendors.ps1' -ForegroundColor Yellow
        exit 1
    }
    Write-Host 'all vendor inputs present' -ForegroundColor Green
    exit 0
}

if (-not (Test-Path -LiteralPath $VendorsDir)) {
    New-Item -ItemType Directory -Force -Path $VendorsDir | Out-Null
}

Sync-GitCheckout -Name 'helix' -Pin $Pins['helix'] -Directory (Join-Path $VendorsDir 'helix')
Sync-GitCheckout -Name 'open-file-viewer' -Pin $Pins['open-file-viewer'] -Directory (Join-Path $VendorsDir 'open-file-viewer')
Sync-GitCheckout -Name 'AppFlowy-Collab' -Pin $Pins['AppFlowy-Collab'] -Directory (Join-Path $VendorsDir 'AppFlowy-Collab')
Invoke-CollabPatch
Install-FlutterPty
Install-IofficeStubs
if ($WithHarness) {
    Sync-GitCheckout -Name 'deepseek-harness' -Pin $Pins['deepseek-harness'] -Directory (Join-Path $VendorsDir 'deepseek-harness')
}

Write-Step 'vendor tree beside the repository root'
Sync-ParentVendorLink -RootPath $Root -Target $VendorsDir | Out-Null

Write-Step 'vendor tree summary'
$missing = Test-VendorTree
if ($missing) {
    Write-Host "still missing: $($missing.Name -join ', ')" -ForegroundColor Red
    exit 1
}
Write-Host 'vendor tree ready' -ForegroundColor Green
