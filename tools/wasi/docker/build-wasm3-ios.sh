#!/bin/sh
# Build the app's WebAssembly interpreter natively (run inside the ocm-wasi image).
#
#   $1 = output path of the executable
#
# This links, unchanged:
#   - holzschu/wasm3 @0e791b3 core + WASI shim (the exact sources that
#     ios_system v3.0.6/3.0.7 compile into Vendor/shell.xcframework), and
#   - ios_system's driver shell_cmds_ios/wasm3.c (v3.0.6),
# with a small compat layer (ios_error.h, ios_compat.c, main.c,
# linux_portability.h) standing in for ios_system itself and for Darwin.
#
# It is compiled with TARGET_OS_IPHONE=1, i.e. the same code paths as on the
# device: descriptors 0/1/2 go through ios_system's thread streams, paths are
# opened relative to the process cwd with a "/"-prefixed retry (no openat),
# the a-Shell extension imports call ios_system/ios_getenv/..., and the driver
# gives the module a 1 MB runtime stack and argv[0] = basename(module).
# Invoke it exactly like ios_system does: `wasm3-ios <module> [args...]`;
# run it from a scratch directory to play the role of the iOS app's cwd ("/").
#
# The file list and flags mirror the fork's own source/CMakeLists.txt
# (BUILD_WASI=simple -> d_m3HasWASI; Release: -O3 -fomit-frame-pointer
# -fno-stack-protector). The fork is a 2021-era wasm3 snapshot: it has no
# m3_scope.c / m3_script.c / m3_stack.c.
set -eu

OUT="${1:-/usr/local/bin/wasm3-ios}"
ROOT=/opt/src/wasm3-ios
SRC=$ROOT/source
DRV=/opt/src/wasm3-ios-driver

# Sanity: we are building the expected revision.
test "$(git -C "$ROOT" rev-parse HEAD)" = "0e791b31dd4335cc8928bec6a74a9c39edcdefad"

for f in m3_bind m3_code m3_compile m3_core m3_env m3_exec m3_function m3_info \
         m3_module m3_parse m3_api_wasi m3_api_libc; do
    test -f "$SRC/$f.c" || { echo "missing $SRC/$f.c" >&2; exit 1; }
done

# Linux portability, applied to a scratch copy (the git checkout is left as is):
# Darwin's struct dirent has d_namlen; glibc does not, so take the length of
# d_name. Behaviour is identical on Darwin, where d_namlen == strlen(d_name).
# This is the only textual change to the fork's sources.
rm -rf /tmp/m3 && mkdir -p /tmp/m3 && cp "$SRC"/*.c "$SRC"/*.h /tmp/m3/
sed -i 's/file_entry\[fd\]->d_namlen/strlen(file_entry[fd]->d_name)/g' /tmp/m3/m3_api_wasi.c
grep -q 'strlen(file_entry\[fd\]->d_name)' /tmp/m3/m3_api_wasi.c

cc -O3 -fomit-frame-pointer -fno-stack-protector -std=gnu99 -Dd_m3HasWASI \
   -DTARGET_OS_IPHONE=1 -DDEBUGINFO=0 -Wall -Wno-unused-parameter \
   -Wno-sign-compare -Wno-incompatible-pointer-types \
   -include "$DRV/linux_portability.h" \
   -I/tmp/m3 -I"$SRC" -I"$SRC/extra" -I"$DRV" \
   /tmp/m3/m3_bind.c /tmp/m3/m3_code.c /tmp/m3/m3_compile.c /tmp/m3/m3_core.c \
   /tmp/m3/m3_env.c /tmp/m3/m3_exec.c /tmp/m3/m3_function.c /tmp/m3/m3_info.c \
   /tmp/m3/m3_module.c /tmp/m3/m3_parse.c \
   /tmp/m3/m3_api_wasi.c /tmp/m3/m3_api_libc.c \
   "$DRV"/wasm3.c "$DRV"/ios_compat.c "$DRV"/main.c \
   -lm -o "$OUT"
rm -rf /tmp/m3

echo "built $OUT"
