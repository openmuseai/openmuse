#!/usr/bin/env pwsh
<#
.SYNOPSIS
Prepare a Windows machine (or a GitHub windows-latest runner) for the build.

.DESCRIPTION
The workflow stays thin: it checks the repository out, installs Rust / Flutter /
Node with the official actions, and then calls this script and build-windows.ps1.
Everything project specific lives here and in build-windows.ps1, so the build can
be reproduced on any Windows box and the CI vendor can be swapped later.

What it does:
  * verifies the hard requirements (64-bit Windows, Visual Studio C++ tools,
    Python, git, tar, Node, pnpm, Flutter 3.27.x, cargo)
  * adds the requested rustup targets (cross-compilation targets included)
  * installs cargo-make, which drives the Rust core build
  * exports FLUTTER_HOME so the packaging scripts pick the right SDK
  * materializes vendors/ via fetch-vendors.ps1 (unless -SkipVendors)

.EXAMPLE
pwsh scripts/ci/bootstrap-windows.ps1
pwsh scripts/ci/bootstrap-windows.ps1 -RustTargets x86_64-pc-windows-msvc,aarch64-pc-windows-msvc
#>
[CmdletBinding()]
param(
    [string] $Root = '',
    # rustup targets to install; the first one is the target the client builds for.
    [string[]] $RustTargets = @('x86_64-pc-windows-msvc'),
    [string] $CargoMakeVersion = '0.37.18',
    [string] $PnpmVersion = '11.7.0',
    [ValidateSet('20', '22', '24')][string] $NodeMajor = '24',
    [switch] $SkipVendors,
    [switch] $SkipHarness,
    [switch] $SkipVisualStudio,
    [switch] $SkipCargoMake,
    [switch] $SkipFlutterCheck
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$PSNativeCommandUseErrorActionPreference = $false

if ([string]::IsNullOrWhiteSpace($Root)) {
    $Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
}
$Root = (Resolve-Path -LiteralPath $Root).Path

$script:Problems = [System.Collections.Generic.List[string]]::new()
$script:Report = [System.Collections.Generic.List[object]]::new()
$script:NativeExitCode = 0

function Write-Step {
    param([string] $Message)
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Add-Report {
    param([string] $Name, [string] $Value, [bool] $Ok = $true)
    $script:Report.Add([pscustomobject]@{ Name = $Name; Value = $Value; Ok = $Ok })
    $colour = if ($Ok) { 'Green' } else { 'Red' }
    Write-Host ("  {0,-16} {1}" -f $Name, $Value) -ForegroundColor $colour
}

function Add-Problem {
    param([string] $Message)
    $script:Problems.Add($Message)
    Write-Host "  ! $Message" -ForegroundColor Red
}

function Invoke-NativeStream {
    <#
    Run a native tool and merge stderr without letting it terminate the script.
    Windows PowerShell 5.1 turns redirected stderr into an ErrorRecord, which
    -ErrorActionPreference Stop would treat as fatal, so relax it for the call.
    #>
    param(
        [Parameter(Mandatory)][string] $Command,
        [string[]] $Arguments = @(),
        [int] $Tail = 0
    )
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $Command @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $saved
    }
    $lines = @($output | ForEach-Object { $_.ToString() })
    if ($Tail -gt 0) { $lines = @($lines | Select-Object -Last $Tail) }
    return @{ Code = $code; Lines = $lines }
}

function Get-Version {
    <#
    Return the first output line of a --version probe, or $null when the tool is
    missing, exits non-zero, or answers with something that is not a version.

    The pattern matters: `cargo make --version` on a machine without cargo-make
    prints 'error: no such command: `make`' and still writes it where a naive
    reader would take it for a version.
    #>
    param(
        [string] $Command,
        [string[]] $Arguments = @('--version'),
        [string] $ValidatePattern = ''
    )
    $found = Get-Command $Command -ErrorAction SilentlyContinue
    if (-not $found) { return $null }
    try {
        $result = Invoke-NativeStream -Command $Command -Arguments $Arguments
        if ($result.Code -ne 0) { return $null }
        $first = @($result.Lines | Where-Object { $_ -and $_.Trim() } | Select-Object -First 1)
        if ($first.Count -eq 0) { return $null }
        $value = $first[0].Trim()
        if ($ValidatePattern -and $value -notmatch $ValidatePattern) { return $null }
        return $value
    } catch {
        return $null
    }
}

Write-Step "environment ($([System.Environment]::OSVersion.VersionString))"
. (Join-Path $PSScriptRoot 'lib\toolchain.ps1')
$toolchain = Resolve-MuseToolchain
if (-not [System.Environment]::Is64BitOperatingSystem) {
    Add-Problem 'a 64-bit Windows host is required'
} else {
    Add-Report 'os' "$([System.Environment]::OSVersion.VersionString), 64-bit" $true
}

# --- Visual Studio C++ tools (vcvars64.bat drives the Rust/CMake build) ------
$programFilesX86 = ${env:ProgramFiles(x86)}
if ([string]::IsNullOrWhiteSpace($programFilesX86)) { $programFilesX86 = 'C:\Program Files (x86)' }
$vswhere = Join-Path $programFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere)) {
    Add-Problem "vswhere.exe not found under $programFilesX86; install Visual Studio with the Desktop C++ workload"
} else {
    $install = (& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1)
    $vcvars = if ($install) { Join-Path $install.Trim() 'VC\Auxiliary\Build\vcvars64.bat' } else { $null }
    if ($vcvars -and (Test-Path -LiteralPath $vcvars)) {
        Add-Report 'visual studio' "$($install.Trim())" $true
    } else {
        Add-Problem 'Visual Studio C++ tools (Microsoft.VisualStudio.Component.VC.Tools.x86.x64) are missing'
    }
}

