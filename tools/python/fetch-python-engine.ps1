# fetch-python-engine.ps1 - download a release of the all-static CPython into the app.
#
#   powershell -ExecutionPolicy Bypass -File tools\python\fetch-python-engine.ps1
#   powershell -ExecutionPolicy Bypass -File tools\python\fetch-python-engine.ps1 -Tag python-ios-static-3.13.18-42
#   powershell -ExecutionPolicy Bypass -File tools\python\fetch-python-engine.ps1 -Cpython 3.13.18 -Run 42 -Force
#
# Downloads Python.xcframework.tar.gz and stdlib-python<X.Y>.tar.gz of the release that
# .github/workflows/python-engine.yml published, checks them against SHA256SUMS, and puts
# them where the app expects them:
#   Vendor\Python.xcframework         replaces the BeeWare framework (one Mach-O, all
#                                     stdlib extension modules compiled in)
#   Resources\python\lib\python<X.Y>  replaced by the library without lib-dynload;
#                                     site-packages (pip) is carried over
# Nothing in the tree is touched before every file is downloaded and verified; what is
# replaced is backed up under the cache folder first. -DryRun only reports.
param(
    [string]$Tag = "",
    [string]$Cpython = "",
    [string]$Run = "",
    [string]$Repo = "SanekYo-tech/ocm-ios",
    [string]$Vendor = (Join-Path $PSScriptRoot "..\..\Vendor"),
    [string]$PythonHome = (Join-Path $PSScriptRoot "..\..\Resources\python"),
    [string]$Cache = "$env:LOCALAPPDATA\Temp\opencode\python-engine",
    [string]$BaseUrl = "",
    [switch]$Force,
    [switch]$DryRun
)
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
$Vendor = [IO.Path]::GetFullPath($Vendor)
$PythonHome = [IO.Path]::GetFullPath($PythonHome)
if (-not $BaseUrl) { $BaseUrl = "https://github.com/$Repo/releases/download" }
$headers = @{ "User-Agent" = "ocm-python-engine" }

# 1. which release
if (-not $Tag) {
    if ($Cpython -and $Run) {
        $Tag = "python-ios-static-$Cpython-$Run"
    } else {
        Write-Host "looking for the latest python-ios-static release of $Repo..."
        # curl.exe: a PowerShell whose .NET cannot connect to github.com still has it.
        $releases = (& curl.exe -fsSL -H "User-Agent: ocm-python-engine" "https://api.github.com/repos/$Repo/releases?per_page=50" | ConvertFrom-Json)
        $latest = $releases | Where-Object { $_.tag_name -match "^python-ios-static-" } | Select-Object -First 1
        if (-not $latest) { throw "no python-ios-static-* release in $Repo; build one with workflow_dispatch on python-engine.yml" }
        $Tag = $latest.tag_name
    }
}

# 2. download
$dir = Join-Path $Cache $Tag
New-Item -ItemType Directory -Force $dir | Out-Null
function Get-Asset([string]$name) {
    $path = Join-Path $dir $name
    if (-not (Test-Path $path)) {
        Write-Host "downloading $name"
        & curl.exe -fsSL --retry 3 -o "$path.part" "$BaseUrl/$Tag/$name"
        if ($LASTEXITCODE -ne 0) { throw "download of $name failed (curl exit $LASTEXITCODE)" }
        Move-Item -Force "$path.part" $path
    }
    return $path
}
$sums = Get-Asset "SHA256SUMS"
$info = Get-Asset "BUILDINFO.json"
$expected = @{}
foreach ($line in Get-Content $sums) {
    if ($line -match '^([0-9a-f]{64})\s+\*?(.+)$') { $expected[$matches[2].Trim()] = $matches[1] }
}
$assets = @("Python.xcframework.tar.gz") + @($expected.Keys | Where-Object { $_ -match '^stdlib-python' })
$build = Get-Content $info -Raw | ConvertFrom-Json
foreach ($name in $assets) {
    if (-not $expected.ContainsKey($name)) { throw "$Tag : $name is not listed in SHA256SUMS" }
    $path = Get-Asset $name
    $actual = (Get-FileHash -Algorithm SHA256 $path).Hash.ToLower()
    if ($actual -ne $expected[$name]) {
        Remove-Item $path -Force
        throw "$name has sha256 $actual, SHA256SUMS says $($expected[$name]); the file was removed, run again"
    }
    Write-Host ("verified {0}  {1}" -f $name, $actual)
}
$stdlib = $assets | Where-Object { $_ -match '^stdlib-python' } | Select-Object -First 1
$pyXY = ($stdlib -replace '^stdlib-(python\d+\.\d+)\.tar\.gz$', '$1') -replace '^python', ''
Write-Host "release $Tag : CPython $($build.cpython), $($build.builtin_modules.Count) modules compiled in, built $($build.built), simulator test: $($build.simulator_test.status)"

