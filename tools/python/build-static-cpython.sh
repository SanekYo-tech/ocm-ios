#!/usr/bin/env bash
# Builds CPython for iOS with every standard-library extension module compiled into
# libpython: the framework binary is then the only Mach-O of Python in the app, and the
# sideloader signs it like any other framework. Runs on macOS with Xcode; GitHub Actions
# calls it from .github/workflows/python-engine.yml.
#
#   tools/python/build-static-cpython.sh
#
#   CPYTHON=3.13.18          CPython release to build
#   BEEWARE_REF=3.13-b20     Python-Apple-support tag: the patch and the dependency pins
#   TARGETS="iphoneos.arm64 iphonesimulator.arm64 iphonesimulator.x86_64"
#   IOS_MIN=13.0             deployment target of the framework
#   SIMULATOR_TEST=optional  off | optional | required: import the modules on a simulator
#   WORK=... OUT=... JOBS=... BUILD_PYTHON=...   ALLOW_UNPINNED=1 for a file deps.lock lacks
#
# Outputs in $OUT:
#   Python.xcframework.tar.gz   ios-arm64 and ios-arm64_x86_64-simulator
#   stdlib-python<X.Y>.tar.gz   the pure-Python library: no lib-dynload, no tests
#   BUILDINFO.json, verification.json, SHA256SUMS, sim-smoke.log, summary.md
#
# The recipe is BeeWare's (github.com/beeware/Python-Apple-support): the same CPython
# tarball, the same Python.patch, the same prebuilt bzip2/xz/mpdecimal/OpenSSL/libffi
# archives (deps.lock pins their sha256), the same configure flags; plus two of our own:
# MODULE_BUILDTYPE=static (Modules/Setup.stdlib then starts with *static*, makesetup
# puts every module into libpython's inittab) and --disable-test-modules (the C test
# modules are the only ones Setup.stdlib insists on building as separate .so files).
# Written for the bash 3.2 that ships with macOS.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CPYTHON="${CPYTHON:-3.13.18}"
BEEWARE_REF="${BEEWARE_REF:-3.13-b20}"
IOS_MIN="${IOS_MIN:-13.0}"
TARGETS="${TARGETS:-iphoneos.arm64 iphonesimulator.arm64 iphonesimulator.x86_64}"
SIMULATOR_TEST="${SIMULATOR_TEST:-optional}"
WORK="${WORK:-$HERE/.build}"
OUT="${OUT:-$WORK/out}"
LOGS="$WORK/logs"
DL="$WORK/downloads"
LOCK="$HERE/deps.lock"
ALLOW_UNPINNED="${ALLOW_UNPINNED:-0}"
BUILD_PYTHON="${BUILD_PYTHON:-$(command -v python3.13 || command -v python3)}"
PY_MM="${CPYTHON%.*}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || nproc)}"
DEPS_URL="https://github.com/beeware/cpython-apple-source-deps/releases/download"
# name       variable in BeeWare's Makefile  release tag prefix  file prefix
DEPS="bzip2:BZIP2_VERSION:BZip2:bzip2
xz:XZ_VERSION:XZ:xz
mpdecimal:MPDECIMAL_VERSION:mpdecimal:mpdecimal
openssl:OPENSSL_VERSION:OpenSSL:openssl
libffi:LIBFFI_VERSION:libFFI:libffi"

log()  { printf '\n>>> %s\n' "$*"; }
die()  { printf '\nbuild-static-cpython: %s\n' "$*" >&2; exit 1; }
note() { printf '    %s\n' "$*"; }

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

locked_hash() {  # name version target
  awk -F'|' -v n="$1" -v v="$2" -v t="$3" '$1 == n && $2 == v && $3 == t {print $4}' "$LOCK"
}