# --- python / git / tar ------------------------------------------------------
$python = $null
foreach ($candidate in @('python', 'python3')) {
    $python = Get-Version -Command $candidate
    if ($python) { break }
}
if ($python) { Add-Report 'python' $python } else { Add-Problem 'python is required (3.10+)' }

$git = Get-Version -Command 'git'
if ($git) { Add-Report 'git' $git } else { Add-Problem 'git is required' }
if (Get-Command 'tar' -ErrorAction SilentlyContinue) { Add-Report 'tar' 'present' } else { Add-Problem 'tar is required (bsdtar ships with Windows 10+)' }

# --- cargo / rustup ----------------------------------------------------------
$cargo = Get-Version -Command 'cargo'
if ($cargo) {
    Add-Report 'cargo' $cargo
} else {
    Add-Problem 'cargo is missing; install Rust (rustup) or add the toolchain action'
}
$rustup = Get-Command 'rustup' -ErrorAction SilentlyContinue
if ($cargo -and $rustup) {
    Write-Step "rust targets: $($RustTargets -join ', ')"
    # Run from frontend/, whose rust-toolchain.toml pins the channel the core
    # build actually uses, so the target lands on that toolchain.
    $toolchainDir = Join-Path $Root 'frontend\client\frontend'
    if (-not (Test-Path -LiteralPath $toolchainDir)) { $toolchainDir = $Root }
    $previous = $PWD.Path
    Set-Location -LiteralPath $toolchainDir
    try {
        foreach ($target in $RustTargets) {
            $result = Invoke-NativeStream -Command 'rustup' -Arguments @('target', 'add', $target)
            $result.Lines | Select-Object -Last 2 | ForEach-Object { "  $_" }
            if ($result.Code -ne 0) {
                Add-Problem "rustup target add $target failed (for cross-compilation targets also install the matching linker)"
            } else {
                Add-Report 'rust target' $target $true
            }
        }
    } finally {
        Set-Location -LiteralPath $previous
    }
}

