#!/usr/bin/env pwsh
<#
.SYNOPSIS
Build the OpenMuse Windows client end to end and leave the artifacts in dist/.

.DESCRIPTION
This is the whole Windows pipeline in one place: the GitHub workflow (or any CI,
or a developer machine) only prepares the toolchains and calls this script.

  1. preflight    vendors/, python, node, pnpm, flutter 3.27.x
  2. codegen      easy_localization + build_runner + flowy_svg + brand files
  3. engines      bundled Helix (hx.exe, runtime, grammar DLLs) and open-file-viewer
  4. core         cargo make --profile production-windows-x86 appflowy-core-release
  5. packages     the @muse DSH packages
  6. closure      the packaged Node runtime (reuses tmp/muse-closure/tarballs)
  7. pack         flutter build windows + portable tree + zip + Inno Setup installer
  8. verify       scripts/verify-windows-portable.py
  9. performance  real PTY, Helix and Viewer first-interactive budget gates
 10. artifacts    dist/windows/* plus SHA256SUMS.txt and build-info.txt

Every step can be skipped, which is what makes incremental local runs cheap:
  pwsh scripts/ci/build-windows.ps1 -SkipCodegen -SkipEngineAssets -SkipCoreBuild -SkipPackages

.EXAMPLE
pwsh scripts/ci/build-windows.ps1 -DryRun
pwsh scripts/ci/build-windows.ps1
#>
[CmdletBinding()]
param(
    [string] $Root = '',
    [ValidateSet('release', 'debug')][string] $Profile = 'release',
    # cargo-make profile for the Rust core (see frontend/Makefile.toml).
    [string] $CargoProfile = 'production-windows-x86',
    # rustup targets to make sure exist; the first one is the packaged target.
    [string[]] $RustTargets = @('x86_64-pc-windows-msvc'),
    [switch] $SkipPreflight,
    [switch] $SkipCodegen,
    [switch] $SkipEngineAssets,
    [switch] $SkipCoreBuild,
    [switch] $SkipPackages,
    [switch] $SkipClosure,
    # Repack the npm closure from vendors/deepseek-harness instead of reusing
    # the tarballs that are committed under tmp/muse-closure/tarballs.
    [switch] $RebuildClosure,
    [switch] $SkipZip,
    [switch] $SkipInstaller,
    [switch] $SkipVerify,
    [switch] $SkipTests,
    [switch] $SkipPerformanceTests,
    [int] $HelixTtfiP95Ms = 1500,
    [int] $ViewerTtfiP95Ms = 500,
    [int] $PerformanceIterations = 30,
    # Directory holding one <domain>.json marker per domain, restored and saved
    # by the workflow. When set, a domain whose fingerprint still matches and
    # whose outputs are present is not rebuilt. Relative paths resolve to -Root.
    [string] $DomainCacheDir = '',
    # Ignore every domain cache in this run (tag builds, weekly rebuilds).
    [switch] $ForceRebuild,
    [switch] $DryRun
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

if ([string]::IsNullOrWhiteSpace($Root)) {
    $Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}
$Root = (Resolve-Path -LiteralPath $Root).Path

$ClientDir = Join-Path $Root 'frontend\client'
$ScriptsDir = Join-Path $ClientDir 'scripts'
$FlutterDir = Join-Path $ClientDir 'frontend\appflowy_flutter'
$VendorsDir = Join-Path $Root 'vendors'
$OutDir = Join-Path $ClientDir 'dist\windows'
$HelixAssetDir = Join-Path $FlutterDir 'assets\engines\helix'
$ViewerAssetDir = Join-Path $FlutterDir 'assets\engines\open-file-viewer'
# The grammar set lives in lib/domains.ps1 so the assets fingerprint and the
# build use the same list (a selection change must invalidate that domain).
$Selection = ''

# Python: the Windows console code page (cp1252 on the runners) cannot encode
# non-ASCII output, and apply-brand.py prints the Chinese product name, so it
# died with UnicodeEncodeError before writing anything. Set this here too rather
# than relying on the caller's environment.
$env:PYTHONUTF8 = '1'
$env:PYTHONIOENCODING = 'utf-8'

$script:Steps = [System.Collections.Generic.List[object]]::new()
$script:NativeExitCode = 0

function Write-Step {
    param([string] $Message)
    Write-Host ''
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Invoke-Native {
    param(
        [Parameter(Mandatory)][string] $Command,
        [string[]] $Arguments = @(),
        [string] $WorkingDirectory = '',
        [switch] $AllowFailure
    )
    if ($DryRun) {
        Write-Host "    [dry-run] $Command $($Arguments -join ' ')" -ForegroundColor DarkGray
        $script:NativeExitCode = 0
        return
    }
    $previous = $null
    if ($WorkingDirectory) {
        $previous = $PWD.Path
        Set-Location -LiteralPath $WorkingDirectory
    }
    # Native tools routinely write to stderr; Windows PowerShell 5.1 turns that
    # into an ErrorRecord, so relax -ErrorActionPreference for the call and let
    # the exit code decide success (the trap that would otherwise abort the build).
    $savedPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & $Command @Arguments
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $savedPreference
        if ($previous) { Set-Location -LiteralPath $previous }
    }
    # Report the status out of band; the command's own output stays on the host.
    $script:NativeExitCode = $code
    if ($code -ne 0 -and -not $AllowFailure) {
        throw "$Command $($Arguments -join ' ') failed with exit code $code"
    }
}

function Get-GitHead {
    param([string] $Directory)
    if (-not (Get-Command 'git' -ErrorAction SilentlyContinue)) { return 'unknown' }
    if (-not (Test-Path -LiteralPath (Join-Path $Directory '.git'))) { return 'unknown' }
    $savedPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $head = @(& git -C $Directory rev-parse HEAD 2>$null | Select-Object -First 1)
    } finally {
        $ErrorActionPreference = $savedPreference
    }
    if ($head.Count -gt 0 -and $head[0]) { return $head[0].ToString().Trim() }
    return 'unknown'
}

function Invoke-Step {
    param(
        [string] $Name,
        [scriptblock] $Body
    )
    Write-Step $Name
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    & $Body
    $watch.Stop()
    $script:Steps.Add([pscustomobject]@{
            Name    = $Name
            Seconds = [math]::Round($watch.Elapsed.TotalSeconds, 1)
        })
    Write-Host ("    {0} done in {1}s" -f $Name, [math]::Round($watch.Elapsed.TotalSeconds, 1)) -ForegroundColor DarkGray
}

function Get-PythonCommand {
    foreach ($candidate in @('python', 'python3')) {
        if (Get-Command $candidate -ErrorAction SilentlyContinue) { return $candidate }
    }
    throw 'python is required'
}

function Assert-Command {
    param([string] $Name)
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "$Name was not found on PATH; run scripts/ci/bootstrap-windows.ps1 first"
    }
}

function Get-DomainSummary {
    # One line that says what this run reused, for build-info.txt and the log.
    if (-not $script:DomainCacheRoot) { return 'cache=off (full build)' }
    $reused = 'none'
    if ($script:DomainReused.Count -gt 0) { $reused = $script:DomainReused -join ',' }
    $rebuilt = 'none'
    if ($script:DomainRebuilt.Count -gt 0) { $rebuilt = $script:DomainRebuilt -join ',' }
    return "reused=$reused rebuilt=$rebuilt"
}

$Python = Get-PythonCommand
$MuseStep = Join-Path $PSScriptRoot 'run_muse_step.py'

# Flutter/cargo/node may be installed but not exported (a developer machine) or
# exported by the workflow actions; discover both before the preflight.
Write-Step 'toolchain'
. (Join-Path $PSScriptRoot 'lib\toolchain.ps1')
. (Join-Path $PSScriptRoot 'lib\domains.ps1')
$toolchain = Resolve-MuseToolchain
if ($toolchain.FlutterHome) { Write-Host "    FLUTTER_HOME=$($toolchain.FlutterHome)" -ForegroundColor DarkGray }
else { Write-Host '    Flutter SDK not found; pass FLUTTER_HOME or install Flutter 3.27.x' -ForegroundColor Yellow }
$Selection = Get-MuseGrammarSelection

# --- domain cache: decide which parts of the build can be reused -------------
# Every input is committed content plus the toolchain, so a marker left by an
# earlier run is only trusted while its fingerprint still matches and the files
# it describes are actually on disk. Anything unexpected means "rebuild".
$script:DomainCacheRoot = Get-MuseDomainCacheRoot -Root $Root -DomainCacheDir $DomainCacheDir
$script:DomainFingerprints = [ordered]@{}
$script:DomainReused = [System.Collections.Generic.List[string]]::new()
$script:DomainRebuilt = [System.Collections.Generic.List[string]]::new()
$script:ReuseFlutterBuild = $false
$msvcVersion = ''
if ($toolchain.ContainsKey('MsvcLinker') -and $toolchain.MsvcLinker) {
    $toolchainParts = @($toolchain.MsvcLinker -split '\\')
    $msvcIndex = [Array]::IndexOf($toolchainParts, 'MSVC')
    if ($msvcIndex -ge 0 -and ($msvcIndex + 1) -lt $toolchainParts.Count) { $msvcVersion = $toolchainParts[$msvcIndex + 1] }
}

if ($script:DomainCacheRoot) {
    Write-Step 'domain cache'
    if ($ForceRebuild) {
        Write-Host '    forced: every domain is rebuilt' -ForegroundColor Yellow
    }
    $fingerprints = Get-MuseDomainFingerprints `
        -Root $Root `
        -CargoProfile $CargoProfile `
        -RustTarget @($RustTargets)[0] `
        -Selection $Selection `
        -MsvcVersion $msvcVersion
    foreach ($name in $fingerprints.Keys) { $script:DomainFingerprints[$name] = $fingerprints[$name] }

    foreach ($domain in @('codegen', 'assets', 'rust', 'flutter')) {
        $fingerprint = $script:DomainFingerprints[$domain]
        $reuse = $false
        if (-not $ForceRebuild) {
            $reuse = Test-MuseDomainReusable -Root $Root -Domain $domain -Fingerprint $fingerprint -CacheRoot $script:DomainCacheRoot
        }
        switch ($domain) {
            'codegen' { if ($reuse) { $SkipCodegen = $true } }
            'assets' { if ($reuse) { $SkipEngineAssets = $true } }
            'rust' { if ($reuse) { $SkipCoreBuild = $true } }
            'flutter' { if ($reuse) { $script:ReuseFlutterBuild = $true } }
        }
        if ($reuse) { $script:DomainReused.Add($domain) } else { $script:DomainRebuilt.Add($domain) }
        Write-Host ("    {0,-9} {1}  {2}" -f $domain, $(if ($reuse) { 'reuse  ' } else { 'rebuild' }), $fingerprint.Substring(0, 16)) -ForegroundColor $(if ($reuse) { 'Green' } else { 'DarkGray' })
    }
    if ($script:ReuseFlutterBuild) {
        Write-Host '    the AOT app build is reused; pack runs with --skip-app-build' -ForegroundColor DarkGray
    }
}

# --- 1. preflight ------------------------------------------------------------
Invoke-Step 'preflight' {
    if ($SkipPreflight) { Write-Host '    skipped' -ForegroundColor DarkGray; return }
    Assert-Command 'node'
    Assert-Command 'pnpm'
    Assert-Command 'cargo'
    Assert-Command 'flutter'
    $flutter = (& flutter --version | Select-Object -First 1 | Out-String).Trim()
    Write-Host "    flutter: $flutter"
    if ($flutter -notmatch '3\.27\.') {
        throw "the desktop packs require Flutter 3.27.x; found: $flutter"
    }
    if (-not (Test-Path -LiteralPath $VendorsDir)) {
        throw "vendors/ is missing; run scripts/ci/fetch-vendors.ps1"
    }
    & (Join-Path $PSScriptRoot 'fetch-vendors.ps1') -Root $Root -Verify -WithHarness
    if ($LASTEXITCODE -ne 0) {
        throw 'the vendor tree is incomplete; run scripts/ci/fetch-vendors.ps1 -WithHarness'
    }
    # @muse packages runs `pnpm run build:lib:host` inside the harness, which
    # needs its dependencies. Two fast checks here beat a WinError 267 forty
    # minutes into the build.
    $harness = Join-Path $VendorsDir 'deepseek-harness'
    if (-not (Test-Path -LiteralPath (Join-Path $harness 'package.json'))) {
        throw "vendors/deepseek-harness is missing; run scripts/ci/fetch-vendors.ps1 -WithHarness"
    }
    if (-not (Test-Path -LiteralPath (Join-Path $harness 'node_modules'))) {
        throw "vendors/deepseek-harness has no dependencies; run pnpm install --dir vendors/deepseek-harness"
    }
    & $Python $MuseStep info --root $Root
    if ($LASTEXITCODE -ne 0) { throw 'muse_windows.py could not resolve the workspace' }
}

function Invoke-BrandFiles {
    # apply-brand.py is cheap, idempotent, and the Flutter build needs the brand
    # assets, so it runs even when code generation itself is reused.
    $brand = Join-Path $ScriptsDir 'apply-brand.py'
    if (Test-Path -LiteralPath $brand) {
        Invoke-Native -Command $Python -Arguments @($brand) -WorkingDirectory $ScriptsDir | Out-Null
    }
}

# --- 2. generated Dart sources ----------------------------------------------
Invoke-Step 'code generation and brand files' {
    if ($SkipCodegen) {
        Write-Host '    reused (domain cache)' -ForegroundColor DarkGray
        Invoke-BrandFiles
        if ($script:DomainCacheRoot) {
            Write-MuseDomainMarker -Path (Join-Path $script:DomainCacheRoot 'codegen.json') -Domain 'codegen' `
                -Fingerprint $script:DomainFingerprints['codegen'] -Mode 'reused'
        }
        return
    }
    Invoke-Native -Command 'flutter' -Arguments @('pub', 'get') -WorkingDirectory $FlutterDir | Out-Null
    $generate = Join-Path $ClientDir 'frontend\scripts\code_generation\generate.cmd'
    if (-not (Test-Path -LiteralPath $generate)) { throw "code generation script not found: $generate" }
    # Quoted for cmd.exe so a workspace path with spaces still resolves.
    Invoke-Native -Command 'cmd.exe' -Arguments @('/c', "`"$generate`"") | Out-Null

    # generate.cmd ends with `cd`, so it always exits 0 and cannot report that
    # `dart run build_runner` failed inside it. No generated file is tracked in
    # the client repository either, so judge the step by what it produced.
    $sources = Get-GeneratedDartSources -FlutterDir $FlutterDir
    if ($sources.Count -eq 0) {
        Write-Host '    generate.cmd produced no generated sources; running build_runner directly' -ForegroundColor Yellow
        # Only the packages that declare build_runner can run it, and every step
        # is checked, unlike the batch script.
        foreach ($package in @($FlutterDir) + @(Get-ChildItem (Join-Path $FlutterDir 'packages') -Directory -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)) {
            $pubspec = Join-Path $package 'pubspec.yaml'
            if (-not (Test-Path -LiteralPath $pubspec)) { continue }
            if (-not (Select-String -LiteralPath $pubspec -Pattern 'build_runner' -Quiet)) { continue }
            Write-Host "      build_runner build in $(Split-Path -Leaf $package)" -ForegroundColor DarkGray
            Invoke-Native -Command 'flutter' -Arguments @('pub', 'get') -WorkingDirectory $package | Out-Null
            Invoke-Native -Command 'dart' -Arguments @('run', 'build_runner', 'build', '-d') -WorkingDirectory $package | Out-Null
        }
        $sources = Get-GeneratedDartSources -FlutterDir $FlutterDir
        if ($sources.Count -eq 0) {
            throw 'code generation produced no *.freezed.dart / *.g.dart; no generated Dart source is tracked, so the Flutter build cannot succeed'
        }
    }
    Write-Host "    generated sources: $($sources.Count) files under appflowy_flutter/lib" -ForegroundColor DarkGray

    Invoke-BrandFiles
    if ($script:DomainCacheRoot) {
        Write-MuseDomainMarker -Path (Join-Path $script:DomainCacheRoot 'codegen.json') -Domain 'codegen' `
            -Fingerprint $script:DomainFingerprints['codegen'] -Mode 'built' `
            -Outputs @(Get-MuseDomainOutputs -Root $Root -Domain 'codegen')
    }
}

# --- 3. bundled engines ------------------------------------------------------
Invoke-Step 'engine assets (Helix + open-file-viewer)' {
    if ($SkipEngineAssets) {
        Write-Host '    reused (domain cache)' -ForegroundColor DarkGray
        if ($script:DomainCacheRoot) {
            Write-MuseDomainMarker -Path (Join-Path $script:DomainCacheRoot 'assets.json') -Domain 'assets' `
                -Fingerprint $script:DomainFingerprints['assets'] -Mode 'reused'
        }
        return
    }
    if ($DryRun) {
        # This step rewrites assets/engines/** in place, so plan it instead of
        # half-running it: a partial run would drop the built grammar libraries.
        Write-Host '    [dry-run] would rebuild assets/engines/open-file-viewer' -ForegroundColor DarkGray
        Write-Host '              pnpm --dir vendors/open-file-viewer install --frozen-lockfile' -ForegroundColor DarkGray
        Write-Host '              esbuild ESM splitting -> viewer.js + lazy-*.js (+ pdf.js assets)' -ForegroundColor DarkGray
        Write-Host '    [dry-run] would rebuild assets/engines/helix' -ForegroundColor DarkGray
        Write-Host '              cargo build --release -p helix-term --bin hx  (HELIX_DISABLE_AUTO_GRAMMAR_BUILD=1)' -ForegroundColor DarkGray
        Write-Host ("              copy languages.toml + runtime/{{themes,queries}}, hx --grammar fetch/build ({0} languages)" -f @($Selection -split ',').Count) -ForegroundColor DarkGray
        Write-Host '              tar -cf runtime.tar -C assets/engines/helix runtime' -ForegroundColor DarkGray
        return
    }

    $viewerVendor = Join-Path $VendorsDir 'open-file-viewer'
    $helixVendor = Join-Path $VendorsDir 'helix'
    New-Item -ItemType Directory -Force -Path $ViewerAssetDir, $HelixAssetDir | Out-Null

    # open-file-viewer: the client bundle plus the pdf.js runtime the viewer needs.
    $pnpmLock = Join-Path $viewerVendor 'node_modules'
    if (-not (Test-Path -LiteralPath $pnpmLock)) {
        Invoke-Native -Command 'pnpm' -Arguments @('--dir', $viewerVendor, 'install', '--frozen-lockfile') -AllowFailure
        if ($script:NativeExitCode -ne 0) {
            Invoke-Native -Command 'pnpm' -Arguments @('--dir', $viewerVendor, 'install') | Out-Null
        }
    }
    $esbuild = Join-Path $viewerVendor 'node_modules\.bin\esbuild.cmd'
    if (-not (Test-Path -LiteralPath $esbuild)) { $esbuild = 'esbuild' }
    Get-ChildItem -LiteralPath $ViewerAssetDir -File -Filter 'lazy-*.js' -ErrorAction SilentlyContinue |
        Remove-Item -Force
    Invoke-Native -Command $esbuild -Arguments @(
        (Join-Path $FlutterDir 'tool\open_file_viewer\muse_viewer.ts'),
        '--bundle', '--format=esm', '--splitting', '--platform=browser', '--target=safari16',
        '--entry-names=viewer', '--chunk-names=lazy-[name]-[hash]',
        "--outdir=$ViewerAssetDir"
    ) -WorkingDirectory $viewerVendor | Out-Null
    Copy-Item -LiteralPath (Join-Path $FlutterDir 'tool\open_file_viewer\index.html') -Destination (Join-Path $ViewerAssetDir 'index.html') -Force
    Copy-Item -LiteralPath (Join-Path $FlutterDir 'tool\open_file_viewer\shell.css') -Destination (Join-Path $ViewerAssetDir 'shell.css') -Force
    Copy-Item -LiteralPath (Join-Path $viewerVendor 'packages\core\src\style.css') -Destination (Join-Path $ViewerAssetDir 'viewer.css') -Force
    $pdfjs = Join-Path $viewerVendor 'packages\core\node_modules\pdfjs-dist'
    if (Test-Path -LiteralPath $pdfjs) {
        Copy-Item -LiteralPath (Join-Path $pdfjs 'build\pdf.worker.mjs') -Destination (Join-Path $ViewerAssetDir 'pdf.worker.mjs') -Force
        foreach ($folder in @('cmaps', 'standard_fonts')) {
            $target = Join-Path $ViewerAssetDir $folder
            if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
            Copy-Item -LiteralPath (Join-Path $pdfjs $folder) -Destination $target -Recurse -Force
        }
    } else {
        Write-Host '    note: pdfjs-dist not found in the viewer vendor; the PDF worker will be missing' -ForegroundColor Yellow
    }

    # Helix: hx.exe first, then the runtime it needs, then the grammar libraries.
    $hx = Join-Path $HelixAssetDir 'hx.exe'
    if (-not (Test-Path -LiteralPath $hx)) {
        $env:HELIX_DISABLE_AUTO_GRAMMAR_BUILD = '1'
        Invoke-Native -Command 'cargo' -Arguments @('build', '--release', '-p', 'helix-term', '--bin', 'hx') -WorkingDirectory $helixVendor | Out-Null
        Remove-Item Env:HELIX_DISABLE_AUTO_GRAMMAR_BUILD -ErrorAction SilentlyContinue
        $built = Join-Path $helixVendor 'target\release\hx.exe'
        if (-not (Test-Path -LiteralPath $built)) { throw "hx.exe was not produced at $built" }
        Copy-Item -LiteralPath $built -Destination $hx -Force
    }
    $runtime = Join-Path $HelixAssetDir 'runtime'
    Remove-Item -LiteralPath $runtime -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force -Path (Join-Path $runtime 'grammars') | Out-Null
    Copy-Item -LiteralPath (Join-Path $helixVendor 'languages.toml') -Destination (Join-Path $runtime 'languages.toml') -Force
    foreach ($folder in @('themes', 'queries')) {
        Copy-Item -LiteralPath (Join-Path $helixVendor "runtime\$folder") -Destination (Join-Path $runtime $folder) -Recurse -Force
    }

    # Grammar libraries: Helix resolves its config from %APPDATA% on Windows, so
    # the "only this language set" filter goes into a throwaway APPDATA.
    $fakeAppData = Join-Path $env:TEMP ("helix-grammars-" + [guid]::NewGuid().ToString('N'))
    $configDir = Join-Path $fakeAppData 'helix'
    New-Item -ItemType Directory -Force -Path $configDir | Out-Null
    $only = (($Selection -split ',') | ForEach-Object { '"' + $_ + '"' }) -join ', '
    Set-Content -LiteralPath (Join-Path $configDir 'languages.toml') -Value "use-grammars = { only = [$only] }" -Encoding utf8
    $savedAppData = $env:APPDATA
    $savedRuntime = $env:HELIX_RUNTIME
    $savedManifest = $env:CARGO_MANIFEST_DIR
    try {
        $env:APPDATA = $fakeAppData
        $env:HELIX_RUNTIME = $runtime
        Remove-Item Env:CARGO_MANIFEST_DIR -ErrorAction SilentlyContinue
        & $hx --version
        Invoke-Native -Command $hx -Arguments @('--grammar', 'fetch') -AllowFailure | Out-Null
        Invoke-Native -Command $hx -Arguments @('--grammar', 'build') -AllowFailure | Out-Null
        $builtGrammars = Join-Path $configDir 'runtime\grammars'
        if (Test-Path -LiteralPath $builtGrammars) {
            $libraries = @(Get-ChildItem -LiteralPath $builtGrammars -File | Where-Object { $_.Extension -in '.dll', '.so', '.dylib' })
            foreach ($library in $libraries) {
                Copy-Item -LiteralPath $library.FullName -Destination (Join-Path $runtime 'grammars') -Force
            }
            Write-Host "    shipped $($libraries.Count) grammar libraries"
            if ($libraries.Count -eq 0) {
                Write-Host '    note: no grammar library was produced; Helix still opens files without syntax highlighting' -ForegroundColor Yellow
            }
        } else {
            Write-Host '    note: hx --grammar build produced nothing; syntax highlighting stays unbuilt' -ForegroundColor Yellow
        }
    } finally {
        $env:APPDATA = $savedAppData
        if ($savedRuntime) { $env:HELIX_RUNTIME = $savedRuntime } else { Remove-Item Env:HELIX_RUNTIME -ErrorAction SilentlyContinue }
        if ($savedManifest) { $env:CARGO_MANIFEST_DIR = $savedManifest }
        Remove-Item -LiteralPath $fakeAppData -Recurse -Force -ErrorAction SilentlyContinue
    }

    # runtime.tar is the fallback HelixInstall extracts when queries are missing.
    $runtimeTar = Join-Path $HelixAssetDir 'runtime.tar'
    Remove-Item -LiteralPath $runtimeTar -Force -ErrorAction SilentlyContinue
    Invoke-Native -Command 'tar' -Arguments @('-cf', $runtimeTar, '-C', $HelixAssetDir, 'runtime') | Out-Null

    foreach ($pair in @(
            @{ Name = 'helix'; Path = $HelixAssetDir },
            @{ Name = 'open-file-viewer'; Path = $ViewerAssetDir })) {
        if (Test-Path -LiteralPath $pair.Path) {
            $stats = Get-ChildItem -LiteralPath $pair.Path -Recurse -File | Measure-Object -Property Length -Sum
            Write-Host ("    {0,-18} {1} files, {2} MB" -f $pair.Name, $stats.Count, [math]::Round($stats.Sum / 1MB, 1))
        }
    }

    if ($script:DomainCacheRoot) {
        Write-MuseDomainMarker -Path (Join-Path $script:DomainCacheRoot 'assets.json') -Domain 'assets' `
            -Fingerprint $script:DomainFingerprints['assets'] -Mode 'built' `
            -Outputs @(Get-MuseDomainOutputs -Root $Root -Domain 'assets')
    }
}

# --- 4. Rust core ------------------------------------------------------------
Invoke-Step 'rust core (cargo make)' {
    if ($SkipCoreBuild) {
        Write-Host '    reused (domain cache)' -ForegroundColor DarkGray
        if ($script:DomainCacheRoot) {
            Write-MuseDomainMarker -Path (Join-Path $script:DomainCacheRoot 'rust.json') -Domain 'rust' `
                -Fingerprint $script:DomainFingerprints['rust'] -Mode 'reused'
        }
        return
    }
    Assert-Command 'rustup'
    # frontend/ carries rust-toolchain.toml, so add the targets to the channel
    # the core build actually uses instead of the machine default.
    $toolchainDir = Join-Path $ClientDir 'frontend'
    if (-not (Test-Path -LiteralPath $toolchainDir)) { $toolchainDir = $Root }
    foreach ($target in $RustTargets) {
        Invoke-Native -Command 'rustup' -Arguments @('target', 'add', $target) -WorkingDirectory $toolchainDir | Out-Null
    }
    # The Dart protobuf sources under appflowy_backend are written by this step's
    # cargo build scripts (flowy_codegen::protobuf_file::dart_gen), yet they are
    # tracked by neither git nor target/, and those build scripts declare no
    # rerun-if-changed. A rust cache restored without them therefore leaves cargo
    # convinced every codegen crate is fresh, the Dart tree never comes back, and
    # Flutter then fails on types that only exist there such as SelectOptionPB -
    # run 35589741037 hit exactly that combination (codegen missed because client
    # Dart changed, rust was reused). Touching the scripts dirties their packages
    # and only moves mtimes, so the artifacts stay byte-identical.
    $dartProtobuf = Join-Path $FlutterDir 'packages\appflowy_backend\lib\protobuf'
    $protobufProbe = Join-Path $dartProtobuf 'flowy-database2\select_option_entities.pb.dart'
    if (-not (Test-Path -LiteralPath $protobufProbe)) {
        Write-Host '    Dart protobuf sources are absent; forcing the codegen build scripts to re-run' -ForegroundColor Yellow
        $codegenScripts = @(Get-ChildItem -LiteralPath (Join-Path $ClientDir 'frontend\rust-lib') -Recurse -Filter 'build.rs' -File -ErrorAction SilentlyContinue)
        foreach ($codegenScript in $codegenScripts) {
            [System.IO.File]::SetLastWriteTimeUtc($codegenScript.FullName, [DateTime]::UtcNow)
        }
        Write-Host ("    touched {0} build scripts" -f $codegenScripts.Count) -ForegroundColor DarkGray
    }
    Invoke-Native -Command $Python -Arguments @($MuseStep, 'core', '--root', $Root, '--cargo-profile', $CargoProfile) | Out-Null
    if (-not (Test-Path -LiteralPath $protobufProbe)) {
        throw "the Rust step did not write the Dart protobuf sources under $dartProtobuf; Flutter cannot resolve types such as SelectOptionPB without them"
    }
    if ($script:DomainCacheRoot) {
        # Symbols are the one part of target/ that nothing reads again, so they
        # never travel through the cache.
        Remove-MuseRustDebugSymbols -Root $Root
        Write-MuseDomainMarker -Path (Join-Path $script:DomainCacheRoot 'rust.json') -Domain 'rust' `
            -Fingerprint $script:DomainFingerprints['rust'] -Mode 'built' `
            -Outputs @(Get-MuseDomainOutputs -Root $Root -Domain 'rust')
    }
}

# --- 5. @muse packages -------------------------------------------------------
Invoke-Step '@muse packages' {
    if ($SkipPackages) { Write-Host '    skipped' -ForegroundColor DarkGray; return }
    $arguments = @($MuseStep, 'packages', '--root', $Root)
    if ($SkipTests) { $arguments += '--skip-tests' }
    Invoke-Native -Command $Python -Arguments $arguments | Out-Null
}

# --- 6. packaged Node runtime ------------------------------------------------
Invoke-Step 'muse closure' {
    if ($SkipClosure) { Write-Host '    skipped' -ForegroundColor DarkGray; return }
    $arguments = @((Join-Path $ScriptsDir 'build-muse-closure.py'))
    if (-not $RebuildClosure) { $arguments += '--skip-pack' }
    Invoke-Native -Command $Python -Arguments $arguments -WorkingDirectory $ScriptsDir | Out-Null
}

# --- 7. Flutter build + portable tree + zip + installer ----------------------
Invoke-Step 'pack windows client' {
    $arguments = @((Join-Path $ScriptsDir 'pack-windows-client.py'), '--skip-core-build', '--skip-packages')
    if ($Profile -eq 'debug') { $arguments += '--debug' }
    if ($SkipTests) { $arguments += '--skip-tests' }
    if ($SkipZip) { $arguments += '--skip-zip' }
    if ($SkipInstaller) { $arguments += '--skip-installer' }
    # The Flutter AOT build is the slowest part of this step; when its domain is
    # reused the packaging library only copies the already built bundle.
    if ($script:ReuseFlutterBuild) { $arguments += '--skip-app-build' }

    # Visual Studio 18's MSVC 14.51 promotes the /await deprecation to an error.
    # The C++/WinRT plugins permission_handler_windows and webview_windows include
    # <experimental/coroutine>, so they fail with:
    #
    #   error C2338: static assertion failed: 'error STL1011: The /await compiler
    #   option, <experimental/coroutine>, ... are deprecated by Microsoft and will
    #   be REMOVED SOON. ... You can define
    #   _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS to suppress this
    #   error for now.'
    #
    # Those plugins come from pub.dev, so instead of patching them the define is
    # handed to the compiler through CXXFLAGS, which CMake uses to initialise
    # CMAKE_CXX_FLAGS (it has to be set before the first configure, which is why
    # it lives here rather than in bootstrap).
    $savedCxxFlags = $env:CXXFLAGS
    $silence = '/D_SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS'
    if ($savedCxxFlags) { $env:CXXFLAGS = "$savedCxxFlags $silence" } else { $env:CXXFLAGS = $silence }
    try {
        Invoke-Native -Command $Python -Arguments $arguments | Out-Null
    } finally {
        if ($savedCxxFlags) { $env:CXXFLAGS = $savedCxxFlags } else { Remove-Item Env:CXXFLAGS -ErrorAction SilentlyContinue }
    }

    # Only a run that really built the app may claim the flutter domain: the
    # marker is what lets the next run skip the AOT build.
    if ($script:DomainCacheRoot -and -not $script:ReuseFlutterBuild) {
        Write-MuseDomainMarker -Path (Join-Path $script:DomainCacheRoot 'flutter.json') -Domain 'flutter' `
            -Fingerprint $script:DomainFingerprints['flutter'] -Mode 'built' `
            -Outputs @(Get-MuseDomainOutputs -Root $Root -Domain 'flutter')
    }
}

# --- 8. verification ---------------------------------------------------------
Invoke-Step 'verify portable build' {
    if ($SkipVerify) { Write-Host '    skipped' -ForegroundColor DarkGray; return }
    $verify = Join-Path $ScriptsDir 'verify-windows-portable.py'
    if (-not (Test-Path -LiteralPath $verify)) {
        Write-Host '    verify-windows-portable.py not found; skipping' -ForegroundColor Yellow
        return
    }
    Invoke-Native -Command $Python -Arguments @($verify) -WorkingDirectory $ScriptsDir | Out-Null
}

# --- 9. first-interactive performance gates ---------------------------------
Invoke-Step 'first-interactive performance gates' {
    # These are release acceptance gates, not the broad Dart/Rust unit suites.
    # Keep them enabled when -SkipTests is used by the regular Windows workflow.
    if ($SkipPerformanceTests) {
        Write-Host '    skipped' -ForegroundColor DarkGray
        return
    }
    $runner = Join-Path $FlutterDir 'tool\performance\run_first_interactive_tests.ps1'
    if (-not (Test-Path -LiteralPath $runner)) {
        throw "Performance gate runner was not found: $runner"
    }
    $pwsh = Join-Path $PSHOME 'pwsh.exe'
    if (-not (Test-Path -LiteralPath $pwsh)) { $pwsh = 'pwsh' }
    Invoke-Native -Command $pwsh -Arguments @(
        '-NoProfile',
        '-File', $runner,
        '-Flutter', 'flutter',
        '-HelixP95Ms', "$HelixTtfiP95Ms",
        '-ViewerP95Ms', "$ViewerTtfiP95Ms",
        '-Iterations', "$PerformanceIterations"
    ) | Out-Null
}

# --- 10. artifacts -----------------------------------------------------------
Invoke-Step 'artifacts' {
    if ($DryRun) {
        Write-Host "    [dry-run] would write SHA256SUMS.txt and build-info.txt under $OutDir" -ForegroundColor DarkGray
        return
    }
    if (-not (Test-Path -LiteralPath $OutDir)) {
        Write-Host "    no output directory at $OutDir" -ForegroundColor Yellow
        return
    }
    $files = @(Get-ChildItem -LiteralPath $OutDir -File | Sort-Object Name)
    $lines = foreach ($file in $files) {
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
        "{0}  {1}" -f $hash, $file.Name
    }
    if ($lines) {
        Set-Content -LiteralPath (Join-Path $OutDir 'SHA256SUMS.txt') -Value ($lines -join "`n") -Encoding ascii
    }
    $info = @(
        "profile:        $Profile",
        "cargo profile:  $CargoProfile",
        "rust targets:   $($RustTargets -join ', ')",
        "repository:     $(Get-GitHead -Directory $Root)",
        "client:         $(Get-GitHead -Directory $ClientDir)",
        "domains:        $(Get-DomainSummary)",
        "built at:       $([DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss')) UTC"
    )
    Set-Content -LiteralPath (Join-Path $OutDir 'build-info.txt') -Value ($info -join "`n") -Encoding ascii
    Write-Host ''
    foreach ($file in @(Get-ChildItem -LiteralPath $OutDir | Sort-Object Name)) {
        if ($file.PSIsContainer) {
            Write-Host ("  {0,-34} dir" -f $file.Name)
        } else {
            Write-Host ("  {0,-34} {1} MB" -f $file.Name, [math]::Round($file.Length / 1MB, 1))
        }
    }
}

Write-Host ''
Write-Host 'build summary' -ForegroundColor Cyan
Write-Host "  domains: $(Get-DomainSummary)" -ForegroundColor DarkGray
foreach ($step in $script:Steps) {
    Write-Host ("  {0,-36} {1,7}s" -f $step.Name, $step.Seconds)
}
if ($DryRun) {
    Write-Host ''
    Write-Host 'dry run: nothing was executed' -ForegroundColor Yellow
    exit 0
}
Write-Host ''
Write-Host "artifacts: $OutDir" -ForegroundColor Green
