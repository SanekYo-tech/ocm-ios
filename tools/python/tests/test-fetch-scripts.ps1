# test-fetch-scripts.ps1 - exercise fetch-python-engine.ps1 and fetch-wheelhouse.ps1
# against a fake release served by a local HTTP server in Docker (never -it).
#
#   powershell -ExecutionPolicy Bypass -File tools\python\tests\test-fetch-scripts.ps1
#
# A fake release has the same files as a real one (SHA256SUMS, BUILDINFO.json, the two
# tarballs) with stand-in contents. The checks: the sha256 gate, the install layout,
# site-packages carried over, the already-installed short cut, -Force, the tampered
# checksum, and -IntoApp for the wheelhouse. Nothing in the repository is touched: every
# path points into a temp folder.
param(
    [string]$Image = "python:3.13-slim",
    [int]$Port = 8765,
    [string]$Work = "$env:LOCALAPPDATA\Temp\opencode\fetch-test"
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"
$here = $PSScriptRoot
$tools = Split-Path $here
$engine = Join-Path $tools "fetch-python-engine.ps1"
$wheelhouse = Join-Path $tools "fetch-wheelhouse.ps1"
$utf8 = New-Object System.Text.UTF8Encoding $false

function Write-File([string]$path, [string]$text) {
    New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
    [System.IO.File]::WriteAllText($path, $text, $utf8)
}
function Make-Tarball([string]$dir, [string]$out) {
    New-Item -ItemType Directory -Force (Split-Path $out) | Out-Null
    & tar -czf $out -C $dir .
    if ($LASTEXITCODE -ne 0) { throw "tar failed for $out" }
}
function Write-Sums([string]$dir, [string[]]$names) {
    $lines = foreach ($n in $names) { "{0}  {1}" -f (Get-FileHash -Algorithm SHA256 (Join-Path $dir $n)).Hash.ToLower(), $n }
    [System.IO.File]::WriteAllText((Join-Path $dir "SHA256SUMS"), (($lines -join "`n") + "`n"), $utf8)
}
$script:failures = 0
function Check([bool]$condition, [string]$what) {
    if ($condition) { Write-Host "ok    $what" } else { Write-Host "FAIL  $what"; $script:failures++ }
}
function Expect-Failure([scriptblock]$block, [string]$what, [string]$pattern) {
    try { & $block | Out-Null; Write-Host "FAIL  $what (no error)"; $script:failures++ }
    catch {
        if ($_.Exception.Message -match $pattern) { Write-Host "ok    $what" }
        else { Write-Host "FAIL  $what (wrong error: $($_.Exception.Message))"; $script:failures++ }
    }
}

# ---- the fake releases
Remove-Item -Recurse -Force $Work -ErrorAction SilentlyContinue
$www = Join-Path $Work "www"
$engineTag = "python-ios-static-3.13.18-7"
$rel = Join-Path $www $engineTag
$xcf = Join-Path $Work "stage\Python.xcframework"
Write-File "$xcf\Info.plist" "<plist/>"
Write-File "$xcf\ios-arm64\Python.framework\Python" "not really a Mach-O"
Write-File "$xcf\ios-arm64\Python.framework\Info.plist" "<plist/>"
Write-File "$xcf\ios-arm64\Python.framework\Headers\Python.h" "#define STATIC"
Make-Tarball (Join-Path $Work "stage") (Join-Path $rel "Python.xcframework.tar.gz")
$lib = Join-Path $Work "stage2\python3.13"
Write-File "$lib\os.py" "x = 1"
Write-File "$lib\encodings\__init__.py" ""
Write-File "$lib\ssl.py" "import _ssl"
Make-Tarball (Join-Path $Work "stage2") (Join-Path $rel "stdlib-python3.13.tar.gz")
Write-File (Join-Path $rel "BUILDINFO.json") '{"cpython": "3.13.18", "built": "2026-12-27T00:00:00Z", "builtin_modules": ["_ssl", "zlib"], "simulator_test": {"status": "ok"}}'
Write-Sums $rel @("Python.xcframework.tar.gz", "stdlib-python3.13.tar.gz", "BUILDINFO.json")

$wheelTag = "wheels-ios-9"
$wrel = Join-Path $www $wheelTag
$stage = Join-Path $Work "stage3"
$fw = Join-Path $stage "Frameworks\PyExt_0123456789ab.framework"
Write-File "$fw\PyExt_0123456789ab" "not really a Mach-O"
Write-File "$fw\Info.plist" "<plist/>"
Write-File "$stage\site-packages\numpy\__init__.py" "__version__ = '2.5.5'"
Write-File "$stage\wheels\numpy-2.5.5-cp313-cp313-ios_13_0_arm64_iphoneos.whl" "lean"
Write-File "$stage\PyExtManifest.json" '{"format": 1, "python": "3.13", "root": "../..", "wheels": "Resources/python/wheelhouse", "modules": {"numpy._core._multiarray_umath": "Frameworks/PyExt_0123456789ab.framework/PyExt_0123456789ab"}, "packages": {"numpy": {"version": "2.5.5", "license": "BSD-3-Clause", "modules": ["numpy._core._multiarray_umath"]}}}'
Write-File "$stage\index.json" '{"format": 1}'
Make-Tarball $stage (Join-Path $wrel "wheelhouse-ios-9.tar.gz")
Copy-Item "$stage\PyExtManifest.json" $wrel
Copy-Item "$stage\index.json" $wrel
Write-Sums $wrel @("wheelhouse-ios-9.tar.gz", "PyExtManifest.json", "index.json")

$badTag = "python-ios-static-3.13.18-8"
$bad = Join-Path $www $badTag
New-Item -ItemType Directory -Force $bad | Out-Null
Copy-Item "$rel\*" $bad
$sums = Get-Content "$bad\SHA256SUMS" -Raw
$sums = $sums -replace '[0-9a-f]{64}  Python.xcframework', ("e" * 64 + "  Python.xcframework")
[System.IO.File]::WriteAllText("$bad\SHA256SUMS", $sums, $utf8)

# ---- the server
docker info *> $null
if ($LASTEXITCODE -ne 0) { throw "Docker is not running" }
$name = "ocm-fetch-test-server"
docker rm -f $name 2>$null | Out-Null
docker run -d --rm --name $name -p "${Port}:80" -v "${www}:/www:ro" $Image python -m http.server 80 --directory /www | Out-Null
try {
    Start-Sleep -Seconds 2
    $base = "http://127.0.0.1:$Port"
    $repo = Join-Path $Work "app"
    $vendor = Join-Path $repo "Vendor"
    $pyHome = Join-Path $repo "Resources\python"
    $cache = Join-Path $Work "cache"
    # what the repository looks like today: BeeWare's framework, the stdlib with lib-dynload, pip
    Write-File "$vendor\Python.xcframework\Info.plist" "<plist>beeware</plist>"
    Write-File "$pyHome\lib\python3.13\os.py" "old"
    Write-File "$pyHome\lib\python3.13\lib-dynload\_ssl.cpython-313-iphoneos.so" "old"
    Write-File "$pyHome\lib\python3.13\site-packages\pip\__init__.py" "pip"

    Write-Host "--- dry run changes nothing"
    & $engine -BaseUrl $base -Tag $engineTag -Vendor $vendor -PythonHome $pyHome -Cache $cache -DryRun
    Check (Test-Path "$pyHome\lib\python3.13\lib-dynload\_ssl.cpython-313-iphoneos.so") "dry run left the old tree alone"

    Write-Host "--- without -Force the existing framework is kept"
    & $engine -BaseUrl $base -Tag $engineTag -Vendor $vendor -PythonHome $pyHome -Cache $cache
    Check ((Get-Content "$vendor\Python.xcframework\Info.plist" -Raw) -match "beeware") "BeeWare's framework kept without -Force"

    Write-Host "--- fetch-python-engine.ps1 -Force"
    & $engine -BaseUrl $base -Tag $engineTag -Vendor $vendor -PythonHome $pyHome -Cache $cache -Force
    Check (Test-Path "$vendor\Python.xcframework\ios-arm64\Python.framework\Python") "framework replaced"
    Check ((Get-Content "$pyHome\lib\python3.13\os.py" -Raw) -eq "x = 1") "stdlib replaced"
    Check (-not (Test-Path "$pyHome\lib\python3.13\lib-dynload")) "lib-dynload is gone"
    Check (Test-Path "$pyHome\lib\python3.13\site-packages\pip\__init__.py") "site-packages carried over"
    Check ((Get-Content "$vendor\Python.xcframework.static-tag" -Raw).Trim() -eq $engineTag) "marker written"
    Check (@(Get-ChildItem (Join-Path $cache "backup") -Directory).Count -eq 1) "backup of the old trees exists"

    Write-Host "--- a second run of the same tag is a no-op"
    # Write-Host writes the information stream: 6>&1 brings it into the capture.
    $out = & $engine -BaseUrl $base -Tag $engineTag -Vendor $vendor -PythonHome $pyHome -Cache $cache -Force 6>&1 | Out-String
    Check ($out -match "already installed") "already installed"
    Check (@(Get-ChildItem (Join-Path $cache "backup") -Directory).Count -eq 1) "nothing was replaced: no second backup"

    Write-Host "--- a tampered checksum stops the install"
    Expect-Failure { & $engine -BaseUrl $base -Tag $badTag -Vendor $vendor -PythonHome $pyHome -Cache $cache -Force } "tampered SHA256SUMS is refused" "SHA256SUMS says"
    Check ((Get-Content "$vendor\Python.xcframework.static-tag" -Raw).Trim() -eq $engineTag) "the installed tag is unchanged after the refusal"

    Write-Host "--- fetch-wheelhouse.ps1 -IntoApp"
    & $wheelhouse -BaseUrl $base -Tag $wheelTag -Vendor $vendor -PythonHome $pyHome -Cache $cache -IntoApp
    Check (Test-Path "$vendor\wheelhouse-ios\Frameworks\PyExt_0123456789ab.framework\PyExt_0123456789ab") "frameworks extracted under Vendor"
    Check (Test-Path "$pyHome\lib\python3.13\site-packages\numpy\__init__.py") "package tree merged into site-packages"
    Check (Test-Path "$pyHome\lib\python3.13\site-packages\pip\__init__.py") "pip still there"
    Check (Test-Path "$pyHome\PyExtManifest.json") "manifest next to lib/"
    Check (Test-Path "$pyHome\wheelhouse\numpy-2.5.5-cp313-cp313-ios_13_0_arm64_iphoneos.whl") "lean wheels for pip"
    $out = & $wheelhouse -BaseUrl $base -Tag $wheelTag -Vendor $vendor -PythonHome $pyHome -Cache $cache 6>&1 | Out-String
    Check ($out -match "already exists") "second run without -Force refuses to replace"
    $out = & $wheelhouse -BaseUrl $base -Tag $wheelTag -Vendor $vendor -PythonHome $pyHome -Cache $cache -Force 6>&1 | Out-String
    Check ($out -match "Vendor/wheelhouse-ios/Frameworks/PyExt_0123456789ab.framework") "prints the project.yml entry"
}
finally {
    docker rm -f $name 2>$null | Out-Null
}
if ($script:failures) { throw "$($script:failures) check(s) failed" }
Write-Host "all checks passed"
