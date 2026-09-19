# Shared toolchain discovery for the Windows CI scripts.
#
# A GitHub runner gets Flutter/Rust/Node from the setup actions, which only
# export environment variables or extend PATH. A developer machine usually has
# them installed but not exported. This helper bridges both cases by probing the
# same locations frontend/client/scripts/lib/muse_windows.py already knows about,
# so the PowerShell entry points and the Python packaging library agree on which
# SDK they are building with.
#
# Dot-source it, then call Resolve-MuseToolchain.

function Add-PathEntry {
    param([string] $Directory)
    if ([string]::IsNullOrWhiteSpace($Directory)) { return $false }
    if (-not (Test-Path -LiteralPath $Directory)) { return $false }
    $entries = @($env:PATH -split ';' | Where-Object { $_ -ne '' })
    foreach ($entry in $entries) {
        if ($entry.TrimEnd('\') -ieq $Directory.TrimEnd('\')) { return $false }
    }
    $env:PATH = "$Directory;$env:PATH"
    return $true
}

function Test-HasCommand {
    param([string] $Name)
    return [bool](Get-Command $Name -ErrorAction SilentlyContinue)
}

function Add-MsvcLinkerPath {
    <#
    Force MSVC's link.exe to the front of PATH.

    GitHub's Windows image has C:\Program Files\Git\usr\bin on PATH, and Git for
    Windows ships a coreutils `link` that answers to the same name, so rustc
    picks it up and fails with:

        /usr/bin/link: extra operand '...rcgu.o'

    vcvars64.bat would put the real one in front, but
    frontend/client/scripts/lib/muse_windows.py run_vs() runs

        call "vcvars64.bat" && set "PATH=<extras>;%PATH%" && <command>

    as a single cmd line, and cmd expands %PATH% before vcvars64.bat executes, so
    the MSVC entries vcvars adds are dropped again. Prepend it here, where the
    value survives that expansion.

    Returns the directory it selected, or '' when there is nothing to do.
    #>
    param([switch] $Quiet)
    try {
        $programFilesX86 = ${env:ProgramFiles(x86)}
        if (-not $programFilesX86) { $programFilesX86 = 'C:\Program Files (x86)' }
        $vswhere = Join-Path $programFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
        if (-not (Test-Path -LiteralPath $vswhere)) { return '' }
        $install = @(& $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null | Where-Object { $_ }) | Select-Object -First 1
        if (-not $install) { return '' }
        $tools = Join-Path $install.Trim() 'VC\Tools\MSVC'
        if (-not (Test-Path -LiteralPath $tools)) { return '' }
        $version = Get-ChildItem -LiteralPath $tools -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
        if (-not $version) { return '' }
        $hostDir = if ([Environment]::Is64BitOperatingSystem) { 'Hostx64\x64' } else { 'Hostx86\x86' }
        $bin = Join-Path $version.FullName "bin\$hostDir"
        if (-not (Test-Path -LiteralPath (Join-Path $bin 'link.exe'))) { return '' }

        # Already the one that resolves? Then there is nothing to shadow.
        $current = Get-Command 'link.exe' -ErrorAction SilentlyContinue
        if ($current -and $current.Source -and ($current.Source.TrimEnd('\') -ieq (Join-Path $bin 'link.exe').TrimEnd('\'))) {
            if (-not $Quiet) { Write-Host "  MSVC linker: $bin" -ForegroundColor DarkGray }
            return $bin
        }

        # Prepend unconditionally: the directory may already be on PATH but
        # behind Git's usr\bin, which is exactly the failing case.
        $kept = @($env:PATH -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ine $bin.TrimEnd('\')) })
        $env:PATH = (@($bin) + $kept) -join ';'
        if (-not $Quiet) { Write-Host "  MSVC linker: $bin (prepended)" -ForegroundColor DarkGray }
        return $bin
    } catch {
        return ''
    }
}

<#
.SYNOPSIS
Make flutter, cargo, rustup, node, npm and pnpm reachable, and export FLUTTER_HOME.

.DESCRIPTION
Never overwrites an existing FLUTTER_HOME. Returns a hashtable describing what
was found, so callers can report or fail with an accurate message.
#>
function Resolve-MuseToolchain {
    [CmdletBinding()]
    param([switch] $Quiet)

    $report = @{
        FlutterHome = ''
        NodeHome    = ''
        CargoHome   = ''
        Added       = [System.Collections.Generic.List[string]]::new()
    }

    # --- Flutter ---------------------------------------------------------
    if (-not (Test-HasCommand 'flutter')) {
        $candidates = [System.Collections.Generic.List[string]]::new()
        if ($env:FLUTTER_HOME) { $candidates.Add($env:FLUTTER_HOME) }
        if ($env:USERPROFILE) { $candidates.Add((Join-Path $env:USERPROFILE 'sdks\flutters\flutter')) }
        $candidates.Add('D:\muse\flutter-3.27.4')
        $candidates.Add('C:\flutter')
        $candidates.Add('C:\src\flutter')
        foreach ($candidate in $candidates) {
            $bin = Join-Path $candidate 'bin'
            if (Test-Path -LiteralPath (Join-Path $bin 'flutter.bat')) {
                if (Add-PathEntry $bin) { $report.Added.Add($bin) }
                if (-not $env:FLUTTER_HOME) { $env:FLUTTER_HOME = $candidate }
                break
            }
        }
    }
    if (-not $env:FLUTTER_HOME) {
        $found = Get-Command 'flutter' -ErrorAction SilentlyContinue
        if ($found) {
            $env:FLUTTER_HOME = Split-Path -Parent (Split-Path -Parent $found.Source)
        }
    }
    if ($env:FLUTTER_HOME) { $report.FlutterHome = $env:FLUTTER_HOME }

    # --- Rust ------------------------------------------------------------
    if (-not (Test-HasCommand 'cargo') -and $env:USERPROFILE) {
        $cargoBin = Join-Path $env:USERPROFILE '.cargo\bin'
        if (Test-Path -LiteralPath (Join-Path $cargoBin 'cargo.exe')) {
            if (Add-PathEntry $cargoBin) { $report.Added.Add($cargoBin) }
        }
    }
    if ($env:CARGO_HOME) { $report.CargoHome = $env:CARGO_HOME }

    # --- Node ------------------------------------------------------------
    if (-not (Test-HasCommand 'node')) {
        foreach ($candidate in @('C:\Program Files\nodejs', 'C:\Program Files (x86)\nodejs')) {
            if (Test-Path -LiteralPath (Join-Path $candidate 'node.exe')) {
                if (Add-PathEntry $candidate) { $report.Added.Add($candidate) }
                $report.NodeHome = $candidate
                break
            }
        }
    } else {
        $found = Get-Command 'node' -ErrorAction SilentlyContinue
        if ($found) { $report.NodeHome = Split-Path -Parent $found.Source }
    }

    # --- MSVC ------------------------------------------------------------
    # Last, so the linker directory ends up in front of everything else.
    $msvcBin = Add-MsvcLinkerPath -Quiet
    if ($msvcBin) {
        $report.MsvcLinker = $msvcBin
        $report.Added.Add("$msvcBin (MSVC linker)")
    }

    if (-not $Quiet -and $report.Added.Count -gt 0) {
        foreach ($entry in $report.Added) {
            Write-Host "  PATH += $entry" -ForegroundColor DarkGray
        }
    }
    return $report
}
