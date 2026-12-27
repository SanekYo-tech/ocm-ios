#!/usr/bin/env bash
# build-bzip2.sh - bzip2 1.0.8 (libbz2 + bzip2 + bzip2recover) for wasm32-wasi.
#
# bzip2 ships a hand-written Makefile whose link line puts -lbz2 last, so the
# script compiles the library with the Makefile (compiler/flags overridden)
# and then links the two programs itself to get the library order right.
#
# Patches (patches/bzip2/): 0001 copying the timestamps and the mode onto the
# output is best effort: utime()/fchmod() answer ENOSYS (wasi-libc) or EINVAL
# (ios_system) on WASI; before, every in-place `bzip2 FILE` deleted its own
# archive with "I/O or other error, bailing out".
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=bzip2
IFS='|' read -r _ VER TB SHA U1 U2 <<<"$(pin "$TOOL")"
src="$(prepare_src "$TOOL" "$VER" "$TB" "$SHA" "$U1" "$U2")"
ensure_compat_lib
start_timer "$TOOL"

cd "$src"
rm -f libbz2.a bzip2 bzip2recover *.o
make -j"$JOBS" libbz2.a \
    CC="$CC" AR="$AR" RANLIB="$RANLIB" \
    CFLAGS="$CFLAGS $CPPFLAGS -Wall -Winline -D_FILE_OFFSET_BITS=64" \
    LDFLAGS="$LDFLAGS"

$CC $CFLAGS $CPPFLAGS -D_FILE_OFFSET_BITS=64 -c bzip2.c -o bzip2.o
$CC $CFLAGS $CPPFLAGS -D_FILE_OFFSET_BITS=64 -c bzip2recover.c -o bzip2recover.o
$CC $CFLAGS $LDFLAGS -o bzip2 bzip2.o libbz2.a $LDLIBS
$CC $CFLAGS $LDFLAGS -o bzip2recover bzip2recover.o $LDLIBS

gnu_export "$TOOL" "$src/bzip2" bzip2
gnu_export "$TOOL" "$src/bzip2recover" bzip2recover
end_timer "$TOOL"
