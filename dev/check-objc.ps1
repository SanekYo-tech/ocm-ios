# dev\check-objc.ps1 -- compile-check the iOS app's Objective-C sources on this PC, in Docker.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check-objc.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check-objc.ps1 -Files GitShim.m,ShellShim.m
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check-objc.ps1 -Strict
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check-objc.ps1 -AllowWarnings
#   powershell -NoProfile -ExecutionPolicy Bypass -File dev\check-objc.ps1 -Rebuild
#
# Every Sources\*.m file is compiled with `clang -fsyntax-only -fobjc-arc` on Linux against the
# real headers: the repository's own, Vendor\libgit2\include (libgit2 1.1.0), the ios_system
# framework in Vendor, and BoringSSL at the commit scripts\build_boringssl_ios.sh builds.  Only
# what Linux does not have is stubbed (dev\objc: UIKit, Security, dispatch, os/lock,
# CoreFoundation, MetricKit) and Foundation is GNUstep's.  See dev\README.md, "Local checks".
#
# The repository is mounted read-only; nothing in it is written.  The image `ocm-objc` is built
# from dev\docker\Dockerfile.objc when that file or the stubs in dev\objc changed (the cache key
# is a SHA-256 of both).  The first build takes about two minutes (libobjc2 is compiled), later
# runs start in a second.
#
# Exit code 0: every file compiles without a diagnostic that is not a known Linux-only one.
# Exit code 1: at least one file does not.  Exit code 2: the harness failed (Docker not running, ...).
# By default a warning fails the check: -Wall-clean is the goal, and a typo like
# `[string nonexistingMethod]` is "only" a warning for every compiler and crashes at runtime.
#
#   -Strict          no Linux-only suppressions at all: what the Linux toolchain really says
#   -AllowWarnings   warnings are printed but do not fail the check
#   -Rebuild         build the image even when the cached one matches
#   -Files           comma separated .m file names (default: every Sources\*.m)
#   -SourcesDir      a directory to check in place of Sources (a scratch copy, e.g. for mutation
#                    tests); it is mounted over /src/Sources and the repository is not touched

param(
    [switch]$Strict,
    [switch]$AllowWarnings,
    [switch]$Rebuild,
    [string]$Files = '',
    [string]$SourcesDir = ''
)

# docker writes progress to stderr; that is not an error.
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$dev = $PSScriptRoot
$repo = (Resolve-Path (Join-Path $dev '..')).Path
$image = 'ocm-objc'

function Fail([string]$message) {
    Write-Host "check-objc: $message" -ForegroundColor Red
    exit 2
}

function Invoke-Native {
    # Runs a native command; its output lines (stderr included, decoded as UTF-8) are left in
    # $out.  Returns the exit code.
    $cmd = $args[0]
    $rest = @($args | Select-Object -Skip 1)
    $out = New-Object System.Collections.ArrayList
    $lines = & $cmd @rest 2>&1
    $rc = $LASTEXITCODE
    foreach ($item in @($lines)) {
        if ($item -is [System.Management.Automation.ErrorRecord]) { [void]$out.Add($item.Exception.Message) }
        else { [void]$out.Add([string]$item) }
    }
    return [pscustomobject]@{ Rc = $rc; Out = $out }
}

# ---------------------------------------------------------------------------------------------
# Docker
# ---------------------------------------------------------------------------------------------
$r = Invoke-Native docker info --format '{{.ServerVersion}}'
if ($r.Rc -ne 0) { Fail 'Docker Desktop is not running (docker info failed)' }

# ---------------------------------------------------------------------------------------------
# The files
# ---------------------------------------------------------------------------------------------
$defaultSources = Join-Path $repo 'Sources'
if ($SourcesDir) {
    if (-not (Test-Path -LiteralPath $SourcesDir -PathType Container)) { Fail "no such directory: $SourcesDir" }
    $SourcesDir = (Resolve-Path -LiteralPath $SourcesDir).Path
} else {
    $SourcesDir = $defaultSources
}
if (-not $Files) {
    $fileList = @(Get-ChildItem -LiteralPath $SourcesDir -Filter '*.m' -File | Sort-Object Name | ForEach-Object { $_.Name })
    if ($fileList.Count -eq 0) { Fail "no .m files in $SourcesDir" }
} else {
    $fileList = @($Files -split '[,\s]+' | Where-Object { $_ } | ForEach-Object { $_.Trim() })
}
foreach ($f in $fileList) {
    if (-not (Test-Path -LiteralPath (Join-Path $SourcesDir $f) -PathType Leaf)) { Fail "no such file: $(Join-Path $SourcesDir $f)" }
}

