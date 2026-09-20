# Shared GitHub access for the Windows CI scripts.
#
# Dot-source this, then use Get-GitHubToken / Get-GitHubHeaders / Invoke-GitHubApi
# / Save-GitHubArtifact. Token resolution is centralised here so every script
# accepts the same sources in the same order.

$script:GitHubTokenError = ''

<#
.SYNOPSIS
Find a GitHub token, most explicit source first.

.DESCRIPTION
Order: -Token, OPENMUSE_TOKEN (process then user environment), GH_TOKEN,
GITHUB_TOKEN, `gh auth token`, then the credential git already stores for
github.com. Reading the user environment means a script started before `setx`
ran still finds the variable.
#>
function Get-GitHubToken {
    [CmdletBinding()]
    param(
        [string] $Token = '',
        [string] $TargetName = 'git:https://github.com'
    )

    if (-not [string]::IsNullOrWhiteSpace($Token)) { return $Token.Trim() }

    foreach ($name in @('OPENMUSE_TOKEN', 'GH_TOKEN', 'GITHUB_TOKEN')) {
        foreach ($scope in @('Process', 'User')) {
            $value = [Environment]::GetEnvironmentVariable($name, $scope)
            if (-not [string]::IsNullOrWhiteSpace($value)) {
                Write-Verbose "token from $name ($scope)"
                return $value.Trim()
            }
        }
    }

    if (Get-Command 'gh' -ErrorAction SilentlyContinue) {
        try {
            $fromGh = (& gh auth token 2>$null | Select-Object -First 1)
            if ($fromGh) { return $fromGh.ToString().Trim() }
        } catch { }
    }

    $stored = Get-StoredGitHubCredential -TargetName $TargetName
    if ($stored) { return $stored.Token }

    return ''
}

<#
.SYNOPSIS
Read the PAT Git Credential Manager keeps for github.com.

