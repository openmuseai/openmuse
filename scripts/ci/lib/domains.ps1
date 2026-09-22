# Domain fingerprints and cache markers for the Windows build.
#
# A "domain" is one part of the pipeline that has its own committed inputs and
# its own outputs. The Windows job reuses the previous run's output for a domain
# when, and only when, every input it depends on is unchanged:
#
#   codegen  generated Dart sources        <- appflowy_flutter + frontend/scripts tree, Flutter SDK
#   assets   bundled engines (Helix, viewer) <- viewer tool sources, vendor pins, grammar selection, Rust
#   rust     dart_ffi.dll + cargo target   <- rust-lib + Makefile/rust-toolchain/resources, Rust, MSVC
#   flutter  build/windows (AOT app)       <- codegen + rust + assets, pubspec.lock, Flutter, MSVC
#   plugins  @muse/* DSH packages          <- middlewares/dsh + harness pin, node/pnpm   (reported only)
#   dsh      packaged Node runtime         <- tmp/muse-closure/tarballs, closure script (reported only)
#   pack     portable tree, zip, installer <- everything above, client scripts            (reported only)
#
# The first four are cached and skippable; the last three are always rebuilt and
# their fingerprints are recorded so a build log explains what changed.
#
# Everything here is read-only except Write-MuseDomainMarker and
# Remove-MuseRustDebugSymbols, so it is safe to dot-source from any script.

Set-StrictMode -Version Latest

function Get-MuseHash {
    param([Parameter(Mandatory)][string] $Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $digest = $sha.ComputeHash($bytes)
    } finally {
        $sha.Dispose()
    }
    return ([System.BitConverter]::ToString($digest) -replace '-', '').ToLowerInvariant()
}

function Invoke-MuseQuiet {
    <#
    Run a native command and return its output as trimmed lines. Native tools on
    Windows PowerShell 5.1 turn stderr into ErrorRecords, so relax the preference
    for the call and never let a failure escape: a missing version string must not
    abort a build.
    #>
    param(
        [Parameter(Mandatory)][string] $Command,
        [string[]] $Arguments = @()
    )
    if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) { return @() }
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = @(& $Command @Arguments 2>&1)
    } catch {
        $out = @()
    } finally {
        $ErrorActionPreference = $saved
    }
    return @($out | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
}

function Get-MuseGitObject {
    <#
    Resolve a revision such as HEAD, HEAD^{tree} or HEAD:frontend/rust-lib inside a
    repository. Tree objects are the fingerprint input for source: they are
    computed from committed content only, so generated and build files never
    perturb them, and resolving one costs a few milliseconds.
    #>
    param(
        [Parameter(Mandatory)][string] $Directory,
        [Parameter(Mandatory)][string] $Revision
    )
    if (-not (Get-Command 'git' -ErrorAction SilentlyContinue)) { return 'git-absent' }
    if (-not (Test-Path -LiteralPath (Join-Path $Directory '.git'))) { return 'git-missing' }
    $out = Invoke-MuseQuiet -Command 'git' -Arguments @('-C', $Directory, 'rev-parse', $Revision)
    if (@($out).Count -eq 0) { return "unresolved:$Revision" }
    return @($out)[0]
}

function Get-MuseToolVersion {
    param(
        [Parameter(Mandatory)][string] $Command,
        [string[]] $Arguments = @('--version'),
        [string] $WorkingDirectory = ''
    )
    if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) { return 'absent' }
    if ($WorkingDirectory) {
        # rustup honours rust-toolchain.toml per directory, so a toolchain that is
        # pinned by the checkout only shows up when the command runs inside it.
        $previous = $PWD.Path
        try { Set-Location -LiteralPath $WorkingDirectory } catch { $WorkingDirectory = '' }
    }
    try {
        $out = Invoke-MuseQuiet -Command $Command -Arguments $Arguments
    } finally {
        if ($WorkingDirectory) { Set-Location -LiteralPath $previous }
    }
    if (@($out).Count -eq 0) { return 'unknown' }
    return (@($out) | Select-Object -First 2) -join ' '
}

