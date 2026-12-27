#!/usr/bin/env bash
# Builds the iOS wheelhouse: native packages that survive sideloading. Runs on macOS
# with Xcode; .github/workflows/python-engine.yml calls it.
#
#   tools/python/build-wheels.sh
#
#   WHEEL_SET=core           core | rust | all
#   WHEEL_PACKAGES="a==1 b"  extra requirements to build on top of the set
#   IOS_MIN=13.0             deployment target of the wheels (numpy needs 17.0 and sets it itself)
#   WORK=... OUT=... CIBW_VERSION=4.4.0
#
# Three sources, in order of reliability:
#   1. wheels that PyPI already has for iOS (pillow, cffi): downloaded, not built;
#   2. source builds through cibuildwheel, which turns a macOS venv into a cross venv
#      with BeeWare's Python-Apple-support package (the standard route since 2025);
#   3. a cross venv of our own for the packages whose build needs flags cibuildwheel
#      cannot pass (pyyaml with a libyaml compiled for iOS).
# Every package is built on its own: one failure is reported and does not stop the rest.
#
# Outputs in $OUT:
#   original/           the wheels as built or downloaded (they still contain .so files)
#   wheels/             the same without the .so files: what pip on the device may use
#   site-packages/      the package trees without their binary modules
#   Frameworks/         PyExt_<hash>.framework, one per binary module, unsigned
#   PyExtManifest.json, THIRD_PARTY.md, index.json
# Written for the bash 3.2 that ships with macOS.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-$HERE/.build-wheels}"
OUT="${OUT:-$WORK/wheelhouse}"
LOGS="$WORK/logs"
WHEEL_SET="${WHEEL_SET:-core}"
WHEEL_PACKAGES="${WHEEL_PACKAGES:-}"
IOS_MIN="${IOS_MIN:-13.0}"
CIBW_VERSION="${CIBW_VERSION:-4.4.0}"
PY_MM=3.13
BUILD_PYTHON="${BUILD_PYTHON:-$(command -v python3.13 || command -v python3)}"
# cibuildwheel 4.4.0 builds cp313-iOS wheels against this BeeWare package (its
# build-platforms.toml); the cross venv of step 3 uses the same one, pinned here.
SUPPORT_URL="https://github.com/beeware/Python-Apple-support/releases/download/3.13-b19/Python-3.13-iOS-support.b19.tar.gz"
SUPPORT_SHA256="f1d27dc103e12726381d23e564dca490ebd5ded1ef3d207dce8cdd2deff1dbb7"
DEVICE_SLICE=ios-arm64
MULTIARCH=arm64-iphoneos
PLATFORM_TAG="ios_${IOS_MIN/./_}_arm64_iphoneos"

# Requirement -> how it is obtained. Versions are the ones current when this was
# written; pass WHEEL_PACKAGES to build others.
PYPI_IOS="pillow==13.0.0 cffi==2.1.1"
PURE="pycparser==3.12"
CIBW_CORE="numpy==2.5.5 msgpack==1.2.4 regex==2026.12.28 ujson==6.1.0"
LEGACY="pyyaml==6.0.5 lxml==6.2.1"
CIBW_RUST="rpds-py==2026.12.2 orjson==3.13.0 pydantic-core==2.50.5 cryptography==51.0.1"
LIBYAML_VERSION=0.2.5
LIBYAML_URL="https://pyyaml.org/download/libyaml/yaml-$LIBYAML_VERSION.tar.gz"
LIBXML2_VERSION=2.13.8
LIBXML2_URL="https://download.gnome.org/sources/libxml2/2.13/libxml2-$LIBXML2_VERSION.tar.xz"
LIBXSLT_VERSION=1.1.43
LIBXSLT_URL="https://download.gnome.org/sources/libxslt/1.1/libxslt-$LIBXSLT_VERSION.tar.xz"

log()  { printf '\n>>> %s\n' "$*"; }
die()  { printf '\nbuild-wheels: %s\n' "$*" >&2; exit 1; }
note() { printf '    %s\n' "$*"; }