.DESCRIPTION
git stores it as a generic credential named 'git:https://github.com' (the entry
`cmdkey /list` shows). The type is registered from a full definition because the
attribute namespaces do not resolve inside -MemberDefinition source.
#>
function Get-StoredGitHubCredential {
    param([string] $TargetName = 'git:https://github.com')
    try {
        if (-not ('OpenMuseCredentialStore' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

public class OpenMuseCredentialStore {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct CREDENTIAL {
        public uint Flags;
        public uint Type;
        public string TargetName;
        public string Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public string TargetAlias;
        public string UserName;
    }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool CredRead(string target, uint type, uint reservedFlag, out IntPtr credentialPtr);

    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern void CredFree(IntPtr buffer);
}
'@ -ErrorAction Stop
        }
        $pointer = [IntPtr]::Zero
        # type 1 = CRED_TYPE_GENERIC
        if (-not [OpenMuseCredentialStore]::CredRead($TargetName, 1, 0, [ref]$pointer)) {
            $script:GitHubTokenError = "CredRead('$TargetName') failed with win32 error $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error())"
            return $null
        }
        try {
            $credential = [System.Runtime.InteropServices.Marshal]::PtrToStructure($pointer, [type][OpenMuseCredentialStore+CREDENTIAL])
            if ($credential.CredentialBlobSize -eq 0) {
                $script:GitHubTokenError = "the stored credential '$TargetName' is empty"
                return $null
            }
            $secret = [System.Runtime.InteropServices.Marshal]::PtrToStringUni($credential.CredentialBlob, [int]($credential.CredentialBlobSize / 2))
            if ([string]::IsNullOrWhiteSpace($secret)) {
                $script:GitHubTokenError = "the stored credential '$TargetName' has no secret"
                return $null
            }
            return @{ Token = $secret.Trim(); UserName = $credential.UserName }
        } finally {
            [OpenMuseCredentialStore]::CredFree($pointer)
        }
    } catch {
        $script:GitHubTokenError = $_.Exception.Message
        return $null
    }
}

function Get-GitHubHeaders {
    param([Parameter(Mandatory)][string] $Token)
    return @{
        Authorization          = "token $Token"
        Accept                 = 'application/vnd.github+json'
        'User-Agent'           = 'openmuse-ci'
        'X-GitHub-Api-Version' = '2022-11-28'
    }
}

function Initialize-GitHubTls {
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
}

<#
.SYNOPSIS
Call the GitHub REST API and return the parsed body.
#>
function Invoke-GitHubApi {
    param(
        [Parameter(Mandatory)][string] $Uri,
        [Parameter(Mandatory)][hashtable] $Headers,
        [string] $Method = 'Get',
        [string] $Body = ''
    )
    Initialize-GitHubTls
    if ($Body) {
        return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $Headers -Body $Body -ContentType 'application/json'
    }
    return Invoke-RestMethod -Method $Method -Uri $Uri -Headers $Headers
}

<#
.SYNOPSIS
Download one Actions artifact zip, following the redirect without the token.

.DESCRIPTION
The artifact endpoint answers with a redirect to signed blob storage. Sending
the Authorization header along with that URL makes the storage service reject the
request, so the signed URL is fetched first and the bytes come from a plain GET.
#>
function Save-GitHubArtifact {
    param(
        [Parameter(Mandatory)][string] $Uri,
        [Parameter(Mandatory)][hashtable] $Headers,
        [Parameter(Mandatory)][string] $Destination
    )
    Initialize-GitHubTls

    # Windows PowerShell 5.1 does not load System.Net.Http by default, so the
    # HttpClient types below are not resolvable until the assembly is loaded.
    if (-not ('System.Net.Http.HttpClientHandler' -as [type])) {
        try {
            Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
        } catch {
            [void][System.Reflection.Assembly]::LoadWithPartialName('System.Net.Http')
        }
    }
    if (-not ('System.Net.Http.HttpClientHandler' -as [type])) {
        throw 'System.Net.Http is not available; cannot follow the artifact redirect'
    }

    # Ask for the redirect, but do not follow it, and do not let the token leak
    # into the signed URL request.
    $handler = New-Object System.Net.Http.HttpClientHandler
    $handler.AllowAutoRedirect = $false
    $client = New-Object System.Net.Http.HttpClient($handler)
    $client.Timeout = [TimeSpan]::FromMinutes(30)
    try {
        $request = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $Uri)
        foreach ($key in $Headers.Keys) { $request.Headers.TryAddWithoutValidation($key, [string]$Headers[$key]) | Out-Null }
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        $status = [int]$response.StatusCode
        if ($status -in 301, 302, 303, 307, 308) {
            $location = $response.Headers.Location
            if (-not $location) { throw "the artifact redirect from $Uri had no Location header" }
            Write-Verbose "artifact redirect -> $($location.Host)"
            $response.Dispose(); $request.Dispose()
            # -TimeoutSec 0 = no time-out. The default (PowerShell uses the
            # WebRequest default) aborted the ~400 MB Windows artifact archives
            # part way through with "The operation has timed out".
            Invoke-WebRequest -Uri $location.AbsoluteUri -OutFile $Destination -UseBasicParsing -TimeoutSec 0
            return
        }
        if ($status -eq 200) {
            # Some deployments stream the zip directly.
            $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $file = [System.IO.File]::Create($Destination)
            try { $stream.CopyTo($file) } finally { $file.Dispose(); $stream.Dispose() }
            return
        }
        throw "downloading $Uri failed with HTTP $status"
    } finally {
        $client.Dispose()
        $handler.Dispose()
    }
}

<#
.SYNOPSIS
Check a directory against its SHA256SUMS.txt.

.DESCRIPTION
Returns one object per listed file: Status 'ok', 'mismatch' or 'missing', plus
the expected and actual hash. Files listed in the sums file but not uploaded as
part of the artifact (branding inputs like flowy_logo.ico, for example) come back
as 'missing' rather than 'mismatch', so callers can tell "not shipped" apart from
"corrupted".
#>
function Test-Sha256Sums {
    param([Parameter(Mandatory)][string] $Directory)
    $sumsFile = Join-Path $Directory 'SHA256SUMS.txt'
    if (-not (Test-Path -LiteralPath $sumsFile)) { return $null }
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($line in Get-Content -LiteralPath $sumsFile) {
        if ($line -notmatch '^([0-9a-fA-F]{64})\s+\*?(.+)$') { continue }
        $expected = $Matches[1].ToLowerInvariant()
        $name = $Matches[2].Trim()
        $path = Join-Path $Directory $name
        if (-not (Test-Path -LiteralPath $path)) {
            $results.Add([pscustomobject]@{ Name = $name; Status = 'missing'; Expected = $expected; Actual = '' })
            continue
        }
        $actual = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        $status = if ($actual -eq $expected) { 'ok' } else { 'mismatch' }
        $results.Add([pscustomobject]@{ Name = $name; Status = $status; Expected = $expected; Actual = $actual })
    }
    return $results
}
