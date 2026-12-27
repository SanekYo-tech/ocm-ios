# update-deps-lock.ps1 - recompute tools/python/deps.lock: the sha256 of every file
# build-static-cpython.sh downloads (CPython, BeeWare's Python-Apple-support archive,
# and the prebuilt bzip2/xz/mpdecimal/OpenSSL/libffi archives for the three targets).
#
#   powershell -ExecutionPolicy Bypass -File tools\python\update-deps-lock.ps1
#   powershell -ExecutionPolicy Bypass -File tools\python\update-deps-lock.ps1 -Cpython 3.13.19 -BeewareRef 3.13-b21
#
# Run this when the workflow is pointed at a new CPYTHON or BEEWARE_REF; commit the result
# together with the change. The build refuses a file whose hash is not in the lock.
param(
    [string[]]$Cpython = @("3.13.18"),
    [string[]]$BeewareRef = @("3.13-b20", "3.13-b18"),
    [string]$Lock = (Join-Path $PSScriptRoot "deps.lock"),
    [string]$Cache = "$env:LOCALAPPDATA\Temp\opencode\python-engine\lock-downloads"
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$headers = @{ "User-Agent" = "ocm-python-engine" }
New-Item -ItemType Directory -Force $Cache | Out-Null

function Fetch([string]$url, [string]$name) {
    $path = Join-Path $Cache $name
    if (-not (Test-Path $path)) { Invoke-WebRequest -Uri $url -OutFile $path -Headers $headers }
    return (Get-FileHash -Algorithm SHA256 $path).Hash.ToLower()
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("# sha256 of every file tools/python/build-static-cpython.sh downloads. Format: name|version|target|sha256")
$lines.Add("# target is '-' for files that do not depend on a target. Regenerate with tools/python/update-deps-lock.ps1.")
foreach ($v in $Cpython) {
    $lines.Add("cpython|$v|-|$(Fetch "https://www.python.org/ftp/python/$v/Python-$v.tgz" "Python-$v.tgz")")
}
foreach ($ref in $BeewareRef) {
    $lines.Add("beeware|$ref|-|$(Fetch "https://github.com/beeware/Python-Apple-support/archive/refs/tags/$ref.tar.gz" "Python-Apple-support-$ref.tar.gz")")
}
# The dependency versions of each Python-Apple-support release, read from its Makefile.
$deps = @(
    @{ name = "bzip2";     variable = "BZIP2_VERSION";     tag = "BZip2" },
    @{ name = "xz";        variable = "XZ_VERSION";        tag = "XZ" },
    @{ name = "mpdecimal"; variable = "MPDECIMAL_VERSION"; tag = "mpdecimal" },
    @{ name = "openssl";   variable = "OPENSSL_VERSION";   tag = "OpenSSL" },
    @{ name = "libffi";    variable = "LIBFFI_VERSION";    tag = "libFFI" }
)
$prefix = @{ bzip2 = "bzip2"; xz = "xz"; mpdecimal = "mpdecimal"; openssl = "openssl"; libffi = "libffi" }
$targets = "iphoneos.arm64", "iphonesimulator.arm64", "iphonesimulator.x86_64"
foreach ($ref in $BeewareRef) {
    $makefile = Invoke-RestMethod -Uri "https://raw.githubusercontent.com/beeware/Python-Apple-support/$ref/Makefile" -Headers $headers
    foreach ($d in $deps) {
        if ($makefile -notmatch ("(?m)^" + $d.variable + "=(\S+)")) { throw "$ref : no $($d.variable) in its Makefile" }
        $version = $matches[1]
        foreach ($t in $targets) {
            $file = "$($prefix[$d.name])-$version-$t.tar.gz"
            $url = "https://github.com/beeware/cpython-apple-source-deps/releases/download/$($d.tag)-$version/$file"
            $lines.Add("$($d.name)|$version|$t|$(Fetch $url $file)")
        }
    }
}
[System.IO.File]::WriteAllText($Lock, (($lines | Select-Object -Unique) -join "`n") + "`n", (New-Object System.Text.UTF8Encoding $false))
Get-Content $Lock
