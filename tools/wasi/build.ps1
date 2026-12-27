# build.ps1 - build the WASI command-line tools through Docker (non-interactive).
#
#   powershell -ExecutionPolicy Bypass -File tools\wasi\build.ps1
#   powershell -ExecutionPolicy Bypass -File tools\wasi\build.ps1 -Tools grep,sed,gzip
#   powershell -ExecutionPolicy Bypass -File tools\wasi\build.ps1 -Test          # build, test, manifest
#   powershell -ExecutionPolicy Bypass -File tools\wasi\build.ps1 -RebuildImage  # rebuild the toolchain image
#
# What it does:
#   1. builds the image `ocm-wasi` if missing (tools/wasi/Dockerfile);
#   2. creates the named volume `ocm-wasi-cache` if missing (sources, build trees);
#   3. runs tools/wasi/build.sh inside `docker run --rm` (never -it), with the
#      cache volume, the output directory bind-mounted to %LOCALAPPDATA%\Temp\
#      opencode\wasi\out and logs next to it in ...\wasi\logs;
#   4. with -Test: runs the smoke tests (tools/wasi/test/run_tests.py) under the
#      app's wasm3 (wasm3-ios), upstream wasm3 and wasmtime, then writes
#      MANIFEST.md / MANIFEST.json into the output directory.
param(
    [string]$Tools = "",
    [int]$Jobs = 12,
    [string]$OutDir = "$env:LOCALAPPDATA\Temp\opencode\wasi\out",
    [string]$LogDir = "$env:LOCALAPPDATA\Temp\opencode\wasi\logs",
    [string]$Image = "ocm-wasi",
    [string]$Volume = "ocm-wasi-cache",
    [switch]$Test,
    [switch]$RebuildImage,
    [switch]$TestOnly
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"
$wasi = $PSScriptRoot
$out = $OutDir
$logs = $LogDir
$toolList = @($Tools -split "," | Where-Object { $_ -ne "" })

docker info *> $null
if ($LASTEXITCODE -ne 0) { throw "Docker is not running" }
# -TestOnly means "the modules are already built: run the tests and write the manifest"
if ($TestOnly) { $Test = $true }
New-Item -ItemType Directory -Force $out, $logs | Out-Null

# 1. image
$have = docker image inspect $Image --format "{{.Id}}" 2>$null
if ($RebuildImage -or -not $have) {
    Write-Host "building image $Image (tools/wasi/Dockerfile)..."
    docker build -t $Image -f (Join-Path $wasi "Dockerfile") $wasi
    if ($LASTEXITCODE -ne 0) { throw "docker build failed" }
}

# 2. cache volume
$vol = docker volume inspect $Volume --format "{{.Name}}" 2>$null
if (-not $vol) { docker volume create $Volume | Out-Null }

$mounts = @(
    "-v", "${wasi}:/wasi:ro",
    "-v", "${Volume}:/cache",
    "-v", "${out}:/out",
    "-v", "${logs}:/logs"
)

# 3. build
if (-not $TestOnly) {
    Write-Host "building: $($toolList -join ' ') (all tools if empty), jobs=$Jobs"
    $a = @("run", "--rm", "--name", "ocm-wasi-build", "-e", "JOBS=$Jobs") + $mounts + @("-w", "/wasi", $Image, "bash", "build.sh") + $toolList
    docker @a
    if ($LASTEXITCODE -ne 0) { Write-Warning "some tools failed; see $logs\build-<tool>.log" }
}

# 4. test + manifest
if ($Test) {
    Write-Host "running smoke tests under wasm3-ios, wasm3 and wasmtime..."
    $t = @("run", "--rm", "-e", "PYTHONIOENCODING=utf-8") + $mounts + @("-w", "/work", $Image, "python3", "/wasi/test/run_tests.py")
    docker @t
    Write-Host "measuring (sort on 50 MB, throughput, latency)..."
    $m0 = @("run", "--rm") + $mounts + @("-w", "/work", $Image, "python3", "/wasi/test/measure.py")
    docker @m0
    $size = docker images $Image --format "{{.Size}}"
    $m = @("run", "--rm") + $mounts + @("-w", "/work", $Image, "python3", "/wasi/make_manifest.py", "--image", $Image, "--image-size", $size)
    docker @m
}