function Get-MuseRustVersion {
    # rustc -vV carries the commit hash and the host triple, which is what
    # actually decides whether a restored target directory can be reused. Run it
    # from the client frontend/ so rust-toolchain.toml picks the toolchain the
    # build uses rather than the machine default.
    param([string] $WorkingDirectory = '')
    return Get-MuseToolVersion -Command 'rustc' -Arguments @('-vV') -WorkingDirectory $WorkingDirectory
}

function Get-MuseMsvcVersion {
    <#
    The MSVC toolset decides how the Rust C dependencies and the Flutter C++
    plugins are compiled, so a toolset bump has to invalidate both the rust and
    the flutter domain. Callers that already resolved the toolchain (see
    lib/toolchain.ps1) pass the toolset they selected; otherwise the installed
    toolsets are listed directly.
    #>
    param([string] $Resolved = '')
    if (-not [string]::IsNullOrWhiteSpace($Resolved)) { return $Resolved }
    $roots = [System.Collections.Generic.List[string]]::new()
    foreach ($variable in @('ProgramFiles', 'ProgramFiles(x86)')) {
        $base = [Environment]::GetEnvironmentVariable($variable)
        if ($base) { $roots.Add((Join-Path $base 'Microsoft Visual Studio')) }
    }
    $versions = [System.Collections.Generic.List[string]]::new()
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        foreach ($edition in @(Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
            $tools = Join-Path $edition.FullName 'VC\Tools\MSVC'
            if (-not (Test-Path -LiteralPath $tools)) { continue }
            foreach ($toolset in @(Get-ChildItem -LiteralPath $tools -Directory -ErrorAction SilentlyContinue)) {
                $versions.Add($toolset.Name)
            }
        }
    }
    if ($versions.Count -eq 0) { return 'unknown' }
    return ((@($versions | Sort-Object -Unique)) -join ',')
}

function Get-MuseGrammarSelection {
    # The grammar set the bundled Helix ships; changing it changes the output of
    # the assets domain even though no source file moves.
    return 'dart,rust,json,toml,markdown,markdown_inline,comment,javascript,typescript,tsx,css,html,yaml,python,bash,c,cpp,go,xml,sql,ini,diff,lua'
}

function Get-GeneratedDartSources {
    <#
    The Dart sources build_runner produces (freezed, json_serializable, ...).
    None of them are tracked in the client repository, so on a clean checkout
    their absence means code generation did nothing. The app's own lib/ is the
    decisive scope: the Flutter build needs those files, and only the
    appflowy_flutter package generates them.
    #>
    param([Parameter(Mandatory)][string] $FlutterDir)
    $path = Join-Path $FlutterDir 'lib'
    if (-not (Test-Path -LiteralPath $path)) { return @() }
    # Filter by name instead of -Include: Windows PowerShell 5.1 silently ignores
    # -Include when it is combined with -LiteralPath, which made this count every
    # file under lib/ there while PowerShell 7 counted only generated sources.
    return @(
        Get-ChildItem -LiteralPath $path -Recurse -File -ErrorAction SilentlyContinue |
            Where-Object {
                $_.FullName -notmatch '\\\.dart_tool\\|\\build\\' -and
                ($_.Name -like '*.freezed.dart' -or $_.Name -like '*.g.dart')
            }
    )
}

function Get-MuseDomainCacheRoot {
    param([Parameter(Mandatory)][string] $Root, [string] $DomainCacheDir = '')
    if ([string]::IsNullOrWhiteSpace($DomainCacheDir)) { return '' }
    if ([System.IO.Path]::IsPathRooted($DomainCacheDir)) { return $DomainCacheDir }
    return (Join-Path $Root $DomainCacheDir)
}