# ---------------------------------------------------------------------------------------------
# The image: build it when the Dockerfile or the stubs changed
# ---------------------------------------------------------------------------------------------
$dockerfile = Join-Path $dev 'docker\Dockerfile.objc'
$stubRoot = Join-Path $dev 'objc'
if (-not (Test-Path -LiteralPath $dockerfile)) { Fail "missing $dockerfile" }
if (-not (Test-Path -LiteralPath (Join-Path $stubRoot 'DarwinCompat.h'))) { Fail "missing stubs in $stubRoot" }

$sha = [System.Security.Cryptography.SHA256]::Create()
$key = [System.Text.StringBuilder]::new()
[void]$key.Append([Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($dockerfile)))).Append("`n")
Get-ChildItem -LiteralPath $stubRoot -Recurse -File | Sort-Object FullName | ForEach-Object {
    [void]$key.Append($_.FullName.Substring($stubRoot.Length + 1)).Append(' ')
    [void]$key.Append([Convert]::ToBase64String($sha.ComputeHash([IO.File]::ReadAllBytes($_.FullName)))).Append("`n")
}
$version = (($key.ToString() -replace '[^A-Za-z0-9]', '').Substring(0, 12).ToLower())
$tag = "${image}:$version"

$have = $false
if (-not $Rebuild) {
    $r = Invoke-Native docker image inspect --format '{{.Id}}' $tag
    $have = ($r.Rc -eq 0)
}
if (-not $have) {
    Write-Host "building image $tag (first time: about two minutes) ..." -ForegroundColor Cyan
    # The context is dev\docker only: the image needs nothing but the Dockerfile.
    $r = Invoke-Native docker build -t $tag -f $dockerfile (Join-Path $dev 'docker')
    if ($r.Rc -ne 0) {
        $r.Out | Select-Object -Last 30 | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
        Fail "docker build failed ($dockerfile)"
    }
    Write-Host "image built: $tag" -ForegroundColor Cyan
    # Drop the images of earlier Dockerfile/stub versions.
    $r = Invoke-Native docker images --format '{{.Tag}}' $image
    $r.Out | Where-Object { $_ -and $_ -ne 'latest' -and $_ -ne $version } | ForEach-Object {
        $null = Invoke-Native docker rmi "${image}:$_"
    }
}
$null = Invoke-Native docker tag $tag "${image}:latest"

# ---------------------------------------------------------------------------------------------
# The compile
# ---------------------------------------------------------------------------------------------
# -fobjc-runtime=gnustep-2.2 is the only non-Apple runtime clang accepts -fobjc-arc with;
# -fblocks, -fexceptions and -fobjc-exceptions are on by default on Darwin and off here.
$clang = @(
    '-fsyntax-only', '-x', 'objective-c', '-std=gnu11',
    '-fobjc-arc', '-fobjc-runtime=gnustep-2.2', '-fblocks', '-fexceptions', '-fobjc-exceptions',
    '-Wall', '-Wextra', '-Wno-unused-parameter', '-Wno-gnu'
)
if (-not $Strict) {
    # -Wmissing-field-initializers comes with -Wextra (not with -Wall) and fires on every use of
    # libgit2's documented `git_xxx_options o = GIT_XXX_OPTIONS_INIT;`, which deliberately leaves
    # the remaining members to C's zero-initialisation (18 times in GitShim.m today).  A -Wall
    # build never showed these; -Strict puts the warning back.
    $clang += '-Wno-missing-field-initializers'
}
$includes = @(
    '-isystem', '/usr/include/GNUstep',                                # GNUstep-base: the Foundation of the check
    '-I', '/src/Sources',
    '-I', '/src/Vendor/libgit2/include',                               # the real libgit2 1.1.0 headers
    '-I', '/opt/boringssl/include',                                    # the real BoringSSL headers (in the image)
    '-iframework', '/src/Vendor/ios_system.xcframework/ios-arm64',    # the real ios_system.h
    '-isystem', '/src/dev/objc',                                       # the stubs
    '-include', '/src/dev/objc/DarwinCompat.h'                         # prefix header (Foundation/libc additions)
)