# --- cargo-make --------------------------------------------------------------
if (-not $SkipCargoMake) {
    $cargoMake = Get-Version -Command 'cargo-make' -Arguments @('--version') -ValidatePattern '^cargo-make\s+\d'
    if (-not $cargoMake) {
        $cargoMake = Get-Version -Command 'cargo' -Arguments @('make', '--version') -ValidatePattern '^cargo-make\s+\d'
    }
    if ($cargoMake) {
        # Makefile.toml drives the build; any 0.37.x works, so only report a
        # mismatch instead of forcing a reinstall over a working tool.
        if ($cargoMake -match [regex]::Escape($CargoMakeVersion)) {
            Add-Report 'cargo-make' $cargoMake
        } else {
            Add-Report 'cargo-make' "$cargoMake (pin: $CargoMakeVersion)" $true
            Write-Host "  note: $cargoMake is installed; the build is verified with $CargoMakeVersion" -ForegroundColor Yellow
        }
    } elseif ($cargo) {
        Write-Step "installing cargo-make $CargoMakeVersion"
        $attempts = @(
            @{ Arguments = @('install', 'cargo-make', '--version', $CargoMakeVersion, '--locked'); Note = '' },
            # An old crate can fail to resolve its lockfile against a new rustc.
            @{ Arguments = @('install', 'cargo-make', '--version', $CargoMakeVersion); Note = '--locked failed; retrying without it' },
            # ... and can fail to compile against one. Any 0.37.x drives Makefile.toml.
            @{ Arguments = @('install', 'cargo-make', '--version', '^0.37'); Note = "$CargoMakeVersion failed to build; retrying with the newest 0.37.x" }
        )
        foreach ($attempt in $attempts) {
            if ($attempt.Note) { Write-Host "  note: $($attempt.Note)" -ForegroundColor Yellow }
            $result = Invoke-NativeStream -Command 'cargo' -Arguments $attempt.Arguments -Tail 5
            $result.Lines | ForEach-Object { "  $_" }
            $installed = Get-Version -Command 'cargo-make' -Arguments @('--version') -ValidatePattern '^cargo-make\s+\d'
            if (-not $installed) {
                $installed = Get-Version -Command 'cargo' -Arguments @('make', '--version') -ValidatePattern '^cargo-make\s+\d'
            }
            if ($installed) { break }
        }
        if ($installed) {
            Add-Report 'cargo-make' "$installed (installed)" $true
        } else {
            Add-Problem "could not install a usable cargo-make (tried $CargoMakeVersion and ^0.37)"
        }
    }
}

# --- node / pnpm -------------------------------------------------------------
$node = Get-Version -Command 'node'
if ($node) {
    if ($node -notmatch "v$NodeMajor\.") {
        Write-Host "  note: node $node is installed; the build is verified with node v$NodeMajor" -ForegroundColor Yellow
    }
    Add-Report 'node' $node
} else {
    Add-Problem "node is required (v$NodeMajor)"
}
$pnpm = Get-Version -Command 'pnpm'
if (-not $pnpm) {
    if (Get-Command 'npm' -ErrorAction SilentlyContinue) {
        Write-Step "installing pnpm $PnpmVersion"
        $result = Invoke-NativeStream -Command 'npm' -Arguments @('install', '--global', "pnpm@$PnpmVersion") -Tail 3
        $result.Lines | ForEach-Object { "  $_" }
        $pnpm = Get-Version -Command 'pnpm'
    }
}
if ($pnpm) {
    if ($pnpm -match [regex]::Escape($PnpmVersion)) {
        Add-Report 'pnpm' $pnpm
    } else {
        Add-Report 'pnpm' "$pnpm (pin: $PnpmVersion)" $true
        Write-Host "  note: pnpm $pnpm is installed; the closure build is verified with $PnpmVersion" -ForegroundColor Yellow
    }
} else {
    Add-Problem "pnpm is required (npm install --global pnpm@$PnpmVersion)"
}

# --- flutter -----------------------------------------------------------------
if (-not $SkipFlutterCheck) {
    $flutter = Get-Version -Command 'flutter'
    if ($flutter) {
        if ($flutter -match '3\.27\.') {
            Add-Report 'flutter' $flutter
        } else {
            Add-Problem "the desktop packs require Flutter 3.27.x; found $flutter"
        }
    } else {
        Add-Problem 'flutter is missing; install Flutter 3.27.4 or let the workflow action do it'
    }
    if ($toolchain.FlutterHome) {
        Write-Host "  FLUTTER_HOME=$($toolchain.FlutterHome)" -ForegroundColor DarkGray
    }
}

