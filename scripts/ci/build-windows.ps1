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
  9. artifacts    dist/windows/* plus SHA256SUMS.txt and build-info.txt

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
$Selection = 'dart,rust,json,toml,markdown,markdown_inline,comment,javascript,typescript,tsx,css,html,yaml,python,bash,c,cpp,go,xml,sql,ini,diff,lua'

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

function Get-GeneratedDartSources {
    <#
    The Dart sources build_runner produces (freezed, json_serializable, ...).
    None of them are tracked in the client repository, so on a clean checkout
    their absence means code generation did nothing. The app's own lib/ is the
    decisive scope: the Flutter build needs those files, and only the
    appflowy_flutter package generates them.
    #>
    param([string] $Path = '')
    if (-not $Path) { $Path = Join-Path $FlutterDir 'lib' }
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    # Filter by name instead of -Include: Windows PowerShell 5.1 silently ignores
    # -Include when it is combined with -LiteralPath, which made this count every
    # file under lib/ there while PowerShell 7 counted only generated sources.
    return @(
        Get-ChildItem -LiteralPath $Path -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object {
                $_.FullName -notmatch '\\\.dart_tool\\|\\build\\' -and
                ($_.Name -like '*.freezed.dart' -or $_.Name -like '*.g.dart')
            }
    )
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

$Python = Get-PythonCommand
$MuseStep = Join-Path $PSScriptRoot 'run_muse_step.py'

# Flutter/cargo/node may be installed but not exported (a developer machine) or
# exported by the workflow actions; discover both before the preflight.
Write-Step 'toolchain'
. (Join-Path $PSScriptRoot 'lib\toolchain.ps1')
$toolchain = Resolve-MuseToolchain
if ($toolchain.FlutterHome) { Write-Host "    FLUTTER_HOME=$($toolchain.FlutterHome)" -ForegroundColor DarkGray }
else { Write-Host '    Flutter SDK not found; pass FLUTTER_HOME or install Flutter 3.27.x' -ForegroundColor Yellow }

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

# --- 2. generated Dart sources ----------------------------------------------
Invoke-Step 'code generation and brand files' {
    if ($SkipCodegen) { Write-Host '    skipped' -ForegroundColor DarkGray; return }
    Invoke-Native -Command 'flutter' -Arguments @('pub', 'get') -WorkingDirectory $FlutterDir | Out-Null
    $generate = Join-Path $ClientDir 'frontend\scripts\code_generation\generate.cmd'
    if (-not (Test-Path -LiteralPath $generate)) { throw "code generation script not found: $generate" }
    # Quoted for cmd.exe so a workspace path with spaces still resolves.
    Invoke-Native -Command 'cmd.exe' -Arguments @('/c', "`"$generate`"") | Out-Null

    # generate.cmd ends with `cd`, so it always exits 0 and cannot report that
    # `dart run build_runner` failed inside it. No generated file is tracked in
    # the client repository either, so judge the step by what it produced.
    $sources = Get-GeneratedDartSources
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
        $sources = Get-GeneratedDartSources
        if ($sources.Count -eq 0) {
            throw 'code generation produced no *.freezed.dart / *.g.dart; no generated Dart source is tracked, so the Flutter build cannot succeed'
        }
    }
    Write-Host "    generated sources: $($sources.Count) files under appflowy_flutter/lib" -ForegroundColor DarkGray

    $brand = Join-Path $ScriptsDir 'apply-brand.py'
    if (Test-Path -LiteralPath $brand) {
        Invoke-Native -Command $Python -Arguments @($brand) -WorkingDirectory $ScriptsDir | Out-Null
    }
}

# --- 3. bundled engines ------------------------------------------------------
Invoke-Step 'engine assets (Helix + open-file-viewer)' {
    if ($SkipEngineAssets) { Write-Host '    skipped' -ForegroundColor DarkGray; return }
    if ($DryRun) {
        # This step rewrites assets/engines/** in place, so plan it instead of
        # half-running it: a partial run would drop the built grammar libraries.
        Write-Host '    [dry-run] would rebuild assets/engines/open-file-viewer' -ForegroundColor DarkGray
        Write-Host '              pnpm --dir vendors/open-file-viewer install --frozen-lockfile' -ForegroundColor DarkGray
        Write-Host '              esbuild tool/open_file_viewer/muse_viewer.ts -> viewer.js (+ pdf.js assets)' -ForegroundColor DarkGray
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
    Invoke-Native -Command $esbuild -Arguments @(
        (Join-Path $FlutterDir 'tool\open_file_viewer\muse_viewer.ts'),
        '--bundle', '--format=iife', '--platform=browser', '--target=safari16',
        "--outfile=$ViewerAssetDir\viewer.js"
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
}

# --- 4. Rust core ------------------------------------------------------------
Invoke-Step 'rust core (cargo make)' {
    if ($SkipCoreBuild) { Write-Host '    skipped' -ForegroundColor DarkGray; return }
    Assert-Command 'rustup'
    # frontend/ carries rust-toolchain.toml, so add the targets to the channel
    # the core build actually uses instead of the machine default.
    $toolchainDir = Join-Path $ClientDir 'frontend'
    if (-not (Test-Path -LiteralPath $toolchainDir)) { $toolchainDir = $Root }
    foreach ($target in $RustTargets) {
        Invoke-Native -Command 'rustup' -Arguments @('target', 'add', $target) -WorkingDirectory $toolchainDir | Out-Null
    }
    Invoke-Native -Command $Python -Arguments @($MuseStep, 'core', '--root', $Root, '--cargo-profile', $CargoProfile) | Out-Null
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

# --- 9. artifacts ------------------------------------------------------------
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