function Get-MuseDomainOutputs {
    <#
    The files a domain must have produced for its cache entry to be usable. They
    are checked before the step is skipped, which is what makes a partial or
    mismatched restore harmless: a missing output simply means the domain is
    rebuilt.
    #>
    param([Parameter(Mandatory)][string] $Root, [Parameter(Mandatory)][string] $Domain)
    $client = Join-Path $Root 'frontend\client'
    $flutter = Join-Path $client 'frontend\appflowy_flutter'
    switch ($Domain) {
        'codegen' {
            # generate.cmd writes generated Dart into lib/, the language files
            # into assets/translations and the flowy icons into assets/flowy_icons.
            # Neither asset directory is tracked in git, so their presence is what
            # separates a complete restore from a partial one - without them
            # apply-brand.py dies inside stamp_translations, which assumes the
            # destination directory exists. The generated Dart is counted
            # separately in Test-MuseDomainReusable, because lib/ itself is
            # tracked and therefore always there.
            return @(
                (Join-Path $flutter 'assets\translations'),
                (Join-Path $flutter 'assets\flowy_icons')
            )
        }
        'assets' {
            return @(
                (Join-Path $flutter 'assets\engines\helix\hx.exe'),
                (Join-Path $flutter 'assets\engines\helix\runtime.tar'),
                (Join-Path $flutter 'assets\engines\open-file-viewer\viewer.js')
            )
        }
        'rust' {
            # dart_ffi.dll is what the Rust step builds, but that step also writes
            # the Dart protobuf sources the Flutter build imports: cargo build
            # scripts (flowy_codegen::protobuf_file::dart_gen) generate them into
            # appflowy_backend, and no generated Dart file is tracked in git. A
            # rust cache carrying target/ without this tree must therefore not
            # count as reusable, or the Flutter build fails on types such as
            # SelectOptionPB that only exist there (run 35589741037).
            return @(
                (Join-Path $client 'frontend\rust-lib\target\x86_64-pc-windows-msvc\release\dart_ffi.dll'),
                (Join-Path $flutter 'packages\appflowy_backend\lib\protobuf\flowy-database2\select_option_entities.pb.dart'),
                (Join-Path $flutter 'packages\appflowy_backend\lib\protobuf\flowy-ai\entities.pb.dart')
            )
        }
        'flutter' {
            return @(
                (Join-Path $flutter 'build\windows\x64\runner\Release\OpenMuse.exe')
            )
        }
    }
    return @()
}

