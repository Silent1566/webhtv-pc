[CmdletBinding()]
param(
    [string]$AppDir = '',
    [string]$CacheDir = '',
    [switch]$Offline,
    [string]$SourceBaseUrl = '',
    [ValidateRange(1, 3)][int]$Retries = 3,
    [ValidateRange(1, 120)][int]$TimeoutSeconds = 120,
    [ValidateRange(0, 10)][int]$RetryDelaySeconds = 2
)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSVersion.Major -lt 7) { throw 'PowerShell 7 is required' }
$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not $AppDir) { $AppDir = Join-Path $RepoRoot 'apps/desktop-flutter' }
if (-not $CacheDir) { $CacheDir = Join-Path $RepoRoot '.local/sqlite3-native' }
$AppDir = [IO.Path]::GetFullPath($AppDir)
$CacheDir = [IO.Path]::GetFullPath($CacheDir)
$configPath = Join-Path $AppDir '.dart_tool/package_config.json'
if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw "Resolved package_config.json is missing: $configPath. Run flutter pub get first."
}
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$packages = @($config.packages | Where-Object { $_.name -ceq 'sqlite3' })
if ($config.configVersion -ne 2 -or $packages.Count -ne 1 -or -not $packages[0].rootUri) {
    throw 'Unsupported resolved package config: exactly one sqlite3 package is required'
}
$configUri = [uri]::new($configPath)
$packageUri = [uri]::new($configUri, [string]$packages[0].rootUri)
if (-not $packageUri.IsFile) { throw 'Unsupported sqlite3 package root URI: a file URI is required' }
$packageRoot = $packageUri.LocalPath

function Read-PackageSource([string]$RelativePath) {
    $path = Join-Path $packageRoot $RelativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Unsupported sqlite3 package layout: missing $RelativePath"
    }
    (Get-Content -LiteralPath $path -Raw) -replace '(?m)^\s*//[^\r\n]*', ''
}

$pubspec = Read-PackageSource 'pubspec.yaml'
$versionMatch = [regex]::Matches($pubspec, '(?m)^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\s*$')
$nameMatch = [regex]::Matches($pubspec, '(?m)^name:\s*sqlite3\s*$')
if ($versionMatch.Count -ne 1 -or $nameMatch.Count -ne 1) {
    throw 'Unsupported sqlite3 package version/name layout'
}
$version = $versionMatch[0].Groups[1].Value
$hashSource = Read-PackageSource 'lib/src/hook/asset_hashes.dart'
$tags = [regex]::Matches($hashSource, "(?m)^\s*const String\? releaseTag = '([^']+)';\s*$")
$maps = [regex]::Matches($hashSource, '(?s)const Map<String, String> assetNameToSha256Hash = \{([^{}]*)\};')
if ($tags.Count -ne 1 -or $tags[0].Groups[1].Value -cne "sqlite3-$version" -or $maps.Count -ne 1) {
    throw 'Unsupported sqlite3 releaseTag/hash map layout or version drift'
}
$releaseTag = $tags[0].Groups[1].Value
$assetName = 'sqlite3.x64.windows.dll'
$hashes = [regex]::Matches($maps[0].Groups[1].Value, "(?m)^\s*'sqlite3\.x64\.windows\.dll':\s*'([0-9a-f]{64})',\s*$")
$entries = [regex]::Matches($maps[0].Groups[1].Value, "'sqlite3\.x64\.windows\.dll'\s*:")
if ($hashes.Count -ne 1 -or $entries.Count -ne 1) { throw 'Unsupported sqlite3 Windows asset hash layout' }
$sha256 = $hashes[0].Groups[1].Value