# --- visual studio detection + flutter's Visual Studio 18 generator -----------
# `flutter build windows` maps the major version of the detected Visual Studio
# onto a CMake generator
# (packages/flutter_tools/lib/src/windows/visual_studio.dart, `cmakeGenerator`).
# Flutter 3.27.4 predates Visual Studio 18 (2026), so its switch is:
#
#   17 => 'Visual Studio 17 2022',
#   _  => 'Visual Studio 16 2019',
#
# while the windows-latest image now ships Visual Studio 18 Enterprise as its
# only instance. Flutter therefore asks CMake for a generator that cannot exist
# on the machine and the build dies with:
#
#   CMake Error at CMakeLists.txt:2 (project): Generator Visual Studio 16 2019
#   could not find any instance of Visual Studio.
#
# This is not specific to this project: `flutter create` followed by `flutter
# build windows` fails the same way on that image. Add the missing case and force
# Flutter to rebuild its tools snapshot, which is exactly how the development
# machine used for this pipeline is set up. The edit is idempotent, so a Flutter
# that already knows about 18 is left untouched.
function Get-FlutterHome {
    if ($env:FLUTTER_ROOT -and (Test-Path -LiteralPath (Join-Path $env:FLUTTER_ROOT 'bin\flutter.bat'))) {
        return $env:FLUTTER_ROOT
    }
    $command = Get-Command flutter -ErrorAction SilentlyContinue
    if ($command) {
        # <flutter>\bin\flutter.bat -> <flutter>
        return (Split-Path -Parent (Split-Path -Parent $command.Source))
    }
    return ''
}

if (-not $SkipVisualStudio) {
    Write-Step 'visual studio detection'

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path -LiteralPath $vswhere)) {
        Add-Problem "vswhere.exe not found at $vswhere; flutter cannot detect Visual Studio"
    } else {
        $components = @(
            'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
            'Microsoft.VisualStudio.Component.VC.CMake.Project'
        )
        foreach ($component in $components) {
            $shortName = 'vs ' + ($component -replace '^Microsoft\.VisualStudio\.Component\.', '')
            $found = @(& $vswhere '-latest' '-products' '*' '-requires' $component '-property' 'installationPath' 2>$null | Where-Object { $_ })
            if ($found.Count -gt 0) {
                Add-Report $shortName 'present'
            } else {
                # Informational: without both components flutter reports no usable
                # installation, but the build only needs a generator, which the
                # fallback query still provides.
                Add-Report $shortName 'missing' $false
            }
        }

        $installPath = @(& $vswhere '-latest' '-products' '*' '-property' 'installationPath' 2>$null | Where-Object { $_ })
        $installVersion = @(& $vswhere '-latest' '-products' '*' '-property' 'installationVersion' 2>$null | Where-Object { $_ })
        if ($installPath.Count -gt 0) {
            $versionText = if ($installVersion.Count -gt 0) { $installVersion[0].Trim() } else { 'unknown version' }
            Add-Report 'visual studio' "$($installPath[0].Trim()) ($versionText)"
        } else {
            Add-Problem 'vswhere found no Visual Studio installation'
        }
    }

    $flutterHome = Get-FlutterHome
    $toolsFile = ''
    if ($flutterHome) { $toolsFile = Join-Path $flutterHome 'packages\flutter_tools\lib\src\windows\visual_studio.dart' }
    if (-not $toolsFile -or -not (Test-Path -LiteralPath $toolsFile)) {
        Write-Host '  flutter tools source not found; skipping the CMake generator check' -ForegroundColor DarkGray
    } else {
        $text = [System.IO.File]::ReadAllText($toolsFile)
        if ($text -match '18\s*=>') {
            Add-Report 'cmake generator' 'knows Visual Studio 18'
        } else {
            $anchor = "      17 => 'Visual Studio 17 2022',"
            if (-not $text.Contains($anchor)) {
                Add-Problem "unexpected cmakeGenerator shape in $toolsFile; expected the Visual Studio 17 case"
            } else {
                $newline = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
                $patched = $text.Replace($anchor, "      18 => 'Visual Studio 18 2026'," + $newline + $anchor)
                [System.IO.File]::WriteAllText($toolsFile, $patched, (New-Object System.Text.UTF8Encoding($false)))

                # Flutter only rebuilds its tools snapshot when the stamp is
                # missing or stale, so drop the stamp and let the next invocation
                # recompile from the patched source.
                $stamp = Join-Path $flutterHome 'bin\cache\flutter_tools.stamp'
                $snapshot = Join-Path $flutterHome 'bin\cache\flutter_tools.snapshot'
                if (Test-Path -LiteralPath $stamp) { Remove-Item -LiteralPath $stamp -Force }
                $rebuild = Invoke-NativeStream -Command (Join-Path $flutterHome 'bin\flutter.bat') -Arguments @('--version') -Tail 6

                $sourceTime = (Get-Item -LiteralPath $toolsFile).LastWriteTime
                $snapshotTime = if (Test-Path -LiteralPath $snapshot) { (Get-Item -LiteralPath $snapshot).LastWriteTime } else { [datetime]::MinValue }
                if ($snapshotTime -gt $sourceTime) {
                    Add-Report 'cmake generator' 'added Visual Studio 18 and rebuilt the tools snapshot'
                } else {
                    foreach ($line in $rebuild.Lines) { Write-Host "    $line" -ForegroundColor DarkGray }
                    Add-Problem "patched $toolsFile but the flutter tools snapshot was not rebuilt (exit code $($rebuild.Code)); the old generator map is still in use"
                }
            }
        }
    }
} else {
    Write-Host '  visual studio checks skipped' -ForegroundColor DarkGray
}

