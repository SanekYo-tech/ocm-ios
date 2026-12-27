# dev\check.ps1 -- everything that can be checked without a Mac, in one command.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check.ps1            all stages
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check.ps1 -Stage static,objc
#                                     (a comma separated list: powershell.exe -File passes it as one string)
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check.ps1 -SkipPackages
#
# Stages, in order:
#   static    dev\static-checks.py  -- project.yml, xcframework slices, the two command
#                                     plists, DiagnosticsReport's expected frameworks
#   parse     dev\swift-parse.sh    -- the Swift parser over every Swift file of the app
#   objc      dev\check-objc.ps1    -- clang -fsyntax-only over every Sources\*.m, against
#                                     the real libgit2 / ios_system / BoringSSL headers
#   packages  dev\devbox.ps1 swift  -- `swift test` of every package under Packages\, in the
#                                     official Swift image (Linux)
# What none of them can do: type-check the app's own Swift (that needs the iOS SDK), link,
# or run anything on a device. That is what the rare `check/*` branch push is for.
param(
    [string]$Stage = 'static,parse,objc,packages',
    [switch]$SkipPackages
)

$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$dev = Split-Path -Parent $MyInvocation.MyCommand.Path
$repo = Split-Path -Parent $dev
if ($SkipPackages) { $Stage = ($Stage.Split(',') | Where-Object { $_ -ne 'packages' }) -join ',' }
$stages = $Stage.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
$python = if ($env:OCM_PYTHON) { $env:OCM_PYTHON } else { 'python' }
$results = @()

function Invoke-Stage($name, [scriptblock]$body) {
    Write-Host ""
    Write-Host "=== $name ===" -ForegroundColor Cyan
    $watch = [Diagnostics.Stopwatch]::StartNew()
    & $body
    $code = $LASTEXITCODE
    $script:results += [pscustomobject]@{ Stage = $name; Code = $code; Seconds = [int]$watch.Elapsed.TotalSeconds }
}

if ($stages -contains 'static') {
    Invoke-Stage 'static' { & $python (Join-Path $dev 'static-checks.py') $repo 2>&1 | ForEach-Object { "$_" } }
}
if ($stages -contains 'parse') {
    Invoke-Stage 'parse' { powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dev 'devbox.ps1') parse }
}
if ($stages -contains 'objc') {
    Invoke-Stage 'objc' { powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dev 'check-objc.ps1') }
}
if ($stages -contains 'packages') {
    $packages = Get-ChildItem (Join-Path $repo 'Packages') -Directory | Where-Object { Test-Path (Join-Path $_.FullName 'Package.swift') } | Sort-Object Name
    foreach ($package in $packages) {
        Invoke-Stage "packages/$($package.Name)" {
            $output = powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dev 'devbox.ps1') swift $package.FullName 2>&1
            # The test lines matter; the build lines are noise unless something failed.
            $output | Where-Object { $_ -match 'error:|warning:|warning |Executed|failed|passed after|Compiling|Build complete' -and $_ -notmatch '^\[|Compiling|Build complete|Linking|Emitting|Write|Planning' } | ForEach-Object { "$_" }
            $script:packageOutput = $output
        }
    }
}

Write-Host ""
Write-Host "=== summary ===" -ForegroundColor Cyan
$failed = 0
foreach ($result in $results) {
    $mark = if ($result.Code -eq 0) { 'ok  ' } else { 'FAIL'; $failed++ }
    Write-Host ("{0}  {1,-28} {2,4} s" -f $mark, $result.Stage, $result.Seconds)
}
exit $(if ($failed -gt 0) { 1 } else { 0 })