function Get-MuseDomainFingerprint {
    <#
    One sha256 per domain. Dependencies are folded in by value rather than by
    copying paths around: the flutter domain hashes the codegen, rust and assets
    fingerprints, so a Rust change invalidates the Flutter AOT build too.
    #>
    param(
        [Parameter(Mandatory)][string] $Root,
        [Parameter(Mandatory)][string] $Domain,
        [string] $CargoProfile = 'production-windows-x86',
        [string] $RustTarget = 'x86_64-pc-windows-msvc',
        [string] $Selection = '',
        [string] $MsvcVersion = '',
        [hashtable] $Cache
    )
    if (-not $Cache) { $Cache = @{} }
    $Domain = $Domain.ToLowerInvariant()
    if ($Cache.ContainsKey($Domain)) { return $Cache[$Domain] }
    if ([string]::IsNullOrWhiteSpace($Selection)) { $Selection = Get-MuseGrammarSelection }

    $client = Join-Path $Root 'frontend\client'
    $frontend = Join-Path $client 'frontend'
    $parts = [System.Collections.Generic.List[string]]::new()
    $parts.Add("domain=$Domain")
    # Bump when the meaning of an input changes, so old markers stop matching.
    $parts.Add('schema=1')

    switch ($Domain) {
        'codegen' {
            $parts.Add("client=$(Get-MuseGitObject $client 'HEAD^{tree}')")
            $parts.Add("flutter-tree=$(Get-MuseGitObject $client 'HEAD:frontend/appflowy_flutter')")
            $parts.Add("generator-tree=$(Get-MuseGitObject $client 'HEAD:frontend/scripts')")
            $parts.Add("flutter=$(Get-MuseToolVersion 'flutter' @('--version'))")
            $parts.Add("dart=$(Get-MuseToolVersion 'dart' @('--version'))")
        }
        'assets' {
            $parts.Add("viewer-tool=$(Get-MuseGitObject $client 'HEAD:frontend/appflowy_flutter/tool/open_file_viewer')")
            $parts.Add("vendor-pins=$(Get-MuseGitObject $Root 'HEAD:scripts/ci/fetch-vendors.ps1')")
            $parts.Add("selection=$Selection")
            $parts.Add("rust=$(Get-MuseRustVersion -WorkingDirectory $frontend)")
            $parts.Add("node=$(Get-MuseToolVersion 'node')")
            $parts.Add("pnpm=$(Get-MuseToolVersion 'pnpm')")
        }
        'rust' {
            $parts.Add("rust-lib=$(Get-MuseGitObject $client 'HEAD:frontend/rust-lib')")
            $parts.Add("makefile=$(Get-MuseGitObject $client 'HEAD:frontend/Makefile.toml')")
            $parts.Add("toolchain=$(Get-MuseGitObject $client 'HEAD:frontend/rust-toolchain.toml')")
            $parts.Add("resources=$(Get-MuseGitObject $client 'HEAD:frontend/resources')")
            $parts.Add("rust=$(Get-MuseRustVersion -WorkingDirectory $frontend)")
            $parts.Add("msvc=$(Get-MuseMsvcVersion -Resolved $MsvcVersion)")
            $parts.Add("profile=$CargoProfile")
            $parts.Add("target=$RustTarget")
            $parts.Add("cxxflags=$env:CXXFLAGS")
        }
        'flutter' {
            foreach ($dependency in @('codegen', 'rust', 'assets')) {
                $value = Get-MuseDomainFingerprint -Root $Root -Domain $dependency -CargoProfile $CargoProfile -RustTarget $RustTarget -Selection $Selection -MsvcVersion $MsvcVersion -Cache $Cache
                $parts.Add("$dependency=$value")
            }
            $parts.Add("pubspec-lock=$(Get-MuseGitObject $client 'HEAD:frontend/appflowy_flutter/pubspec.lock')")
            $parts.Add("windows-runner=$(Get-MuseGitObject $client 'HEAD:frontend/appflowy_flutter/windows')")
            $parts.Add("flutter=$(Get-MuseToolVersion 'flutter' @('--version'))")
            $parts.Add("msvc=$(Get-MuseMsvcVersion -Resolved $MsvcVersion)")
            $parts.Add("cmake=$(Get-MuseToolVersion 'cmake')")
            $parts.Add("ninja=$(Get-MuseToolVersion 'ninja')")
        }
        'plugins' {
            $parts.Add("middlewares=$(Get-MuseGitObject $Root 'HEAD:middlewares')")
            $parts.Add("harness-pin=$(Get-MuseGitObject $Root 'HEAD:scripts/ci/fetch-vendors.ps1')")
            $parts.Add("node=$(Get-MuseToolVersion 'node')")
            $parts.Add("pnpm=$(Get-MuseToolVersion 'pnpm')")
        }
        'dsh' {
            $parts.Add("tarballs=$(Get-MuseGitObject $Root 'HEAD:tmp/muse-closure/tarballs')")
            $parts.Add("closure-script=$(Get-MuseGitObject $client 'HEAD:scripts/build-muse-closure.py')")
            $parts.Add("node=$(Get-MuseToolVersion 'node')")
        }
        'pack' {
            foreach ($dependency in @('flutter', 'plugins', 'dsh')) {
                $value = Get-MuseDomainFingerprint -Root $Root -Domain $dependency -CargoProfile $CargoProfile -RustTarget $RustTarget -Selection $Selection -MsvcVersion $MsvcVersion -Cache $Cache
                $parts.Add("$dependency=$value")
            }
            $parts.Add("pack-scripts=$(Get-MuseGitObject $client 'HEAD:scripts')")
            $parts.Add("ci-scripts=$(Get-MuseGitObject $Root 'HEAD:scripts/ci')")
            $parts.Add("cargo-profile=$CargoProfile")
        }
        default {
            $parts.Add($Domain)
        }
    }

    $fingerprint = Get-MuseHash -Text ($parts -join "`n")
    $Cache[$Domain] = $fingerprint
    return $fingerprint
}

function Get-MuseDomainFingerprints {
    param(
        [Parameter(Mandatory)][string] $Root,
        [string[]] $Domains = @('codegen', 'assets', 'rust', 'flutter', 'plugins', 'dsh', 'pack'),
        [string] $CargoProfile = 'production-windows-x86',
        [string] $RustTarget = 'x86_64-pc-windows-msvc',
        [string] $Selection = '',
        [string] $MsvcVersion = ''
    )
    $cache = @{}
    $result = [ordered]@{}
    foreach ($domain in $Domains) {
        $result[$domain] = Get-MuseDomainFingerprint -Root $Root -Domain $domain -CargoProfile $CargoProfile -RustTarget $RustTarget -Selection $Selection -MsvcVersion $MsvcVersion -Cache $cache
    }
    return $result
}