# --- vendors -----------------------------------------------------------------
if (-not $SkipVendors) {
    Write-Step 'vendors'
    # -WithHarness: 'build @muse packages' compiles against the harness's
    # generated host libs, so the harness checkout is part of the build inputs,
    # not just something the closure repack needs.
    & (Join-Path $PSScriptRoot 'fetch-vendors.ps1') -Root $Root -WithHarness
    if ($LASTEXITCODE -ne 0) {
        Add-Problem 'fetch-vendors.ps1 failed'
    }
} else {
    Write-Host '  vendors fetch skipped' -ForegroundColor DarkGray
}

# --- dsh harness -------------------------------------------------------------
# The client's own pipeline expects an *installed* harness and says so:
#   "DSH node_modules missing; run pnpm install in <harness> first."
# and build_harness_libs runs `pnpm run build:lib:host` in it, which needs
# typescript/tsdown from node_modules. A fresh clone has neither.
if (-not $SkipVendors -and -not $SkipHarness) {
    Write-Step 'dsh harness'
    $harness = Join-Path $Root 'vendors\deepseek-harness'
    $harnessManifest = Join-Path $harness 'package.json'
    if (-not (Test-Path -LiteralPath $harnessManifest)) {
        Add-Problem "vendors/deepseek-harness is missing; fetch-vendors.ps1 -WithHarness should have cloned it"
    } elseif (Test-Path -LiteralPath (Join-Path $harness 'node_modules')) {
        Add-Report 'dsh harness' 'dependencies already installed'
    } else {
        Write-Host "  pnpm install in $harness (this takes a few minutes)" -ForegroundColor DarkGray
        $install = Invoke-NativeStream -Command 'pnpm' -Arguments @('install', '--dir', $harness, '--frozen-lockfile') -Tail 15
        if ($install.Code -ne 0) {
            foreach ($line in $install.Lines) { Write-Host "    $line" -ForegroundColor DarkGray }
            Write-Host '    frozen lockfile install failed; retrying without it' -ForegroundColor Yellow
            $install = Invoke-NativeStream -Command 'pnpm' -Arguments @('install', '--dir', $harness) -Tail 15
        }
        if ($install.Code -ne 0 -or -not (Test-Path -LiteralPath (Join-Path $harness 'node_modules'))) {
            foreach ($line in $install.Lines) { Write-Host "    $line" -ForegroundColor DarkGray }
            Add-Problem "pnpm install in $harness failed with exit code $($install.Code)"
        } else {
            Add-Report 'dsh harness' 'dependencies installed'
        }
    }
} else {
    Write-Host '  dsh harness install skipped' -ForegroundColor DarkGray
}

Write-Host ''
Write-Step 'summary'
foreach ($row in $script:Report) {
    $mark = if ($row.Ok) { 'ok  ' } else { 'FAIL' }
    Write-Host ("  [{0}] {1,-16} {2}" -f $mark, $row.Name, $row.Value)
}
if ($script:Problems.Count -gt 0) {
    Write-Host ''
    Write-Host 'bootstrap failed:' -ForegroundColor Red
    foreach ($problem in $script:Problems) { Write-Host "  - $problem" -ForegroundColor Red }
    exit 1
}
Write-Host ''
Write-Host 'bootstrap complete; next: pwsh scripts/ci/build-windows.ps1' -ForegroundColor Green