download() {  # url  dest  lock-name  version  target
  local url="$1" dest="$2" expected
  expected="$(locked_hash "$3" "$4" "$5")"
  if [ -f "$dest" ] && [ -n "$expected" ] && [ "$(sha256_of "$dest")" = "$expected" ]; then
    note "cached $dest"
    return
  fi
  log "downloading $(basename "$dest")"
  mkdir -p "$(dirname "$dest")"
  curl -fsSL --retry 5 --retry-delay 5 -o "$dest.part" "$url"
  mv "$dest.part" "$dest"
  local actual
  actual="$(sha256_of "$dest")"
  if [ -z "$expected" ]; then
    [ "$ALLOW_UNPINNED" = "1" ] || die "$dest is not in $LOCK. Add the line
$3|$4|$5|$actual
to it (or set ALLOW_UNPINNED=1 for a one-off build)."
    note "WARNING: $dest is not pinned in deps.lock; sha256 $actual"
    return
  fi
  [ "$actual" = "$expected" ] || die "$dest: sha256 $actual, deps.lock says $expected"
  note "$(basename "$dest") $actual"
}

beeware_var() { awk -F'=' -v v="$1" '$1 == v {print $2; exit}' "$BEEWARE/Makefile"; }

fetch_inputs() {
  mkdir -p "$WORK" "$OUT" "$LOGS" "$DL"
  download "https://github.com/beeware/Python-Apple-support/archive/refs/tags/$BEEWARE_REF.tar.gz" \
    "$DL/Python-Apple-support-$BEEWARE_REF.tar.gz" beeware "$BEEWARE_REF" -
  rm -rf "$WORK/beeware"
  mkdir -p "$WORK/beeware"
  tar -zxf "$DL/Python-Apple-support-$BEEWARE_REF.tar.gz" -C "$WORK/beeware" --strip-components=1
  BEEWARE="$WORK/beeware"
  local pinned
  pinned="$(beeware_var PYTHON_VERSION)"
  [ "$pinned" = "$CPYTHON" ] || die "Python-Apple-support $BEEWARE_REF patches CPython $pinned, not $CPYTHON: \
the patch only fits that version. Use BEEWARE_REF=$BEEWARE_REF with CPYTHON=$pinned."
  download "https://www.python.org/ftp/python/$CPYTHON/Python-$CPYTHON.tgz" \
    "$DL/Python-$CPYTHON.tgz" cpython "$CPYTHON" -
  local line dep variable tag prefix version target
  for target in $TARGETS; do
    for line in $DEPS; do
      IFS=: read -r dep variable tag prefix <<< "$line"
      version="$(beeware_var "$variable")"
      [ -n "$version" ] || die "Python-Apple-support's Makefile has no $variable"
      download "$DEPS_URL/$tag-$version/$prefix-$version-$target.tar.gz" \
        "$DL/$prefix-$version-$target.tar.gz" "$dep" "$version" "$target"
      # The version lands in bzip2_VERSION, xz_VERSION, ... for the configure line below.
      # shellcheck disable=SC2154
      printf -v "${dep}_VERSION" '%s' "$version"
    done
  done
  # shellcheck disable=SC2154
  DEP_VERSIONS="bzip2 $bzip2_VERSION, xz $xz_VERSION, mpdecimal $mpdecimal_VERSION, openssl $openssl_VERSION, libffi $libffi_VERSION"
}

# Unpacks the static libraries of the five dependencies for one target (only the static
# ones: the shared libraries in the archives are not signed code) and checks that every
# archive the configure line names is there. The versions are those fetch_inputs pinned.
unpack_deps() {  # sdk arch inst
  local sdk="$1" arch="$2" inst="$3" line dep variable tag prefix version d
  for line in $DEPS; do
    IFS=: read -r dep variable tag prefix <<< "$line"
    version="${dep}_VERSION"
    # shellcheck disable=SC2154
    version="${!version}"
    mkdir -p "$inst/deps/$prefix-$version"
    tar --exclude='*.dylib' -zxf "$DL/$prefix-$version-$sdk.$arch.tar.gz" -C "$inst/deps/$prefix-$version" < /dev/null
  done
  # shellcheck disable=SC2154
  for d in "$inst/deps/xz-$xz_VERSION/lib/liblzma.a" "$inst/deps/bzip2-$bzip2_VERSION/lib/libbz2.a" \
           "$inst/deps/mpdecimal-$mpdecimal_VERSION/lib/libmpdec.a" "$inst/deps/openssl-$openssl_VERSION/lib/libssl.a" \
           "$inst/deps/libffi-$libffi_VERSION/lib/libffi.a"; do
    [ -f "$d" ] || die "$d is missing from the dependency archives"
  done
}