# Fail closed if the package no longer implements the shared cache contract.
$assets = (Read-PackageSource 'lib/src/hook/assets.dart') -replace '\s+', ''
$description = Read-PackageSource 'lib/src/hook/compile/description.dart'
$compactDescription = $description -replace '\s+', ''
$dirnameContract = 'Stringgetdirname=>''download-${contentSha256Hash.substring(0,8)}'';'
$requiredContracts = @(
    'input.outputDirectoryShared.resolve(library.dirname).toFilePath()',
    'input.config.code.targetOS.libraryFileName(library.type.basename,DynamicLoadingBundled(),)',
    'finaldownloadedFile=File(p.join(dir.path,fileName));',
    'finalexpectedHash=library.contentSha256Hash;',
    'finalactualHash=awaitdownloadedFile.openRead().transform(sha256).first;',
    'if(actualHash.toString()==expectedHash){returndownloadedFile;}'
)
if (-not $assets.Contains($dirnameContract)) { throw 'Unsupported sqlite3 hook download directory layout' }
foreach ($contract in $requiredContracts) {
    if (-not $compactDescription.Contains($contract)) { throw 'Unsupported sqlite3 hook shared cache/hash-check layout' }
}
$urlPatterns = [regex]::Matches($description, "static const defaultUrlPattern =\s*r'([^']+)';")
if ($urlPatterns.Count -ne 1) { throw 'Unsupported sqlite3 hook release URL layout' }
$urlPattern = $urlPatterns[0].Groups[1].Value
if ($urlPattern -cne 'https://github.com/simolus3/sqlite3.dart/releases/download/$RELEASE_TAG/$FILENAME') {
    throw 'Unsupported sqlite3 hook release URL pattern'
}
$downloadUrl = $urlPattern.Replace('$RELEASE_TAG', $releaseTag).Replace('$FILENAME', $assetName)
if ($SourceBaseUrl) {
    $baseUri = [uri]$SourceBaseUrl
    if (-not $baseUri.IsAbsoluteUri -or $baseUri.Scheme -notin 'http', 'https') {
        throw 'SourceBaseUrl must be an absolute HTTP(S) URL'
    }
    $downloadUrl = "$($SourceBaseUrl.TrimEnd('/'))/$releaseTag/$assetName"
}
$cachePath = Join-Path (Join-Path $CacheDir $sha256) $assetName
$hookPath = Join-Path $AppDir ".dart_tool/hooks_runner/shared/sqlite3/build/download-$($sha256.Substring(0, 8))/sqlite3.dll"

function Assert-FileHash([string]$Path) {
    $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actual -cne $sha256) { throw "SHA-256 mismatch for $Path; expected $sha256; actual $actual" }
}

function Test-VerifiedFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        Assert-FileHash $Path
        return $true
    } catch {
        Write-Host "unusable    $($_.Exception.Message)"
        return $false
    }
}

function Publish-VerifiedCopy([string]$Source, [string]$Destination) {
    Assert-FileHash $Source
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Destination) | Out-Null
    $partial = "$Destination.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        Copy-Item -LiteralPath $Source -Destination $partial
        Assert-FileHash $partial
        [IO.File]::Move($partial, $Destination, $true)
    } finally {
        Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
    }
}

function Download-VerifiedAsset {
    $curl = Get-Command curl -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $curl) { throw 'curl is required to download the SQLite native asset' }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $cachePath) | Out-Null
    for ($attempt = 1; $attempt -le $Retries; $attempt++) {
        $partial = "$cachePath.$([guid]::NewGuid().ToString('N')).part"
        try {
            Write-Host "downloading $downloadUrl (attempt $attempt/$Retries, timeout $TimeoutSeconds seconds)"
            & $curl.Source -q --fail --silent --show-error --location --retry 0 --max-time $TimeoutSeconds --output $partial $downloadUrl
            $curlExit = $LASTEXITCODE
            if (Test-Path -LiteralPath $partial -PathType Leaf) { Assert-FileHash $partial }
            if ($curlExit -ne 0) { throw "Download failed (curl exit $curlExit)" }
            Assert-FileHash $partial
            [IO.File]::Move($partial, $cachePath, $true)
            return
        } catch {
            $failure = $_.Exception.Message
            Write-Host "failed      $failure"
        } finally {
            Remove-Item -LiteralPath $partial -Force -ErrorAction SilentlyContinue
        }
        if ($attempt -lt $Retries -and $RetryDelaySeconds -gt 0) { Start-Sleep -Seconds $RetryDelaySeconds }
    }
    throw "Failed to prepare verified SQLite native asset after $Retries attempt(s): $failure"
}

$cacheValid = Test-VerifiedFile $cachePath
$hookValid = Test-VerifiedFile $hookPath
if (-not $cacheValid) {
    if ($hookValid) {
        Publish-VerifiedCopy $hookPath $cachePath
    } elseif ($Offline) {
        throw 'No verified SQLite cache or hook asset is available, and -Offline was requested'
    } else {
        Download-VerifiedAsset
    }
}
Assert-FileHash $cachePath
if (-not $hookValid) { Publish-VerifiedCopy $cachePath $hookPath }
Assert-FileHash $hookPath
$size = (Get-Item -LiteralPath $cachePath).Length
Write-Host "sqlite3     package=$version release=$releaseTag asset=$assetName"
Write-Host "verified    sha256=$sha256 bytes=$size"
Write-Host "cache       $cachePath"
Write-Host "hook        $hookPath"