function Read-MuseDomainMarker {
    param([Parameter(Mandatory)][string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        return (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json)
    } catch {
        # A truncated or hand-edited marker is treated as "no marker", which
        # rebuilds the domain instead of trusting it.
        return $null
    }
}

function Write-MuseDomainMarker {
    <#
    Record that a domain was produced from this fingerprint. The marker lives in
    the cache directory, so it is restored together with the outputs: a run only
    skips a step when both the fingerprint and the outputs are present.
    #>
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string] $Domain,
        [Parameter(Mandatory)][string] $Fingerprint,
        [string] $Mode = 'built',
        [string[]] $Outputs = @()
    )
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
    }
    $payload = [ordered]@{
        domain      = $Domain
        fingerprint = $Fingerprint
        mode        = $Mode
        outputs     = @($Outputs)
        written     = [DateTime]::UtcNow.ToString('yyyy-MM-dd HH:mm:ss')
    }
    $json = ($payload | ConvertTo-Json -Depth 4)
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $json, $encoding)
}

function Test-MuseDomainReusable {
    param(
        [Parameter(Mandatory)][string] $Root,
        [Parameter(Mandatory)][string] $Domain,
        [Parameter(Mandatory)][string] $Fingerprint,
        [Parameter(Mandatory)][string] $CacheRoot
    )
    $marker = Read-MuseDomainMarker -Path (Join-Path $CacheRoot "$Domain.json")
    if ($null -eq $marker) { return $false }
    if ("$($marker.fingerprint)" -ne $Fingerprint) { return $false }
    if ($Domain -eq 'codegen') {
        $flutter = Join-Path $Root 'frontend\client\frontend\appflowy_flutter'
        if (@(Get-GeneratedDartSources -FlutterDir $flutter).Count -eq 0) { return $false }
    }
    if ($Domain -eq 'assets') {
        $viewer = Join-Path $Root 'frontend\client\frontend\appflowy_flutter\assets\engines\open-file-viewer'
        if (@(Get-ChildItem -LiteralPath $viewer -File -Filter 'lazy-*.js' -ErrorAction SilentlyContinue).Count -eq 0) {
            return $false
        }
    }
    # The outputs are recomputed here rather than read from the marker: a marker
    # written before this list grew must not be able to vouch for the new
    # requirement (that is exactly how a cached codegen missed assets/translations).
    $outputs = @(Get-MuseDomainOutputs -Root $Root -Domain $Domain)
    if ($outputs.Count -eq 0) { return $false }
    foreach ($output in $outputs) {
        if (-not (Test-Path -LiteralPath $output)) { return $false }
    }
    return $true
}

function Remove-MuseRustDebugSymbols {
    <#
    Linker debug symbols are never read again by cargo, but on Windows they are
    ~5% of the target directory that would otherwise be uploaded and downloaded
    on every run. Only used when a domain cache directory was requested, so a
    developer build keeps its symbols.
    #>
    param([Parameter(Mandatory)][string] $Root)
    $release = Join-Path $Root 'frontend\client\frontend\rust-lib\target\x86_64-pc-windows-msvc\release'
    if (-not (Test-Path -LiteralPath $release)) { return }
    $symbols = @(Get-ChildItem -LiteralPath $release -Recurse -File -Filter '*.pdb' -ErrorAction SilentlyContinue)
    foreach ($symbol in $symbols) {
        Remove-Item -LiteralPath $symbol.FullName -Force -ErrorAction SilentlyContinue
    }
    if ($symbols.Count -gt 0) {
        $total = ($symbols | Measure-Object -Property Length -Sum).Sum
        $megabytes = [int]($total / 1MB)
        Write-Host ("    trimmed {0} linker symbol files ({1} MB) before caching" -f $symbols.Count, $megabytes) -ForegroundColor DarkGray
    }
}
