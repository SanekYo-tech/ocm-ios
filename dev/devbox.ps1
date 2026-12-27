# The Linux box in which the iOS project is checked without a Mac.
#
#   .\devbox.ps1 build                   build the image ocm-devbox from dev\docker\Dockerfile.linux
#   .\devbox.ps1 up                      start the long-lived container (ocm-devbox, volume ocm-work)
#   .\devbox.ps1 sh <command...>         run a shell command inside it (work dir /work)
#   .\devbox.ps1 put <local> <remote>    copy a file or directory INTO the box
#   .\devbox.ps1 get <remote> <local>    copy a file or directory OUT of the box
#   .\devbox.ps1 swift <package-dir> [swift test arguments...]
#                                        run a Swift package's tests in the swift:6.2-noble image
#   .\devbox.ps1 parse                   run the Swift parser over every Swift file of the app
#   .\devbox.ps1 down                    remove the container
#
# The box is Ubuntu 24.04 with clang, cmake, ninja, autotools, python3, the usual -dev
# libraries and shellcheck. Its files live in the Docker volume ocm-work (Linux speed, not a
# Windows mount): copy sources in with `put`. The Swift tests run in the official Swift image
# (Linux cannot build the iOS app itself; the packages under Packages\ are pure Swift).
param(
    [Parameter(Mandatory = $true, Position = 0)][string]$Command,
    [Parameter(Position = 1, ValueFromRemainingArguments = $true)][string[]]$Rest
)

# docker writes progress to stderr; that is not an error.
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$box = 'ocm-devbox'
$image = 'ocm-devbox:latest'
$swiftImage = 'swift:6.2-noble'
$volume = 'ocm-work'
$dev = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = Split-Path -Parent $dev

function Test-Box {
    $names = & docker ps -a --format '{{.Names}}' 2>$null
    return [bool]($names | Where-Object { $_ -eq $box })
}

function Test-BoxRunning {
    $running = & docker inspect -f '{{.State.Running}}' $box 2>$null
    return ($running -eq 'true')
}

switch ($Command) {
    'build' {
        & docker build -t $image (Join-Path $dev 'docker') -f (Join-Path $dev 'docker\Dockerfile.linux') 2>&1 | Select-Object -Last 3
        exit $LASTEXITCODE
    }
    'up' {
        if (-not (Test-BoxRunning)) {
            if (Test-Box) { & docker rm -f $box | Out-Null }
            & docker volume inspect $volume 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { & docker volume create $volume | Out-Null }
            & docker run -d --name $box -v "${volume}:/work" -w /work --cpus 14 --memory 24g $image sleep infinity | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "docker run exit $LASTEXITCODE (is the image built? run: .\devbox.ps1 build)" }
        }
        "box is up: $box (volume $volume mounted at /work)"
    }
    'down' {
        if (Test-Box) { & docker rm -f $box | Out-Null }
        "box removed (volume $volume kept: docker volume rm $volume to drop it)"
    }
    'sh' {
        if (-not (Test-BoxRunning)) { throw "the box is not running: .\devbox.ps1 up" }
        $script = ($Rest -join ' ')
        & docker exec -i $box bash -lc $script
        exit $LASTEXITCODE
    }
    'put' {
        if (-not (Test-BoxRunning)) { throw "the box is not running: .\devbox.ps1 up" }
        $local = $Rest[0]; $remote = $Rest[1]
        & docker cp $local "${box}:${remote}"
        exit $LASTEXITCODE
    }
    'get' {
        if (-not (Test-BoxRunning)) { throw "the box is not running: .\devbox.ps1 up" }
        $remote = $Rest[0]; $local = $Rest[1]
        & docker cp "${box}:${remote}" $local
        exit $LASTEXITCODE
    }
    'swift' {
        # A package is copied into the container (a Windows mount is slow for thousands of
        # small files), built and tested there; nothing is written back.
        $package = (Resolve-Path $Rest[0]).Path
        $extra = if ($Rest.Count -gt 1) { ($Rest[1..($Rest.Count - 1)] -join ' ') } else { '' }
        & docker run --rm -v "${package}:/src:ro" $swiftImage bash -lc "cp -r /src /tmp/pkg && cd /tmp/pkg && rm -rf .build && swift test $extra"
        exit $LASTEXITCODE
    }
    'parse' {
        # Only the parser: every Swift file of the app and of its tests must be well formed
        # (dev\swift-parse.sh). It cannot type-check (that needs the iOS SDK), but a bracket
        # or a quote is caught here.
        & docker run --rm -v "${repo}:/src:ro" -v "${dev}:/devtools:ro" $swiftImage bash /devtools/swift-parse.sh
        exit $LASTEXITCODE
    }
    default {
        throw "unknown command: $Command (build, up, down, sh, put, get, swift, parse)"
    }
}