# Fails with the tail of the log: a configure or make log is tens of thousands of lines,
# and the error is at its end.
tail_or_ok() {  # log  what
  if [ "$1" -eq 0 ]; then return 0; fi
  printf '\n----- last 60 lines of %s -----\n' "$2" >&2
  tail -n 60 "$2" >&2
  die "$3 failed; the full log is $2"
}

build_target() {  # sdk arch
  local sdk="$1" arch="$2" triple src inst apple first
  if [ "$sdk" = iphonesimulator ]; then triple="$arch-apple-ios$IOS_MIN-simulator"; else triple="$arch-apple-ios$IOS_MIN"; fi
  local root="$WORK/build/$sdk.$arch"
  src="$root/src"
  inst="$root/install"
  rm -rf "$root"
  mkdir -p "$src" "$inst/deps"
  log "unpacking CPython $CPYTHON for $triple"
  tar -zxf "$DL/Python-$CPYTHON.tgz" --strip-components=1 -C "$src"
  # BeeWare's patch: the iOS toolchain stubs, the framework install rules, the platform
  # notes. --force asks nothing, --forward never reverses; a hunk that does not apply
  # leaves a .rej file, which is an error.
  (cd "$src" && patch --force --forward -p1 < "$BEEWARE/patch/Python/Python.patch") > "$LOGS/patch-$sdk.$arch.log" 2>&1 \
    || tail_or_ok 1 "$LOGS/patch-$sdk.$arch.log" "applying Python.patch to $CPYTHON"
  rejects="$(find "$src" -name '*.rej' | head -n 5)"
  [ -z "$rejects" ] || die "Python.patch did not apply cleanly to $CPYTHON:
$rejects
(log: $LOGS/patch-$sdk.$arch.log)"
  if [ -d "$src/Platforms/Apple/iOS/Resources/bin" ]; then apple="$src/Platforms/Apple/iOS"
  elif [ -d "$src/iOS/Resources/bin" ]; then apple="$src/iOS"
  else die "no iOS/Resources/bin in the patched CPython source"; fi
  chmod 755 "$apple/Resources/bin/"*
  unpack_deps "$sdk" "$arch" "$inst"
  local xz="$inst/deps/xz-$xz_VERSION" bz2="$inst/deps/bzip2-$bzip2_VERSION" \
    mpdec="$inst/deps/mpdecimal-$mpdecimal_VERSION" ssl="$inst/deps/openssl-$openssl_VERSION" \
    ffi="$inst/deps/libffi-$libffi_VERSION"

  log "configuring $triple (static modules, no test modules)"
  # Environment for the three steps: the compiler stubs resolve to xcrun, the build
  # Python stays reachable; pkg-config of the build machine must not see the build
  # Python's or Homebrew's libraries.
  local build_env=("PATH=$apple/Resources/bin:$(dirname "$BUILD_PYTHON"):/usr/bin:/bin:/usr/sbin:/sbin:/Library/Apple/usr/bin" IPHONEOS_DEPLOYMENT_TARGET="$IOS_MIN" MODULE_BUILDTYPE=static)
  local started
  started=$(date +%s)
  ( cd "$src" && env -u PKG_CONFIG_PATH "${build_env[@]}" \
      ./configure \
        LIBLZMA_CFLAGS="-I$xz/include" LIBLZMA_LIBS="-L$xz/lib -llzma" \
        BZIP2_CFLAGS="-I$bz2/include" BZIP2_LIBS="-L$bz2/lib -lbz2" \
        LIBMPDEC_CFLAGS="-I$mpdec/include" LIBMPDEC_LIBS="-L$mpdec/lib -lmpdec" \
        LIBFFI_CFLAGS="-I$ffi/include" LIBFFI_LIBS="-L$ffi/lib -lffi" \
        --host="$triple" --build="$(uname -m)-apple-darwin" --with-build-python="$BUILD_PYTHON" \
        --enable-ipv6 --with-openssl="$ssl" --enable-framework="$inst/python" \
        --with-system-libmpdec --disable-test-modules \
      > "$LOGS/configure-$sdk.$arch.log" 2>&1 ) || status=$?
  status=${status:-0}
  tail_or_ok "$status" "$LOGS/configure-$sdk.$arch.log" "configure for $triple"
  unset status
  note "configure: $(( $(date +%s) - started )) s"

  # The rule that links Python.framework ends with LIBS alone. It was written for a build
  # whose extension modules bring their own libraries; static modules keep theirs in
  # MODLIBS, as every other link rule of the Makefile knows.
  sed -i '' -e 's/-framework CoreFoundation \$(LIBS)/-framework CoreFoundation $(LIBS) $(MODLIBS)/' "$src/Makefile"
  grep -q -- '-framework CoreFoundation $(LIBS) $(MODLIBS)' "$src/Makefile" \
    || die "the framework link rule of the configured Makefile was not found; cannot add MODLIBS"

  log "building $triple with -j$JOBS"
  started=$(date +%s)
  ( cd "$src" && env -u PKG_CONFIG_PATH "${build_env[@]}" make -j"$JOBS" all > "$LOGS/make-$sdk.$arch.log" 2>&1 ) || status=$?
  tail_or_ok "${status:-0}" "$LOGS/make-$sdk.$arch.log" "make for $triple"
  unset status
  note "make: $(( $(date +%s) - started )) s"

  started=$(date +%s)
  ( cd "$src" && env -u PKG_CONFIG_PATH "${build_env[@]}" make install > "$LOGS/install-$sdk.$arch.log" 2>&1 ) || status=$?
  tail_or_ok "${status:-0}" "$LOGS/install-$sdk.$arch.log" "make install for $triple"
  unset status
  note "install: $(( $(date +%s) - started )) s"

  grep -E '^(LIBRARY|LDLIBRARY|BLDLIBRARY|SHAREDMODS) *=' "$src/Makefile" > "$LOGS/vars-$sdk.$arch.txt" || true
  # MODULE_BUILDTYPE is a variable of configure (config.status), not of the Makefile. Static
  # turns the default block of Modules/Setup.stdlib to *static*, and makesetup then writes
  # every module into the inittab, Modules/config.c.
  {
    grep 'MODULE_BUILDTYPE' "$src/config.status"
    grep -n -E '^\*(static|shared)\*' "$src/Modules/Setup.stdlib"
    echo "inittab entries: $(grep -c 'PyInit_' "$src/Modules/config.c")"
  } >> "$LOGS/vars-$sdk.$arch.txt" || true
  [ "$(sed -n 's/^S\["MODULE_BUILDTYPE"\]="\(.*\)"$/\1/p' "$src/config.status")" = static ] \
    || die "configure did not take MODULE_BUILDTYPE=static for $triple ($(cat "$LOGS/vars-$sdk.$arch.txt"))"
  for module in _ssl zlib _sqlite3 _ctypes _decimal; do
    grep -q "{\"$module\", PyInit_$module}" "$src/Modules/config.c" \
      || die "$module is not a built-in module of $triple: MODULE_BUILDTYPE=static did not reach Modules/Setup.stdlib"
  done
  local strays
  strays="$(find "$inst/python" -name '*.so' 2>/dev/null | head -n 20)"
  [ -z "$strays" ] || die "the build still produced binary modules for $triple:
$strays"
  note "no .so under $inst/python"
}

