[CmdletBinding()]
param(
    [string]$CacheDir = '',
    [ValidateSet('', 'windows-x64', 'linux-x64')][string]$Platform = '',
    [string]$LockFile = '',
    [switch]$Offline,
    [switch]$ValidateOnly,
    [string]$SourceBaseUrl = '',
    [int]$Retries = 3,
    [int]$TimeoutSeconds = 900,
    [int]$RetryDelaySeconds = 5
)
$ErrorActionPreference = 'Stop'

# Pinned MDK SDK (libmdk) preparation for the FVP plugin. The archive is fetched
# once under hard time limits, checked against scripts/mdk-sdk.lock.json before it
# is extracted or activated, and installed with an atomic swap so a failed run
# never destroys the last good cache. Native builds only read this cache.

if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7 (pwsh) is required to prepare the MDK SDK cache' }
if ($Retries -lt 1) { throw '-Retries must be at least 1' }
if ($TimeoutSeconds -lt 1) { throw '-TimeoutSeconds must be at least 1' }
if ($RetryDelaySeconds -lt 0) { throw '-RetryDelaySeconds must not be negative' }

$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not $LockFile) { $LockFile = Join-Path $PSScriptRoot 'mdk-sdk.lock.json' }
if (-not (Test-Path -LiteralPath $LockFile)) { throw "MDK SDK lock file not found: $LockFile" }
$lock = Get-Content -LiteralPath $LockFile -Raw | ConvertFrom-Json

if (-not $CacheDir) { $CacheDir = Join-Path $RepoRoot $lock.cacheDir }
if (-not $Platform) {
    if ($IsWindows) { $Platform = 'windows-x64' }
    elseif ($IsLinux) { $Platform = 'linux-x64' }
    else { throw 'Unsupported host platform; pass -Platform explicitly' }
}
$entry = $lock.platforms.$Platform
if (-not $entry) { throw "Platform '$Platform' is not pinned in $LockFile" }

$sha256 = $entry.sha256.ToLowerInvariant()
$size = [int64]$entry.size
$sdkVersion = [string]$lock.sdk.version
$archive = Join-Path $CacheDir $entry.stagedName
$sdkDir = Join-Path (Join-Path $CacheDir 'extracted') $Platform
$marker = Join-Path $sdkDir $lock.sdk.extractMarker
$stamp = Join-Path $sdkDir '.mdk-sdk-archive.sha256'
$manifest = Join-Path $CacheDir "manifest-$Platform.json"
$downloadUrl = if ($SourceBaseUrl) { "$($SourceBaseUrl.TrimEnd('/'))/$($entry.stagedName)" } else { $entry.url }

function Get-FileSha256([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-ArchiveState([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return 'missing' }
    $actual = Get-FileSha256 $Path
    if ($actual -ne $sha256) { return "corrupt:sha256=$actual" }
    $length = (Get-Item -LiteralPath $Path).Length
    if ($length -ne $size) { return "corrupt:size=$length" }
    'ok'
}

function Get-ExtractedState {
    if (-not (Test-Path -LiteralPath $marker)) { return 'missing' }
    if (-not (Test-Path -LiteralPath $stamp)) { return 'missing:stamp' }
    $cached = (Get-Content -LiteralPath $stamp -Raw).Trim().ToLowerInvariant()
    if ($cached -ne $sha256) { return "stale:sha256=$cached" }
    'ok'
}

function Get-SdkVersion([string]$SdkDir) {
    $header = Join-Path $SdkDir $lock.sdk.versionHeader
    if (-not (Test-Path -LiteralPath $header)) { throw "MDK SDK version header not found: $header" }
    $text = Get-Content -LiteralPath $header -Raw
    $parts = foreach ($name in 'MDK_MAJOR', 'MDK_MINOR', 'MDK_MICRO') {
        $m = [regex]::Match($text, "(?m)^\s*#\s*define\s+$name\s+(\d+)")
        if (-not $m.Success) { throw "Cannot read $name from $header" }
        $m.Groups[1].Value
    }
    ($parts -join '.')
}

function Test-SdkVersion([string]$SdkDir) {
    $actual = Get-SdkVersion $SdkDir
    if ($actual -ne $sdkVersion) { throw "Extracted MDK SDK reports version $actual but $LockFile pins $sdkVersion" }
    $actual
}

function Invoke-ArchiveDownload {
    $curl = Get-Command curl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $curl) { throw 'curl is required to fetch the pinned MDK SDK archive' }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $archive) | Out-Null
    $partial = "$archive.part"
    for ($attempt = 1; $attempt -le $Retries; $attempt++) {
        Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
        Write-Host "downloading $downloadUrl (attempt $attempt/$Retries)"
        # --speed-limit/--speed-time turn a stalled peer into a fast, explicit
        # failure instead of an indefinite wait.
        & $curl.Source --fail --silent --show-error --location --max-time $TimeoutSeconds --speed-limit 1024 --speed-time 60 --output $partial $downloadUrl
        if ($LASTEXITCODE -ne 0) {
            Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
            Write-Host "failed      download (curl exit $LASTEXITCODE)"
            if ($attempt -lt $Retries) { Start-Sleep -Seconds $RetryDelaySeconds }
            continue
        }
        $actual = Get-FileSha256 $partial
        if ($actual -ne $sha256) {
            Remove-Item -LiteralPath $partial -Force
            throw ("SHA-256 mismatch for $downloadUrl" + [Environment]::NewLine + "  expected: $sha256" + [Environment]::NewLine + "  actual:   $actual")
        }
        Move-Item -LiteralPath $partial -Destination $archive -Force
        Write-Host "fetched     $($entry.stagedName)"
        return
    }
    throw "Failed to download $downloadUrl after $Retries attempt(s)"
}