status_ok()   { printf '%s\tok\t%s\n' "$1" "$2" >> "$WORK/status.tsv"; }
status_fail() { printf '%s\tFAILED\t%s\n' "$1" "$2" >> "$WORK/status.tsv"; }

# Download a wheel that exists on PyPI: one built for iOS, or a pure one (no platform).
fetch_wheel() {  # spec  [pure]
  local log="$LOGS/download-${1%%[=<>]*}.log"
  if [ "${2:-}" = pure ]; then
    if "$BUILD_PYTHON" -m pip download --quiet --no-deps --only-binary=:all: \
         -d "$OUT/original" "$1" > "$log" 2>&1; then
      status_ok "$1" "downloaded from PyPI"
    else
      status_fail "$1" "pip download; see $log"
    fi
    return 0
  fi
  if "$BUILD_PYTHON" -m pip download --quiet --no-deps --only-binary=:all: \
       --platform "$PLATFORM_TAG" --implementation cp --python-version "$PY_MM" --abi cp313 \
       -d "$OUT/original" "$1" > "$log" 2>&1; then
    status_ok "$1" "downloaded from PyPI"
  else
    status_fail "$1" "pip download; see $log"
  fi
}

cibw() {  # spec  environment  xbuild-tools  before-build  config-settings
  local spec="$1" name="${1%%[=<>]*}" sdist log
  log="$LOGS/cibw-$name.log"
  if ! "$BUILD_PYTHON" -m pip download --quiet --no-deps --no-binary :all: -d "$WORK/sdists" "$spec" > "$log" 2>&1; then
    status_fail "$spec" "no sdist on PyPI; see $log"
    return 0
  fi
  sdist="$(ls -t "$WORK/sdists/${name//-/_}-"* "$WORK/sdists/${name}-"* 2>/dev/null | head -n 1 || true)"
  [ -n "$sdist" ] || { status_fail "$spec" "sdist not found after download"; return 0; }
  log "cibuildwheel $spec ($(basename "$sdist"))"
  if CIBW_ENVIRONMENT_IOS="$2" CIBW_XBUILD_TOOLS="$3" CIBW_BEFORE_BUILD_IOS="$4" CIBW_CONFIG_SETTINGS_IOS="${5:-}" CIBW_TEST_COMMAND="" \
       "$WORK/cibw/bin/cibuildwheel" --only "cp${PY_MM/./}-ios_arm64_iphoneos" \
       --output-dir "$OUT/original" "$sdist" >> "$log" 2>&1; then
    status_ok "$spec" "built with cibuildwheel"
  else
    status_fail "$spec" "cibuildwheel; see $log"
  fi
}

make_cross_venv() {  # $XVENV: a macOS venv that reports itself as an iOS device
  local support="$WORK/ios-support" slice
  if [ ! -d "$support" ]; then
    log "fetching BeeWare's Python-Apple-support for the cross venv"
    mkdir -p "$support"
    curl -fsSL --retry 5 -o "$WORK/ios-support.tar.gz" "$SUPPORT_URL"
    echo "$SUPPORT_SHA256  $WORK/ios-support.tar.gz" | shasum -a 256 -c - > /dev/null || die "Python-Apple-support tarball has the wrong sha256"
    tar -xzf "$WORK/ios-support.tar.gz" -C "$support"
  fi
  slice="$(ls -d "$support"/Python.xcframework/"$DEVICE_SLICE" | head -n 1)"
  [ -d "$slice/platform-config/$MULTIARCH" ] || die "no platform-config/$MULTIARCH in BeeWare's package"
  rm -rf "$XVENV"
  "$BUILD_PYTHON" -m venv "$XVENV"
  # Cython for the cross venv itself (a macOS binary, but it only writes C): the pyyaml sdist
  # ships yaml/_yaml.pyx, not the generated C file, and for 3.13 its pyproject asks for Cython.
  "$XVENV/bin/python" -m pip install --quiet --upgrade setuptools wheel "cython>=3.0" > "$LOGS/xvenv-pip.log" 2>&1
  "$XVENV/bin/python" "$slice/platform-config/$MULTIARCH/make_cross_venv.py" "$XVENV" >> "$LOGS/xvenv-pip.log" 2>&1 \
    || die "make_cross_venv failed; see $LOGS/xvenv-pip.log"
  # The same PATH cibuildwheel uses: nothing of Homebrew, so no macOS library leaks in.
  XVENV_ENV=(PATH="$slice/bin:$XVENV/bin:/usr/bin:/bin:/usr/sbin:/sbin:/Library/Apple/usr/bin"
             IPHONEOS_DEPLOYMENT_TARGET="$IOS_MIN" PYTHONDONTWRITEBYTECODE=1)
  XVENV_SLICE="$slice"
  note "cross venv: $("$XVENV/bin/python" -c 'import platform, sysconfig; print(platform.system().lower(), sysconfig.get_platform(), sysconfig.get_config_var("EXT_SUFFIX"))' 2>/dev/null || echo '?')"
}

build_libyaml() {  # $WORK/libyaml-ios: libyaml.a and include/yaml.h for the device
  local src="$WORK/libyaml-src" prefix="$WORK/libyaml-ios" log="$LOGS/libyaml.log"
  local sdk cc cflags ldflags jobs
  [ -f "$prefix/lib/libyaml.a" ] && return 0
  log "building libyaml $LIBYAML_VERSION for arm64-apple-ios"
  sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
  cc="$(xcrun --sdk iphoneos --find clang)"
  cflags="-arch arm64 -mios-version-min=$IOS_MIN -isysroot $sdk -fPIC -O2"
  ldflags="-arch arm64 -isysroot $sdk"
  jobs="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
  mkdir -p "$WORK"
  curl -fsSL --retry 5 -o "$WORK/libyaml.tar.gz" "$LIBYAML_URL"
  rm -rf "$src" "$prefix"
  mkdir -p "$src" "$prefix"
  tar -xzf "$WORK/libyaml.tar.gz" -C "$src" --strip-components=1
  if ! (
    cd "$src" \
      && ./configure --host=aarch64-apple-darwin --disable-shared --enable-static --prefix="$prefix" \
           CC="$cc" CFLAGS="$cflags" LDFLAGS="$ldflags" \
      && make -j"$jobs" \
      && make install
  ) >> "$log" 2>&1; then
    tail -n 40 "$log" >&2
    return 1
  fi
  [ -f "$prefix/lib/libyaml.a" ] || { echo "libyaml.a was not installed" >&2; return 1; }
}

build_libxml2_xslt() {  # $WORK/libxml-ios: static libxml2.a + libxslt.a for arm64-apple-ios
  local prefix="$WORK/libxml-ios" log="$LOGS/libxml2.log"
  local xml_src="$WORK/libxml2-src" xslt_src="$WORK/libxslt-src"
  local sdk cc cflags ldflags jobs
  [ -f "$prefix/lib/libxml2.a" ] && [ -f "$prefix/lib/libxslt.a" ] && return 0
  log "building libxml2 $LIBXML2_VERSION and libxslt $LIBXSLT_VERSION for arm64-apple-ios"
  sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
  cc="$(xcrun --sdk iphoneos --find clang)"
  cflags="-arch arm64 -mios-version-min=$IOS_MIN -isysroot $sdk -fPIC -O2"
  ldflags="-arch arm64 -isysroot $sdk"
  jobs="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
  mkdir -p "$WORK" "$prefix"
  curl -fsSL --retry 5 -o "$WORK/libxml2.tar.xz" "$LIBXML2_URL"
  curl -fsSL --retry 5 -o "$WORK/libxslt.tar.xz" "$LIBXSLT_URL"
  rm -rf "$xml_src" "$xslt_src"
  mkdir -p "$xml_src" "$xslt_src"
  tar -xJf "$WORK/libxml2.tar.xz" -C "$xml_src" --strip-components=1
  tar -xJf "$WORK/libxslt.tar.xz" -C "$xslt_src" --strip-components=1
  if ! (
    cd "$xml_src" \
      && ./configure --host=arm64-apple-darwin --disable-shared --enable-static \
           --without-python --without-lzma --without-icu \
           --with-iconv="$sdk/usr" --with-zlib="$sdk/usr" \
           --prefix="$prefix" CC="$cc" CFLAGS="$cflags" LDFLAGS="$ldflags" \
      && make -j"$jobs" \
      && make install
  ) > "$log" 2>&1; then
    tail -n 40 "$log" >&2
    return 1
  fi
  if ! (
    cd "$xslt_src" \
      && ./configure --host=arm64-apple-darwin --disable-shared --enable-static \
           --without-python --without-crypto \
           --with-libxml-prefix="$prefix" \
           --prefix="$prefix" CC="$cc" CFLAGS="$cflags" LDFLAGS="$ldflags" \
      && make -j"$jobs" \
      && make install
  ) >> "$log" 2>&1; then
    tail -n 40 "$log" >&2
    return 1
  fi
  [ -f "$prefix/lib/libxml2.a" ] && [ -f "$prefix/lib/libxslt.a" ] || { echo "libxml2.a/libxslt.a not installed" >&2; return 1; }
}

legacy_wheel() {  # spec  (the build needs the command line: pyyaml reads --with-libyaml, lxml reads --with-xml2-config)
  local spec="$1" name="${1%%[=<>]*}"
  local log="$LOGS/legacy-$name.log" sdist dir cflags="" ldflags=""
  local setup_args=()
  log "cross venv build of $spec"
  if ! "$BUILD_PYTHON" -m pip download --quiet --no-deps --no-binary :all: -d "$WORK/sdists" "$spec" >> "$log" 2>&1; then
    status_fail "$spec" "no sdist on PyPI; see $log"
    return 0
  fi
  sdist="$(ls -t "$WORK/sdists/${name}-"* 2>/dev/null | head -n 1 || true)"
  dir="$WORK/legacy/$name"
  rm -rf "$dir"
  mkdir -p "$dir"
  tar -xzf "$sdist" -C "$dir" --strip-components=1
  if [ "$name" = pyyaml ]; then
    if ! build_libyaml; then status_fail "$spec" "libyaml did not build; see $LOGS/libyaml.log"; return 0; fi
    cflags="-I$WORK/libyaml-ios/include"
    ldflags="-L$WORK/libyaml-ios/lib"
    setup_args=(--with-libyaml)
  elif [ "$name" = lxml ]; then
    if ! build_libxml2_xslt; then status_fail "$spec" "libxml2/libxslt did not build; see $LOGS/libxml2.log"; return 0; fi
    cflags="-I$WORK/libxml-ios/include/libxml2 -I$WORK/libxml-ios/include"
    ldflags="-L$WORK/libxml-ios/lib -lxml2 -lxslt -lexslt -liconv -lz"
    setup_args=(--with-xml2-config="$WORK/libxml-ios/bin/xml2-config" --with-xslt-config="$WORK/libxml-ios/bin/xslt-config")
  fi
  if ( cd "$dir" && env -u DYLD_LIBRARY_PATH "${XVENV_ENV[@]}" CFLAGS="$cflags" LDFLAGS="$ldflags" \
         python setup.py "${setup_args[@]}" bdist_wheel --dist-dir "$OUT/original" ) >> "$log" 2>&1; then
    status_ok "$spec" "built in a cross venv"
  else
    status_fail "$spec" "setup.py bdist_wheel; see $log"
  fi
}

rust_tools() {
  local target=aarch64-apple-ios
  command -v rustup > /dev/null || { echo "rustup is not installed; the Rust packages are skipped" >&2; return 1; }
  rustup target add "$target" > "$LOGS/rustup.log" 2>&1 || { tail -n 20 "$LOGS/rustup.log" >&2; return 1; }
  # The linker cargo must call for iOS, and what pyo3 needs to find the target's Python:
  # a folder with the libpython it would link and the sysconfigdata of the target.
  local libdir="$WORK/pyo3-lib"
  mkdir -p "$libdir"
  cp -RL "$XVENV_SLICE/lib/libpython$PY_MM.dylib" "$libdir/" 2>/dev/null || true
  cp "$XVENV_SLICE/platform-config/$MULTIARCH/"_sysconfigdata_*.py "$libdir/" 2>/dev/null \
    || cp "$XVENV_SLICE/lib-$PY_MM"*"/python$PY_MM/"_sysconfigdata_*.py "$libdir/" 2>/dev/null || true
  RUST_ENV="CARGO_BUILD_TARGET=$target CARGO_TARGET_AARCH64_APPLE_IOS_LINKER=arm64-apple-ios-clang \
PYO3_CROSS_PYTHON_VERSION=$PY_MM PYO3_CROSS_PYTHON_IMPLEMENTATION=CPython PYO3_CROSS_LIB_DIR=$libdir"
  RUST_TOOLS="cargo rustc"
}

collect() {
  log "installing the wheels into site-packages without their dependencies resolved"
  local wheels=()
  while IFS= read -r wheel; do wheels+=("$wheel"); done < <(ls "$OUT/original/"*.whl 2>/dev/null | sort)
  [ "${#wheels[@]}" -gt 0 ] || die "no wheel was built or downloaded"
  rm -rf "$OUT/site-packages"
  mkdir -p "$OUT/site-packages"
  "$BUILD_PYTHON" -m pip install --quiet --no-deps --upgrade --only-binary=:all: \
    --platform ios_17_0_arm64_iphoneos --platform "$PLATFORM_TAG" --implementation cp --python-version "$PY_MM" --abi cp313 \
    --target "$OUT/site-packages" "${wheels[@]}" > "$LOGS/install.log" 2>&1 \
    || { tail -n 40 "$LOGS/install.log" >&2; die "pip could not unpack the wheels"; }
  note "$(ls "$OUT/site-packages" | wc -l | tr -d ' ') entries in site-packages"

  log "repacking the binary modules into frameworks"
  "$BUILD_PYTHON" "$HERE/repack_wheel.py" "$OUT/site-packages" --out "$OUT" --python-version "$PY_MM" \
    --minimum-ios "$IOS_MIN" --expect-macho --wheels "Resources/python/wheelhouse" 2>&1 | tee "$LOGS/repack.log"
  rm -rf "$OUT/wheels"
  "$BUILD_PYTHON" "$HERE/repack_wheel.py" lean --out "$OUT/wheels" "$OUT/original/"*.whl 2>&1 | tee "$LOGS/lean.log"

  "$BUILD_PYTHON" - "$OUT" "$WORK/status.tsv" "$PLATFORM_TAG" <<'PY' > "$OUT/index.json"
import csv, json, os, sys
out, status, tag = sys.argv[1:4]
index = {"format": 1, "python": "3.13", "platform_tag": tag, "packages": []}
with open(status, encoding="utf-8") as handle:
    for name, state, how in csv.reader(handle, delimiter="\t"):
        index["packages"].append({"requirement": name, "status": state, "source": how})
for name in sorted(os.listdir(os.path.join(out, "original"))):
    if name.endswith(".whl"):
        size = os.path.getsize(os.path.join(out, "original", name))
        index["packages"].append({"wheel": name, "bytes": size})
with open(os.path.join(out, "index.json"), "w", encoding="utf-8") as handle:
    json.dump(index, handle, indent=2)
    handle.write("\n")
PY
}

write_summary() {  # file  asset-name
  {
    echo "### iOS wheelhouse"
    echo
    echo '| Requirement | Status | Source |'
    echo '|---|---|---|'
    awk -F'\t' '{ printf "| %s | %s | %s |\n", $1, $2, $3 }' "$WORK/status.tsv"
    echo
    local count=0 fw
    for fw in "$OUT/Frameworks/"*.framework; do [ -d "$fw" ] && count=$((count + 1)); done
    echo "- binary modules as frameworks: $count"
    echo "- wheels for pip on the device: $(ls "$OUT/wheels" | wc -l | tr -d ' ')"
    echo
    echo '```'
    (cd "$OUT" && du -sh Frameworks site-packages wheels original 2>/dev/null)
    (cd "$(dirname "$1")" && shasum -a 256 "$2.tar.gz")
    echo '```'
  } | tee "$1"
}

main() {
  [ "$(uname -s)" = Darwin ] || die "this script needs macOS with Xcode"
  xcrun --sdk iphoneos --show-sdk-path > /dev/null || die "no iOS SDK"
  mkdir -p "$WORK" "$OUT/original" "$OUT/wheels" "$LOGS"
  rm -f "$WORK/status.tsv"
  : > "$WORK/status.tsv"
  log "installing cibuildwheel $CIBW_VERSION"
  rm -rf "$WORK/cibw"
  "$BUILD_PYTHON" -m venv "$WORK/cibw"
  "$WORK/cibw/bin/pip" install --quiet "cibuildwheel==$CIBW_VERSION" > "$LOGS/cibw-install.log" 2>&1 \
    || { tail -n 30 "$LOGS/cibw-install.log" >&2; die "cibuildwheel did not install"; }

  for spec in $PYPI_IOS; do fetch_wheel "$spec"; done
  for spec in $PURE; do fetch_wheel "$spec" pure; done

  # numpy: the configuration of its own CI (PR #28759): Accelerate for BLAS/LAPACK in
  # ILP64 mode, which needs iOS 16.4, hence the deployment target 17.0; ninja from the
  # host because the PyPI wheel of ninja is a macOS binary; a build directory that is
  # not shared between targets. lxml bundles libxml2/libxslt when asked to.
  local spec environment before tools config_settings
  for spec in $CIBW_CORE; do
    environment=""
    before=""
    tools=""
    config_settings=""
    case "$spec" in
      numpy*)
        environment="IPHONEOS_DEPLOYMENT_TARGET=17.0 INSTALL_OPENBLAS=false"
        before="rm -rf build && sed -i '' 's/allow-noblas=false/allow-noblas=true/g' pyproject.toml && sed -i '' \"s/error('Unknown long double format of size:/longdouble_format = 'IEEE_DOUBLE_LE' #/g\" numpy/_core/meson.build || true"
        tools="ninja"
        config_settings="setup-args=-Dallow-noblas=true build-dir=build"
        ;;
    esac
    cibw "$spec" "$environment" "$tools" "$before" "$config_settings" || true
  done

  if [ "$WHEEL_SET" = rust ] || [ "$WHEEL_SET" = all ]; then
    log "Rust packages (phase 2)"
    if make_cross_venv && rust_tools; then
      for spec in $CIBW_RUST; do
        cibw "$spec" "$RUST_ENV" "$RUST_TOOLS" || true
      done
    else
      for spec in $CIBW_RUST; do status_fail "$spec" "Rust toolchain not ready"; done
    fi
  fi

  log "packages that need the command line"
  if make_cross_venv; then
    for spec in $LEGACY; do legacy_wheel "$spec" || true; done
  else
    for spec in $LEGACY; do status_fail "$spec" "no cross venv"; done
  fi
  if [ -n "$WHEEL_PACKAGES" ]; then
    for spec in $WHEEL_PACKAGES; do cibw "$spec" "" "" || true; done
  fi

  collect
  log "packaging"
  # The release directory: the tarball of the wheelhouse, its checksum, and the small
  # files that are useful without it.
  local release="$WORK/release" run="${GITHUB_RUN_NUMBER:-local}" asset
  asset="wheelhouse-ios-$run"
  rm -rf "$release"
  mkdir -p "$release"
  (cd "$OUT" && tar -czf "$release/$asset.tar.gz" Frameworks site-packages wheels original \
      PyExtManifest.json THIRD_PARTY.md index.json)
  cp "$OUT/PyExtManifest.json" "$OUT/index.json" "$release/"
  write_summary "$release/summary.md" "$asset"
  (cd "$release" && shasum -a 256 "$asset.tar.gz" PyExtManifest.json index.json summary.md > SHA256SUMS && cat SHA256SUMS)
  note "release directory: $release"
}

RUST_ENV=""
RUST_TOOLS=""
XVENV="$WORK/xvenv"
XVENV_SLICE=""
main