# Assembles one XCFramework slice in the layout of BeeWare's release: Python.framework,
# bin/ (compiler stubs), include/, platform-config/ with the cross-venv files. Only the
# framework goes into the app; the rest is what a cross venv needs to build wheels
# against this framework (tools/python/build-wheels.sh).
make_slice() {  # sdk arch...
  local sdk="$1"
  shift
  local slice="$WORK/slice/$sdk" first="$WORK/build/$sdk.$1"
  local first_inst="$first/install/python"
  local apple
  if [ -d "$first/src/Platforms/Apple/iOS/Resources" ]; then apple="$first/src/Platforms/Apple/iOS"; else apple="$first/src/iOS"; fi
  rm -rf "$slice"
  mkdir -p "$slice/Python.framework" "$slice/bin" "$slice/platform-config" "$slice/include/python$PY_MM"
  local bins=() arch inst
  for arch in "$@"; do bins+=("$WORK/build/$sdk.$arch/install/python/Python.framework/Python"); done
  if [ "${#bins[@]}" -eq 1 ]; then cp "${bins[0]}" "$slice/Python.framework/Python"
  else lipo -create -output "$slice/Python.framework/Python" "${bins[@]}"; fi
  cp "$first_inst/Python.framework/Info.plist" "$slice/Python.framework/Info.plist"
  cp -R "$first_inst/Python.framework/Headers" "$slice/Python.framework/Headers"
  # One pyconfig.h per architecture, and the dispatcher BeeWare ships as the common one.
  for arch in "$@"; do
    cp "$WORK/build/$sdk.$arch/install/python/Python.framework/Headers/pyconfig.h" "$slice/Python.framework/Headers/pyconfig-$arch.h"
  done
  cp "$apple/Resources/pyconfig.h" "$slice/Python.framework/Headers/pyconfig.h"
  cp -R "$first_inst/Python.framework/Headers/." "$slice/include/python$PY_MM/"
  if [ -d "$first_inst/bin" ]; then cp -R "$first_inst/bin/." "$slice/bin/"; else cp "$apple/Resources/bin/"* "$slice/bin/"; fi
  printf '#!/bin/bash\necho "Can'"'"'t run the %s binary"\nexit 1\n' "$sdk" > "$slice/bin/python$PY_MM"
  chmod 755 "$slice/bin/"*
  # The cross-venv files, generated exactly as BeeWare's Makefile does.
  local is_sim=False
  [ "$sdk" = iphonesimulator ] && is_sim=True
  for arch in "$@"; do
    inst="$WORK/build/$sdk.$arch/install/python"
    local pc="$slice/platform-config/$arch-$sdk"
    mkdir -p "$pc" "$slice/lib-$arch/python$PY_MM"
    echo "import _cross_${arch}_${sdk}; import _cross_venv;" > "$pc/_cross_venv.pth"
    cp "$BEEWARE/patch/Python/make_cross_venv.py" "$BEEWARE/patch/Python/_cross_venv.py" "$pc/"
    cp "$inst/lib/python$PY_MM/"_sysconfig*.py "$pc/"
    cp "$inst/lib/python$PY_MM/"_sysconfig*.py "$slice/lib-$arch/python$PY_MM/"
    sed -e "s/{{os}}/iOS/g" -e "s/{{platform}}/ios/g" -e "s/{{arch}}/$arch/g" -e "s/{{sdk}}/$sdk/g" \
        -e "s/{{version_min}}/$IOS_MIN/g" -e "s/{{is_simulator}}/$is_sim/g" \
        "$BEEWARE/patch/Python/_cross_target.py.tmpl" > "$pc/_cross_${arch}_${sdk}.py"
    sed -e "s/{{arch}}/$arch/g" -e "s/{{sdk}}/$sdk/g" "$BEEWARE/patch/Python/sitecustomize.py.tmpl" > "$pc/sitecustomize.py"
  done
  # Symbols for the linker and dyld only: the app's CI does the same to every framework.
  xcrun strip -S -x "$slice/Python.framework/Python"
  codesign --force --sign - --timestamp=none "$slice/Python.framework"
  note "$sdk: $(lipo -archs "$slice/Python.framework/Python"), $(du -h "$slice/Python.framework/Python" | awk '{print $1}')"
}

