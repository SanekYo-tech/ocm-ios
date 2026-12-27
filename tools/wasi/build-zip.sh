#!/usr/bin/env bash
# build-zip.sh - Info-ZIP zip 3.0 and unzip 6.0 for wasm32-wasi.
#
# Both ship hand-written unix/Makefiles whose `generic` target runs a probing
# shell script; the flags it would derive are given explicitly instead:
#   -DUNIX            the Unix variant (vs. DOS/Win/VMS/... sources in-tree)
#   -D_GNU_SOURCE     POSIX declarations (mkstemp, isatty, ...) that the 2008
#                     code expects without feature test macros
#   -DNO_LCHOWN -DNO_LCHMOD   lchown/lchmod do not exist in wasi-libc
#   -DUIDGID_NOT_OTHER  UID/GID fields are 32-bit
#   -DUNICODE_SUPPORT -DUNICODE_WCHAR -DDIRENT   UTF-8 names, dirent.h
#   -DLARGE_FILE_SUPPORT  64-bit file offsets and Zip64. Without it unix/osdep.h
#                     makes zoff_t = off_t (64-bit) but uzoff_t = unsigned long
#                     (32-bit), and zip refuses to start: "zip error: Not
#                     supported (uzoff_t not same size as zoff_t)". unzip gets
#                     the same define so both sides agree on the offset type.
# Only `zip` and `unzip` are exported: zipcloak needs crypt(), and
# funzip/zipnote/zipsplit/unzipsfx are argv[0] siblings or of little use.
# Creating and extracting archives works, including "stored"/"deflated"
# entries, directories, timestamps and `-d`, `-l`, `-t`. File permissions
# cannot be restored (WASI has no chmod): unzip reports a warning for entries
# with mode bits.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=zip
IFS='|' read -r _ ZVER ZTB ZSHA ZU1 <<<"$(pin zip)"
IFS='|' read -r _ UVER UTB USHA UU1 <<<"$(pin unzip)"
ensure_compat_lib
start_timer "$TOOL"

# Info-ZIP tarballs unpack to zip30/ and unzip60/, not <name>-<version>.
zsrc="$BUILD_ROOT/zip30"
usrc="$BUILD_ROOT/unzip60"
for pair in "zip30|$ZTB|$ZSHA|$ZU1" "unzip60|$UTB|$USHA|$UU1"; do
    IFS='|' read -r d tb sha u <<<"$pair"
    if [ ! -d "$BUILD_ROOT/$d" ]; then
        fetch "$tb" "$sha" "$u"
        tar -xf "$DL_DIR/$tb" -C "$BUILD_ROOT"
    fi
done
apply_patches zip "$zsrc"
apply_patches unzip "$usrc"

# "compile C with the target compiler" is the whole cross toolchain here
CPPCMD="$WASI_SDK_PATH/bin/clang --target=$WASI_TARGET --sysroot=$WASI_SYSROOT -E"
# Both packages are pre-C99 code that relies on implicit declarations
# (isatty, tzset, ...); clang 15+ makes those errors.
OLDCFLAGS="$CFLAGS -Wno-implicit-function-declaration"
DEFS="-D_GNU_SOURCE -DUNIX -DUNICODE_SUPPORT -DUNICODE_WCHAR -DDIRENT -DLARGE_FILE_SUPPORT -DUIDGID_NOT_OTHER -DNO_LCHOWN -DNO_LCHMOD"

# --- zip 3.0 ---------------------------------------------------------------
cd "$zsrc"
rm -f *.o zip zipnote zipcloak zipsplit
make -f unix/Makefile zip \
    CC="$CC" BIND="$CC" AS="$CC -c" CPP="$CPPCMD" \
    CFLAGS="$OLDCFLAGS $CPPFLAGS -I. $DEFS" \
    LFLAGS1="$LDFLAGS" LFLAGS2="$LDLIBS"
gnu_export "$TOOL" "$zsrc/zip" zip

# --- unzip 6.0 -------------------------------------------------------------
# unzip's ttyio.c only takes the termios route (shim/include/termios.h) when
# told to; otherwise it includes the BSD <sgtty.h>. And it calls lseek()
# without a prototype (wasm-ld: "function signature mismatch: lseek"; off_t
# is 64-bit here): force <unistd.h> in so that offsets are converted.
cd "$usrc"
rm -f *.o unzip funzip unzipsfx
make -f unix/Makefile unzip \
    CC="$CC" LD="$CC" AS="$CC -c" CPP="$CPPCMD" \
    CFLAGS="$OLDCFLAGS $CPPFLAGS -include unistd.h -I. $DEFS -DHAVE_TERMIOS_H -DUSE_POSIX_TERMIOS -DUSE_UNSHRINK" \
    LFLAGS1="$LDFLAGS" LF2="$LDLIBS"
gnu_export "$TOOL" "$usrc/unzip" unzip
end_timer "$TOOL"