# Linux-only diagnostics: facts about the Linux toolchain, not about the source.
#   * Open-source clang rejects a collection or boxed literal as a static initializer in
#     Objective-C (`static NSArray *const a = @[...]`).  Xcode's clang has accepted it since
#     Xcode 13 (-fobjc-constant-literals, on by default); open-source clang only in Objective-C++:
#     https://github.com/llvm/llvm-project/issues/180673.  Only a literal that IS the whole
#     initializer (`= @[`, `= @{`, `= @(x);`) is excused, so a real "not a compile-time constant"
#     around a method call is still reported.  What Xcode checks inside such a literal (every
#     element constant) cannot be checked here.
#   * Darwin's pthread_t is a pointer (struct _opaque_pthread_t *), glibc's an unsigned long:
#     `%p` with a pthread_t is right on iOS and only a -Wformat warning on Linux.
function Test-LinuxOnly([string]$kind, [string]$message, [string]$excerpt) {
    if ($kind -eq 'fatal error') { return $null }
    if ($message -eq 'initializer element is not a compile-time constant') {
        if ($null -ne $excerpt -and ($excerpt -match '=\s*(@\[|@\{)' -or $excerpt -match '=\s*@\([^()]*\)\s*;\s*$')) {
            return 'constant collection literal; Xcode accepts it (-fobjc-constant-literals)'
        }
        return $null
    }
    if ($message -match "^format specifies type 'void \*' but the argument has type 'pthread_t'") {
        return 'pthread_t is a pointer on Darwin'
    }
    return $null
}

# Groups clang's text output into diagnostics: the header line (file:line:col: kind: message),
# its include stack, its source excerpt and caret, and the notes that follow it.
function Group-Diagnostics([System.Collections.ArrayList]$lines) {
    $groups = New-Object System.Collections.ArrayList
    $pending = New-Object System.Collections.ArrayList    # lines before the next diagnostic header
    $current = $null
    $expectingExcerpt = $false                            # a header was just seen; its excerpt is next
    foreach ($raw in $lines) {
        $line = $raw.Replace('/src/', '')                 # paths relative to the repository
        if ($line -match '^(\S.*?):(\d+):(\d+):\s+(fatal error|error|warning|note):\s+(.*)$') {
            $kind = $Matches[4]
            if ($kind -eq 'note' -and $null -ne $current) {
                [void]$current.Lines.Add($line)            # a note belongs to the diagnostic before it
                $expectingExcerpt = $true
                continue
            }
            $block = New-Object System.Collections.ArrayList
            [void]$block.AddRange([object[]]$pending.ToArray())
            [void]$block.Add($line)
            $pending.Clear()
            $current = [pscustomobject]@{ Kind = $kind; Message = $Matches[5]; Header = $line; Excerpt = $null; HasExcerpt = $false; Lines = $block }
            [void]$groups.Add($current)
            $expectingExcerpt = $true
        } elseif ($line -match '^\s*(In file included from |from )\S') {
            if ($null -ne $current -and $expectingExcerpt) { [void]$current.Lines.Add($line) }  # a note's own stack
            else { [void]$pending.Add($line) }                                                   # the next diagnostic's stack
        } elseif ($line -match '^\s*\d+\s*\|') {
            if ($null -ne $current) {
                [void]$current.Lines.Add($line)
                if (-not $current.HasExcerpt) {
                    $current.Excerpt = ($line -replace '^\s*\d+\s*\|\s?', '')
                    $current.HasExcerpt = $true
                }
            }
            $expectingExcerpt = $false
        } elseif ($line -match '^\s+\|\s*[\^~]*\s*$') {
            if ($null -ne $current) { [void]$current.Lines.Add($line) }                 # the caret line
        } elseif ($line -match '^\s+\|') {
            if ($null -ne $current) { [void]$current.Lines.Add($line) }                 # a source line without number
            $expectingExcerpt = $false
        } elseif ($line -match '^\d+ (warnings?|errors?) generated\.') {
            # Recounted below: clang's total would count the suppressed diagnostics too.
        } elseif ($line.Trim()) {
            if ($null -ne $current -and $expectingExcerpt) { [void]$current.Lines.Add($line) }
            else { [void]$pending.Add($line) }      # docker's own messages, for instance
        }
    }
    if ($pending.Count) {
        $block = New-Object System.Collections.ArrayList
        [void]$block.AddRange([object[]]$pending.ToArray())
        [void]$groups.Add([pscustomobject]@{ Kind = 'raw'; Message = ''; Header = ''; Excerpt = $null; HasExcerpt = $false; Lines = $block })
    }
    return $groups
}