pack_stdlib() {
  local from="$WORK/build/iphoneos.arm64/install/python/lib/python$PY_MM"
  local stage="$WORK/stdlib"
  rm -rf "$stage"
  mkdir -p "$stage"
  cp -R "$from" "$stage/python$PY_MM"
  # Nothing here is imported by the app; tests alone are a third of the library.
  rm -rf "$stage/python$PY_MM/lib-dynload" "$stage/python$PY_MM/__pycache__" \
         "$stage/python$PY_MM/test" "$stage/python$PY_MM/idlelib" "$stage/python$PY_MM/tkinter" \
         "$stage/python$PY_MM/turtledemo" "$stage/python$PY_MM/curses" "$stage/python$PY_MM/venv" \
         "$stage/python$PY_MM/ensurepip" "$stage/python$PY_MM/site-packages" \
         "$stage/python$PY_MM"/config-* 2>/dev/null || true
  find "$stage" -name '__pycache__' -type d -prune -exec rm -rf {} +
  find "$stage" -name '*.pyc' -delete
  [ -f "$stage/python$PY_MM/os.py" ] || die "the stdlib was not installed where expected ($from)"
  (cd "$stage" && tar -czf "$OUT/stdlib-python$PY_MM.tar.gz" "python$PY_MM")
  note "$(find "$stage" -type f | wc -l | tr -d ' ') files, $(du -sh "$stage" | awk '{print $1}') -> stdlib-python$PY_MM.tar.gz"
}

