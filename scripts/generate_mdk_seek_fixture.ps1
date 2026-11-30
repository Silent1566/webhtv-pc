param([string]$Ffmpeg = '')

$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if (-not $Ffmpeg) {
    $cached = Join-Path $root '.local/pr-native-test-tools/ffmpeg.exe'
    if (Test-Path -LiteralPath $cached) {
        $Ffmpeg = $cached
    } else {
        $Ffmpeg = (Get-Command ffmpeg -ErrorAction Stop).Source
    }
}
$destination = Join-Path $root '.local/mdk-seek-fixtures'
$staging = Join-Path $root ('.local/mdk-seek-fixture-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $staging | Out-Null
try {
    $segments = Join-Path $staging 'segment-%03d.ts'
    $playlist = Join-Path $staging 'index.m3u8'
    & $Ffmpeg -nostdin -hide_banner -loglevel error -y `
        -f lavfi -i 'testsrc2=size=320x180:rate=25' `
        -f lavfi -i 'sine=frequency=440:sample_rate=48000' `
        -t 90 -c:v libx264 -preset ultrafast -pix_fmt yuv420p `
        -g 50 -keyint_min 50 -sc_threshold 0 -c:a aac -b:a 64k `
        -f hls -hls_time 2 -hls_playlist_type vod `
        -hls_segment_filename $segments $playlist
    if ($LASTEXITCODE -ne 0) { throw "FFmpeg failed: $LASTEXITCODE" }
    if (@(Get-ChildItem -LiteralPath $staging -Filter '*.ts').Count -ne 45) {
        throw 'Expected 45 distinct two-second segments'
    }
    foreach ($color in @(@('red','red','320x180'), @('green','lime','480x200'))) {
        $clip = Join-Path $staging ($color[0] + '.mp4')
        & $Ffmpeg -nostdin -hide_banner -loglevel error -y `
            -f lavfi -i ('color=' + $color[1] + ':s=' + $color[2] + ':r=25') `
            -f lavfi -i 'sine=frequency=440:sample_rate=48000' `
            -t 8 -c:v libx264 -pix_fmt yuv420p -c:a aac $clip
        if ($LASTEXITCODE -ne 0) { throw "FFmpeg color fixture failed: $LASTEXITCODE" }
    }
    New-Item -ItemType Directory -Force -Path $destination | Out-Null
    Get-ChildItem -LiteralPath $staging -File | Copy-Item -Destination $destination -Force
    Write-Output "Generated 90 seconds of continuous HLS: $destination"
} finally {
    Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
}