function Invoke-Clang([string]$file) {
    $mounts = @('-v', "${repo}:/src:ro")
    if ($SourcesDir -ne $defaultSources) { $mounts += @('-v', "${SourcesDir}:/src/Sources:ro") }
    return (Invoke-Native docker run --rm @mounts -w /src $tag clang-18 @clang @includes "Sources/$file")
}

# ---------------------------------------------------------------------------------------------
# The run
# ---------------------------------------------------------------------------------------------
$sw = [Diagnostics.Stopwatch]::StartNew()
$failed = New-Object System.Collections.ArrayList
$perFile = New-Object System.Collections.ArrayList
$harnessFailed = $false

foreach ($file in $fileList) {
    $r = Invoke-Clang $file
    $groups = Group-Diagnostics $r.Out
    $errors = 0; $warnings = 0
    $suppressed = New-Object System.Collections.ArrayList
    $state = @{ Header = $false }
    $openBlock = {
        if (-not $state.Header) { Write-Host ''; Write-Host "=== $file" -ForegroundColor White; $state.Header = $true }
    }
    foreach ($g in $groups) {
        if ($g.Kind -eq 'raw') {
            & $openBlock
            $g.Lines | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
            if ($r.Rc -notin 0, 1) { $harnessFailed = $true }
            continue
        }
        $reason = $null
        if (-not $Strict) { $reason = Test-LinuxOnly $g.Kind $g.Message $g.Excerpt }
        if ($reason) {
            [void]$suppressed.Add(($g.Header -replace ':\s+(fatal error|error|warning):.*$', '') + '  ' + $reason)
            continue
        }
        & $openBlock
        $g.Lines | ForEach-Object { Write-Host "  $_" }
        if ($g.Kind -eq 'error' -or $g.Kind -eq 'fatal error') { $errors++ } else { $warnings++ }
    }
    foreach ($s in $suppressed) {
        & $openBlock
        Write-Host "  [Linux-only, not counted] $s" -ForegroundColor DarkGray
    }
    if (-not $state.Header) { Write-Host ''; Write-Host "=== $file" -ForegroundColor White; Write-Host '  no diagnostics' }
    if (($errors -gt 0) -or ($warnings -gt 0 -and -not $AllowWarnings)) { [void]$failed.Add($file) }
    $status = if ($errors -gt 0) { "$errors error(s)" } elseif ($warnings -gt 0) { "$warnings warning(s)" } else { 'ok' }
    [void]$perFile.Add([pscustomobject]@{ File = $file; Status = $status; Suppressed = $suppressed.Count })
}

Write-Host ''
foreach ($p in $perFile) {
    $color = if ($p.Status -eq 'ok' -or ($p.Status -like '*warning*' -and $AllowWarnings)) { 'Green' } else { 'Red' }
    $extra = if ($p.Suppressed) { "  (+$($p.Suppressed) Linux-only, not counted)" } else { '' }
    Write-Host ("{0,-18} {1}{2}" -f $p.File, $p.Status, $extra) -ForegroundColor $color
}
Write-Host ([string]::Format([Globalization.CultureInfo]::InvariantCulture, "{0:0.0} s, image {1}", $sw.Elapsed.TotalSeconds, $tag))

if ($harnessFailed) { Fail 'docker run failed (see above)' }
if ($failed.Count) {
    Write-Host ("FAILED: {0}" -f ($failed -join ', ')) -ForegroundColor Red
    exit 1
}
Write-Host 'PASSED: every file compiles without diagnostics' -ForegroundColor Green
exit 0
