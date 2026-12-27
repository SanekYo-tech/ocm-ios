# fetch-wheelhouse.ps1 - download an iOS wheelhouse release into the app.
#
#   powershell -ExecutionPolicy Bypass -File tools\python\fetch-wheelhouse.ps1 -IntoApp
#   powershell -ExecutionPolicy Bypass -File tools\python\fetch-wheelhouse.ps1 -Run 42 -IntoApp
#   powershell -ExecutionPolicy Bypass -File tools\python\fetch-wheelhouse.ps1 -Tag wheels-ios-42 -IntoApp -Force
#
# The wheelhouse (built by .github/workflows/python-engine.yml, job=wheels) holds native
# packages in two parts: their binary modules as PyExt_<hash>.framework bundles, which
# the app's CI signs like every other framework, and the package trees without them.
# This script downloads the release, checks SHA256SUMS, and extracts it to
# Vendor\wheelhouse-ios. With -IntoApp it also copies
#   site-packages\*     -> Resources\python\lib\python<X.Y>\site-packages   (merged)
#   PyExtManifest.json  -> Resources\python\PyExtManifest.json               (for _ocm_extfinder)
#   wheels\*            -> Resources\python\wheelhouse                       (for pip's find-links)
# and prints the frameworks project.yml has to embed. The frameworks stay unsigned here:
# the app's CI ad-hoc signs them and the sideloader signs them again.
param(
    [string]$Tag = "",
    [string]$Run = "",
    [string]$Repo = "SanekYo-tech/ocm-ios",
    [string]$Vendor = (Join-Path $PSScriptRoot "..\..\Vendor"),
    [string]$PythonHome = (Join-Path $PSScriptRoot "..\..\Resources\python"),
    [string]$Cache = "$env:LOCALAPPDATA\Temp\opencode\python-engine",
    [string]$BaseUrl = "",
    [switch]$IntoApp,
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

if (-not $Tag) {
    if ($Run) { $Tag = "wheels-ios-$Run" }
    else {
        Write-Host "looking for the latest wheels-ios release of $Repo..."
        # curl.exe: a PowerShell whose .NET cannot connect to github.com still has it.
        $releases = (& curl.exe -fsSL -H "User-Agent: ocm-python-engine" "https://api.github.com/repos/$Repo/releases?per_page=50" | ConvertFrom-Json)
        $latest = $releases | Where-Object { $_.tag_name -match "^wheels-ios-" } | Select-Object -First 1
        if (-not $latest) { throw "no wheels-ios-* release in $Repo; build one with workflow_dispatch on python-engine.yml (job=wheels)" }
        $Tag = $latest.tag_name
    }
}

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
$expected = @{}
foreach ($line in Get-Content $sums) {
    if ($line -match '^([0-9a-f]{64})\s+\*?(.+)$') { $expected[$matches[2].Trim()] = $matches[1] }
}
$tarball = $expected.Keys | Where-Object { $_ -match '^wheelhouse-ios-.*\.tar\.gz$' } | Select-Object -First 1
if (-not $tarball) { throw "$Tag : SHA256SUMS lists no wheelhouse-ios-*.tar.gz" }
foreach ($name in @($tarball, "PyExtManifest.json", "index.json")) {
    if (-not $expected.ContainsKey($name)) { throw "$Tag : $name is not listed in SHA256SUMS" }
    $path = Get-Asset $name
    $actual = (Get-FileHash -Algorithm SHA256 $path).Hash.ToLower()
    if ($actual -ne $expected[$name]) {
        Remove-Item $path -Force
        throw "$name has sha256 $actual, SHA256SUMS says $($expected[$name]); the file was removed, run again"
    }
    Write-Host ("verified {0}  {1}" -f $name, $actual)
}
$manifest = Get-Content (Join-Path $dir "PyExtManifest.json") -Raw | ConvertFrom-Json
$modules = @($manifest.modules.PSObject.Properties).Count
$packages = @($manifest.packages.PSObject.Properties | ForEach-Object { "$($_.Name) $($_.Value.version)" })
Write-Host "release $Tag : $modules binary modules in frameworks, packages: $($packages -join ', ')"

$dest = Join-Path $Vendor "wheelhouse-ios"
if ($DryRun) {
    Write-Host "dry run: would extract to $dest$(if ($IntoApp) { " and copy into $PythonHome" })"
    return
}
if (Test-Path $dest) {
    if (-not $Force) { Write-Host "$dest already exists; pass -Force to replace it"; return }
    Remove-Item -Recurse -Force $dest
}
New-Item -ItemType Directory -Force $dest | Out-Null
& tar -xzf (Join-Path $dir $tarball) -C $dest
if ($LASTEXITCODE -ne 0) { Remove-Item -Recurse -Force $dest; throw "tar could not extract $tarball" }
Write-Host "extracted to $dest"

$frameworks = @(Get-ChildItem (Join-Path $dest "Frameworks") -Directory -Filter "PyExt_*.framework" | Sort-Object Name)
if ($IntoApp) {
    $libDir = Get-ChildItem (Join-Path $PythonHome "lib") -Directory -Filter "python*" | Select-Object -First 1
    if (-not $libDir) { throw "no lib\python<X.Y> under $PythonHome" }
    $site = Join-Path $libDir.FullName "site-packages"
    New-Item -ItemType Directory -Force $site | Out-Null
    # The trees merge into the bundle's site-packages: pip sees the packages as installed.
    Get-ChildItem (Join-Path $dest "site-packages") -Force | ForEach-Object {
        Copy-Item -Recurse -Force $_.FullName $site
    }
    Copy-Item -Force (Join-Path $dest "PyExtManifest.json") (Join-Path $PythonHome "PyExtManifest.json")
    $wheels = Join-Path $PythonHome "wheelhouse"
    if (Test-Path $wheels) { Remove-Item -Recurse -Force $wheels }
    Copy-Item -Recurse (Join-Path $dest "wheels") $wheels
    Write-Host "copied the package trees into $site, the manifest to $PythonHome, the wheels to $wheels"
}

Write-Host ""
Write-Host "frameworks to embed and sign ($($frameworks.Count)):"
Write-Host "  unsigned IPA (ios.yml, 'Package unsigned IPA', from the checkout root, before the codesign lines):"
Write-Host "    cp -R Vendor/wheelhouse-ios/Frameworks/*.framework `"`$PAYLOAD_APP/Frameworks/`""
Write-Host "  project.yml, for builds from Xcode (each framework needs its own entry):"
Write-Host "    dependencies:"
foreach ($fw in $frameworks) {
    Write-Host "      - framework: Vendor/wheelhouse-ios/Frameworks/$($fw.Name)"
    Write-Host "        embed: true"
    Write-Host "        link: false"
}
Write-Host ""
Write-Host "_ocm_extfinder reads PyExtManifest.json next to lib/ at run time; it ships in site-packages already."