function Expand-SdkArchive {
    $tar = Get-Command tar -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $tar) { throw 'tar is required to unpack the pinned MDK SDK archive' }
    $extractedRoot = Split-Path -Parent $sdkDir
    New-Item -ItemType Directory -Force -Path $extractedRoot | Out-Null
    $temp = Join-Path $extractedRoot ('.tmp-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force -Path $temp | Out-Null
    try {
        & $tar.Source -xf $archive -C $temp
        if ($LASTEXITCODE -ne 0) { throw "Failed to extract $archive (tar exit $LASTEXITCODE)" }
        $root = Join-Path $temp $lock.sdk.extractRoot
        if (-not (Test-Path -LiteralPath (Join-Path $root $lock.sdk.extractMarker))) {
            throw "Extracted archive does not contain $($lock.sdk.extractRoot)/$($lock.sdk.extractMarker)"
        }
        Set-Content -LiteralPath (Join-Path $root '.mdk-sdk-archive.sha256') -Value $sha256 -Encoding ascii
        $backup = $null
        if (Test-Path -LiteralPath $sdkDir) {
            $backup = "$sdkDir.bak-" + [guid]::NewGuid().ToString('N')
            Move-Item -LiteralPath $sdkDir -Destination $backup
        }
        try {
            Move-Item -LiteralPath $root -Destination $sdkDir
        } catch {
            if ($backup) { Move-Item -LiteralPath $backup -Destination $sdkDir -ErrorAction SilentlyContinue }
            throw
        }
        if ($backup) { Remove-Item -LiteralPath $backup -Recurse -Force -ErrorAction SilentlyContinue }
        Write-Host "extracted   $($entry.stagedName)"
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-RuntimeInventory {
    $runtimeDir = if ($Platform -like 'windows-*') { Join-Path $sdkDir 'bin/x64' } else { Join-Path $sdkDir 'lib/amd64' }
    $items = @()
    if (Test-Path -LiteralPath $runtimeDir) {
        $items = Get-ChildItem -LiteralPath $runtimeDir -File |
            Where-Object { -not $_.LinkType -and $_.Name -match '\.(dll|so|so\.\d+)$' } |
            Sort-Object Name |
            ForEach-Object {
                [pscustomobject]@{
                    name   = $_.Name
                    size   = $_.Length
                    sha256 = Get-FileSha256 $_.FullName
                }
            }
    }
    $items
}

function Write-Manifest {
    [pscustomobject]@{
        schemaVersion = 1
        sdk           = [string]$lock.sdk.name
        version       = $sdkVersion
        platform      = $Platform
        asset         = [string]$entry.asset
        stagedName    = [string]$entry.stagedName
        url           = [string]$entry.url
        sha256        = $sha256
        size          = $size
        extracted     = $sdkDir
        marker        = [string]$lock.sdk.extractMarker
        runtime       = @(Get-RuntimeInventory)
    } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifest -Encoding utf8
}

$archiveState = Get-ArchiveState $archive
$extractedState = Get-ExtractedState

if ($ValidateOnly) {
    if ($archiveState -ne 'ok') { throw "MDK SDK archive is not usable ($archiveState): $archive. Run scripts/prepare_mdk_sdk.ps1" }
    if ($extractedState -ne 'ok') { throw "MDK SDK cache is not usable ($extractedState): $sdkDir. Run scripts/prepare_mdk_sdk.ps1" }
    $version = Test-SdkVersion $sdkDir
    Write-Host "validated   mdk-sdk $version ($Platform) sha256=$sha256"
    return
}

if ($archiveState -ne 'ok') {
    if ($Offline) { throw "MDK SDK archive is not usable ($archiveState): $archive, and -Offline was requested" }
    if ($archiveState -ne 'missing') {
        Write-Host "corrupted   $($entry.stagedName) ($archiveState)"
        Remove-Item -LiteralPath $archive -Force
    }
    Invoke-ArchiveDownload
}

if ($extractedState -ne 'ok') {
    if ($extractedState -notin 'missing', 'missing:stamp') { Write-Host "replacing   extracted cache ($extractedState)" }
    Expand-SdkArchive
}

$version = Test-SdkVersion $sdkDir
Write-Manifest
$runtimeNames = @(Get-RuntimeInventory | ForEach-Object { $_.name })
Write-Host "mdk-sdk     $version ($Platform)"
Write-Host "archive     $($entry.stagedName) sha256=$sha256 size=$size"
Write-Host "extracted   $sdkDir"
Write-Host "runtime     $($runtimeNames -join ', ')"
Write-Host "ready       $CacheDir"