write_buildinfo() {
  "$BUILD_PYTHON" - "$@" <<'PY'
import datetime, json, os, subprocess, sys
out = sys.argv[1]
cpython, beeware_ref, ios_min, targets, deps, smoke = sys.argv[2:8]
def sh(cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=60).stdout.strip()
    except Exception:
        return ""
verification = {}
try:
    with open(os.path.join(out, "verification.json"), encoding="utf-8") as handle:
        verification = json.load(handle)
except OSError:
    pass
info = {
    "format": 1,
    "built": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "cpython": cpython,
    "beeware_ref": beeware_ref,
    "dependencies": dict(item.rsplit(" ", 1) for item in deps.split(", ")),
    "module_buildtype": "static",
    "configure": ["--host=<triple>", "--build=<host>-apple-darwin", "--enable-ipv6", "--with-openssl=<deps>",
                  "--enable-framework=<install>", "--with-system-libmpdec", "--disable-test-modules",
                  "MODULE_BUILDTYPE=static"],
    "ios_deployment_target": ios_min,
    "targets": targets.split(),
    "xcode": sh(["xcodebuild", "-version"]).replace("\n", "; "),
    "sdk_iphoneos": sh(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"]),
    "sdk_iphonesimulator": sh(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"]),
    "builtin_modules": verification.get("builtin_modules", []),
    "linked_libraries": verification.get("linked_libraries", []),
    "platform": verification.get("platform", {}),
    "simulator_test": smoke,
    "github_run": os.environ.get("GITHUB_SERVER_URL", "") + "/" + os.environ.get("GITHUB_REPOSITORY", "")
                   + "/actions/runs/" + os.environ.get("GITHUB_RUN_ID", ""),
    "sizes_bytes": {name: os.path.getsize(os.path.join(out, name))
                    for name in sorted(os.listdir(out)) if os.path.isfile(os.path.join(out, name))},
}
with open(os.path.join(out, "BUILDINFO.json"), "w", encoding="utf-8", newline="\n") as handle:
    json.dump(info, handle, indent=2, sort_keys=True)
    handle.write("\n")
PY
}

pick_simulator() {  # prints "udid name" of an available iPhone
  xcrun simctl list devices available --json > "$WORK/devices.json"
  "$BUILD_PYTHON" - "$WORK/devices.json" <<'PY'
import json, sys
with open(sys.argv[1]) as handle:
    devices = json.load(handle).get("devices", {})
for runtime in devices:
    for device in devices[runtime]:
        if device.get("isAvailable") and device.get("name", "").startswith("iPhone"):
            print(device["udid"], device["name"], runtime.rsplit(".", 1)[-1])
            raise SystemExit(0)
PY
}

simulator_smoke() {  # arch triple
  local arch="$1" triple="$2" host_arch
  host_arch="$(uname -m)"
  [ "$arch" = "$host_arch" ] || { note "no simulator test: the ${arch} simulator does not run on a $host_arch host"; SMOKE='{"status": "skipped", "reason": "no native simulator slice"}'; return; }
  local slice="$WORK/slice/iphonesimulator" tool="$WORK/sim-smoke" log="$OUT/sim-smoke.log" picked udid name
  local home="$WORK/simhome"
  picked="$(pick_simulator)" || { SMOKE='{"status": "skipped", "reason": "no available iPhone simulator"}'; note "$SMOKE"; return; }
  read -r udid name _ <<<"$picked"
  log "smoke test on the simulator: $name ($arch)"
  # A Python home with the stdlib where CPython looks for it: <home>/lib/pythonX.Y.
  rm -rf "$home"
  mkdir -p "$home/lib"
  cp -R "$WORK/stdlib/python$PY_MM" "$home/lib/"
  : > "$log"
  (
    echo "simulator: $picked"
    xcrun --sdk iphonesimulator clang -target "$triple" -fobjc-arc -O1 \
      -I"$slice/Python.framework/Headers" \
      -F "$slice" -framework Python -framework Foundation -Wl,-rpath,"$slice" \
      -o "$tool" "$HERE/sim-smoke.m" || { echo "compile failed"; exit 2; }
    codesign --force --sign - --timestamp=none "$tool"
    xcrun simctl boot "$udid" 2>&1 || true
    # bootstatus has been seen to stall on CI images: 300 s, then the test is given up.
    perl -e 'alarm shift; exec @ARGV' 300 xcrun simctl bootstatus "$udid" -b || { echo "boot timed out"; exit 3; }
    SIMCTL_CHILD_PYTHONHOME="$home" SIMCTL_CHILD_PYTHONNOUSERSITE=1 \
      xcrun simctl spawn "$udid" "$tool" "$home" \
        ssl sqlite3 zlib hashlib ctypes decimal lzma bz2 xml.etree.ElementTree pyexpat \
        unicodedata mmap select socket _json csv pickle struct math cmath asyncio queue \
        statistics contextvars array fcntl termios resource _multibytecodec datetime zoneinfo \
        binascii uuid _random _bisect _heapq _lsprof _opcode _interpchannels _interpqueues \
        _interpreters _dbm _md5 _sha1 _sha2 _sha3 _blake2 _codecs_cn _codecs_jp _codecs_kr \
        _codecs_tw _codecs_hk _codecs_iso2022 2>&1
    status=$?
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    echo "exit $status"
    exit "$status"
  ) >> "$log" 2>&1 || smoke_status=$?
  smoke_status=${smoke_status:-0}
  cat "$log"
  if [ "$smoke_status" -eq 0 ]; then
    SMOKE="{\"status\": \"ok\", \"simulator\": \"$name\", \"arch\": \"$arch\"}"
  else
    SMOKE="{\"status\": \"failed\", \"exit\": $smoke_status, \"simulator\": \"$name\", \"arch\": \"$arch\", \"log\": \"sim-smoke.log\"}"
    [ "$SIMULATOR_TEST" = required ] || { note "WARNING: the simulator smoke test failed (exit $smoke_status); see $log"; return 0; }
    die "the simulator smoke test failed with $smoke_status; the log is $log"
  fi
}

write_summary() {
  local count
  count="$("$BUILD_PYTHON" -c 'import json,sys; print(len(json.load(open(sys.argv[1])).get("builtin_modules", [])))' "$OUT/verification.json" 2>/dev/null || echo "?")"
  {
    echo "### Static CPython $CPYTHON (Python-Apple-support $BEEWARE_REF)"
    echo
    echo "- modules compiled into libpython: **$count**; no \`lib-dynload\`, no \`.so\` in the stdlib"
    echo "- dependencies: $DEP_VERSIONS"
    echo "- slices: $(cd "$WORK/slice" && ls -1 | tr '\n' ' ')"
    echo "- simulator smoke test: $SMOKE"
    echo
    echo '```'
    shasum -a 256 "$OUT"/Python.xcframework.tar.gz "$OUT"/stdlib-python*.tar.gz | sed "s#$OUT/##"
    echo '- sizes:' && du -h "$OUT"/Python.xcframework.tar.gz "$OUT"/stdlib-python*.tar.gz | sed "s#$OUT/##"
    echo '```'
    echo
    echo "Fetch into the app with \`tools/python/fetch-python-engine.ps1 -Tag $RELEASE_TAG\`."
  } > "$OUT/summary.md"
  cat "$OUT/summary.md"
}

main() {
  [ "$(uname -s)" = Darwin ] || die "this script needs macOS with Xcode; it cross-compiles with xcrun"
  xcrun --sdk iphoneos --show-sdk-path > /dev/null || die "no iOS SDK: select Xcode with an iOS platform"
  [ -n "$BUILD_PYTHON" ] || die "no python$PY_MM on the PATH for --with-build-python (set BUILD_PYTHON)"
  "$BUILD_PYTHON" -c "import sys; sys.exit(0 if sys.version_info[:2] == (${PY_MM%.*}, ${PY_MM#*.}) else 1)" \
    || die "the build Python must be $PY_MM, $BUILD_PYTHON is $("$BUILD_PYTHON" -V 2>&1)"
  RELEASE_TAG="${RELEASE_TAG:-python-ios-static-$CPYTHON-${GITHUB_RUN_NUMBER:-local}}"
  log "CPython $CPYTHON, Python-Apple-support $BEEWARE_REF, iOS $IOS_MIN, targets: $TARGETS"
  fetch_inputs
  for target in $TARGETS; do
    build_target "${target%.*}" "${target#*.}"
  done
  log "assembling the XCFramework"
  make_slice iphoneos arm64
  local sim_archs=()
  for target in $TARGETS; do
    [ "${target%.*}" = iphonesimulator ] && sim_archs+=("${target#*.}")
  done
  if [ "${#sim_archs[@]}" -gt 0 ]; then make_slice iphonesimulator "${sim_archs[@]}"; fi
  rm -rf "$OUT/Python.xcframework"
  local fw_args=(-framework "$WORK/slice/iphoneos/Python.framework")
  [ "${#sim_archs[@]}" -gt 0 ] && fw_args+=(-framework "$WORK/slice/iphonesimulator/Python.framework")
  xcodebuild -create-xcframework "${fw_args[@]}" -output "$OUT/Python.xcframework" > "$LOGS/xcframework.log" 2>&1 \
    || tail_or_ok 1 "$LOGS/xcframework.log" "xcodebuild -create-xcframework"
  # Everything that is not the framework goes next to it, the way BeeWare's release does it.
  local dir sim_slice
  sim_slice="$(ls -d "$OUT"/Python.xcframework/ios-*simulator 2>/dev/null | head -n 1 || true)"
  for dir in bin include platform-config lib-arm64 lib-x86_64; do
    if [ -e "$WORK/slice/iphoneos/$dir" ]; then cp -R "$WORK/slice/iphoneos/$dir" "$OUT/Python.xcframework/ios-arm64/"; fi
    if [ -n "$sim_slice" ] && [ -e "$WORK/slice/iphonesimulator/$dir" ]; then cp -R "$WORK/slice/iphonesimulator/$dir" "$sim_slice/"; fi
  done
  (cd "$OUT" && tar -czf Python.xcframework.tar.gz Python.xcframework)
  rm -rf "$OUT/Python.xcframework"
  pack_stdlib
  log "verifying"
  # verify-static.py takes one framework: the device slice is the deliverable, the
  # simulator slice gets the same check right after.
  "$BUILD_PYTHON" "$HERE/verify-static.py" --framework "$WORK/slice/iphoneos/Python.framework/Python" --arch arm64 \
    --stdlib "$WORK/stdlib/python$PY_MM" --inittab "$WORK/build/iphoneos.arm64/src/Modules/config.c" \
    --json "$OUT/verification.json" --otool "$(xcrun --find otool)" | tee "$LOGS/verify-device.log" \
    || die "the device framework did not verify (see above)"
  if [ "${#sim_archs[@]}" -gt 0 ]; then
    local arch_args=()
    for arch in "${sim_archs[@]}"; do arch_args+=(--arch "$arch"); done
    "$BUILD_PYTHON" "$HERE/verify-static.py" --framework "$WORK/slice/iphonesimulator/Python.framework/Python" "${arch_args[@]}" \
      --inittab "$WORK/build/iphonesimulator.${sim_archs[0]}/src/Modules/config.c" --otool "$(xcrun --find otool)" \
      | tee "$LOGS/verify-simulator.log" || die "the simulator framework did not verify (see above)"
  fi
  SMOKE='{"status": "off"}'
  if [ "$SIMULATOR_TEST" != off ] && [ "${#sim_archs[@]}" -gt 0 ]; then
    # The simulator that can run here is the one of the host's architecture.
    local smoke_arch="" arch
    for arch in "${sim_archs[@]}"; do [ "$arch" = "$(uname -m)" ] && smoke_arch="$arch"; done
    [ -n "$smoke_arch" ] || smoke_arch="${sim_archs[0]}"
    simulator_smoke "$smoke_arch" "$smoke_arch-apple-ios$IOS_MIN-simulator"
  fi
  log "writing BUILDINFO.json and SHA256SUMS"
  write_buildinfo "$OUT" "$CPYTHON" "$BEEWARE_REF" "$IOS_MIN" "$TARGETS" "$DEP_VERSIONS" "$SMOKE"
  (cd "$OUT" && shasum -a 256 Python.xcframework.tar.gz stdlib-python*.tar.gz BUILDINFO.json verification.json > SHA256SUMS && cat SHA256SUMS)
  write_summary
}

BEEWARE=""
SMOKE='{"status": "off"}'
DEP_VERSIONS=""
status=0
main
