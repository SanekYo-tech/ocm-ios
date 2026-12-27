#!/usr/bin/env bash
# How CPython 3.13.18 links a static-module build: MODLIBS, the framework rule, and what
# makesetup writes. Runs a host configure (Linux) on the already unpacked and patched source.
#
#   docker run --rm -v ocm-python-engine-work:/work ocm-devbox:latest bash /work/rehearse-link.sh
set -euo pipefail
SRC=/work/linkcheck/src
BUILD=/work/linkcheck/build
if [ ! -d "$SRC" ]; then
  mkdir -p "$SRC" "$BUILD"
  tar -zxf /work/rehearsal/downloads/Python-3.13.18.tgz --strip-components=1 -C "$SRC"
  (cd "$SRC" && patch --force --forward -p1 < /work/rehearsal/beeware/patch/Python/Python.patch) > /work/linkcheck/patch.log 2>&1
fi
cd "$BUILD"
MODULE_BUILDTYPE=static "$SRC/configure" --disable-test-modules --with-system-libmpdec > /work/linkcheck/configure.log 2>&1 || { tail -30 /work/linkcheck/configure.log; exit 1; }
echo "--- Makefile variables after configure ---"
grep -E '^(MODLIBS|LIBS|SYSLIBS|MODULE_BUILDTYPE|LIBRARY|LDLIBRARY|BLDLIBRARY|LINKFORSHARED|LIBEXPAT|LIBMPI|MODULE__)' Makefile | head -40
echo "--- rules that link an executable or a dylib ---"
grep -n -B2 -A8 -E '^\$\(BUILDPYTHON\):|PYTHONFRAMEWORK\):|^\$\(LIBRARY\):' Makefile | head -80
echo "--- Modules/Setup written by makesetup / configure ---"
ls Modules/Setup* 2>/dev/null
grep -n -E '^_ssl|^_sqlite3|^zlib|^_ctypes|^_decimal|^_bz2|^_lzma|^pyexpat' Modules/Setup 2>/dev/null | head -20
echo "--- makesetup: where module libraries go ---"
grep -n -E 'MODLIBS|libs' "$SRC/Modules/makesetup" | head -20