# 3. where it goes
$framework = Join-Path $Vendor "Python.xcframework"
$marker = "$framework.static-tag"
$libDir = Join-Path $PythonHome "lib\python$pyXY"
$sitePackages = Join-Path $libDir "site-packages"
if (Test-Path $marker) {
    $installed = (Get-Content $marker -Raw).Trim()
    if ($installed -eq $Tag) { Write-Host "$Tag is already installed ($framework)"; return }
    Write-Host "$framework holds $installed; pass -Force to replace it with $Tag"
    if (-not $Force) { return }
} elseif ((Test-Path $framework) -and -not $Force) {
    Write-Host "$framework already exists (not a static build); pass -Force to replace it, it is backed up first"
    return
}
if ($DryRun) {
    Write-Host "dry run: would extract Python.xcframework -> $framework and $stdlib -> $libDir (keeping $sitePackages)"
    return
}
$backup = Join-Path $Cache ("backup\" + (Get-Date -Format "yyyyMMdd-HHmmss"))
New-Item -ItemType Directory -Force $backup | Out-Null
# site-packages travels with the tree: move it out of the way, bring it back afterwards.
$keepSite = Join-Path $backup "site-packages"
if (Test-Path $sitePackages) { Move-Item $sitePackages $keepSite }
if (Test-Path $framework) { Move-Item $framework (Join-Path $backup "Python.xcframework") }
if (Test-Path $libDir) { Move-Item $libDir (Join-Path $backup "python$pyXY") }
try {
    & tar -xzf (Join-Path $dir "Python.xcframework.tar.gz") -C $Vendor
    if ($LASTEXITCODE -ne 0) { throw "tar could not extract Python.xcframework" }
    & tar -xzf (Join-Path $dir $stdlib) -C (Join-Path $PythonHome "lib")
    if ($LASTEXITCODE -ne 0) { throw "tar could not extract $stdlib" }
} catch {
    # Put everything back the way it was; a half-replaced tree is worse than the old one.
    Remove-Item -Recurse -Force $framework, $libDir -ErrorAction SilentlyContinue
    if (Test-Path (Join-Path $backup "Python.xcframework")) { Move-Item (Join-Path $backup "Python.xcframework") $framework }
    if (Test-Path (Join-Path $backup "python$pyXY")) { Move-Item (Join-Path $backup "python$pyXY") $libDir }
    if (Test-Path $keepSite) { Move-Item $keepSite $sitePackages }
    throw
}
if (Test-Path $keepSite) { Move-Item $keepSite $sitePackages }
else { New-Item -ItemType Directory -Force $sitePackages | Out-Null }

# 4. the point of the exercise: no binary module outside the framework
$strays = @(Get-ChildItem -Recurse -File $libDir | Where-Object { $_.Extension -in ".so", ".dylib" })
if ($strays.Count) { throw "the stdlib still has binary modules: $($strays.FullName -join ', ')" }
if (-not (Test-Path (Join-Path $framework "ios-arm64\Python.framework\Python"))) { throw "Python.xcframework has no ios-arm64 slice" }
[System.IO.File]::WriteAllText($marker, "$Tag`n", (New-Object System.Text.UTF8Encoding $false))
$binary = Get-Item (Join-Path $framework "ios-arm64\Python.framework\Python")
Write-Host "installed: $framework (device binary $([math]::Round($binary.Length / 1MB, 1)) MB), $libDir"
Write-Host "backup of the previous trees: $backup"
Write-Host "next: drop the lib-dynload steps from .github/workflows/ios.yml and the lib-dynload path from Sources\PythonShim.m (tools\python\README.md, 'Integration')"
