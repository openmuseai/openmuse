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

    if (-not $Quiet -and $report.Added.Count -gt 0) {
        foreach ($entry in $report.Added) {
            Write-Host "  PATH += $entry" -ForegroundColor DarkGray
        }
    }
    return $report
}
