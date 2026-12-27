# common.sh - helpers shared by all build-*.sh scripts.
#
# Sourced by the scripts; they run inside the ocm-wasi container with:
#   /wasi   tools/wasi (this directory), read-only
#   /cache  named volume ocm-wasi-cache: tarballs + build trees
#   /out    output directory (bind mount): <name>.wasm3 files
#   /logs   build logs (bind mount)

WASI_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$WASI_ROOT/env.sh"

# shim/include/ holds completion headers placed in front of the system ones:
# <setjmp.h> (never jumps; wasm3 rejects the real thing), <signal.h>,
# <unistd.h>, <sys/stat.h>, <sys/wait.h>, <stdlib.h>, <time.h>, <termios.h>:
# the pieces of POSIX that wasi-libc 34 dropped (see the files for details).
export CPPFLAGS="$CPPFLAGS -I$WASI_ROOT/shim/include"

: "${CACHE_DIR:=/cache}"
: "${OUT_DIR:=/out}"
: "${LOG_DIR:=/logs}"
: "${JOBS:=$(nproc)}"
export CACHE_DIR OUT_DIR LOG_DIR JOBS
DL_DIR="$CACHE_DIR/dl"
BUILD_ROOT="$CACHE_DIR/build"
mkdir -p "$DL_DIR" "$BUILD_ROOT" "$OUT_DIR" "$LOG_DIR/timing"

log() { printf '[%s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

# pin <name>: print the matching versions.sh line
pin() { grep -E "^$1\|" "$WASI_ROOT/versions.sh" | head -1 || die "no pin for $1"; }

# start_timer <tool> / end_timer <tool> [status]: wall-clock build time per tool
start_timer() { _T0=$(date +%s); echo "start=$(date -u +%FT%TZ)" > "$LOG_DIR/timing/$1.txt"; }
end_timer() {
    local t1=$(date +%s)
    printf 'seconds=%d\nstatus=%s\n' "$((t1 - _T0))" "${2:-ok}" >> "$LOG_DIR/timing/$1.txt"
}

# fetch <tarball> <sha256> <url>...: download into the cache with checksum
fetch() {
    local tb="$1" sha="$2" f; shift 2
    f="$DL_DIR/$tb"
    if [ -f "$f" ] && echo "$sha  $f" | sha256sum -c --strict - >/dev/null 2>&1; then
        log "cached $tb"; return 0
    fi
    local u
    for u in "$@"; do
        log "downloading $u"
        rm -f "$f"
        if curl -fSL --retry 8 --retry-delay 5 --retry-all-errors --connect-timeout 30 --max-time 1800 -C - -o "$f" "$u" \
           && echo "$sha  $f" | sha256sum -c --strict - >/dev/null 2>&1; then
            return 0
        fi
        log "download/checksum failed for $tb from $u"
    done
    rm -f "$f"
    die "could not fetch $tb"
}

# prepare_src <name> <version> <tarball> <sha256> <url>...: unpack (once) into
# $BUILD_ROOT/<name>-<version>, apply tools/wasi/patches/<name>/*.patch once,
# and echo the source directory.
prepare_src() {
    local name="$1" ver="$2" tb="$3" sha="$4"; shift 4
    local src="$BUILD_ROOT/$name-$ver"
    if [ ! -d "$src" ]; then
        fetch "$tb" "$sha" "$@"
        tar -xf "$DL_DIR/$tb" -C "$BUILD_ROOT" || die "unpack $tb"
    fi
    [ -d "$src" ] || die "source dir $src missing after unpack"
    apply_patches "$name" "$src"
    echo "$src"
}

# apply_patches <tool> <srcdir>: each patch carries a comment explaining why.
# One stamp per patch (<srcdir>/.ocm-patches-applied/<patch>), so that a patch
# added later is applied to a tree that was unpacked and patched before. A
# patch edited after it was applied is not re-applied: delete its stamp (or
# the build tree) for that.
apply_patches() {
    local tool="$1" src="$2" d p stampdir base
    d="$WASI_ROOT/patches/$tool"
    stampdir="$src/.ocm-patches-applied"
    [ -d "$d" ] || return 0
    # the first version kept one stamp file for the whole directory
    if [ -f "$stampdir" ]; then rm -f "$stampdir"; fi
    mkdir -p "$stampdir"
    for p in "$d"/*.patch; do
        [ -e "$p" ] || continue
        base="$(basename "$p")"
        [ -f "$stampdir/$base" ] && continue
        if patch -l -d "$src" -R -p1 --batch --dry-run -s -f < "$p" >/dev/null 2>&1; then
            log "patches/$tool/$base already applied"
            touch "$stampdir/$base"
            continue
        fi
        log "applying patches/$tool/$base"
        patch -l -d "$src" -p1 --batch --no-backup-if-mismatch < "$p" >&2 \
            || die "patch $base failed"
        touch "$stampdir/$base"
    done
}

# Use wasi-sdk's config.sub/config.guess (newer than most tarballs', and they
# know the wasm32-wasi triple) where the package carries them.
refresh_config_scripts() {
    local src="$1" d
    for d in "$src/build-aux" "$src" "$src/config" "$src/scripts"; do
        if [ -f "$d/config.sub" ]; then cp /opt/wasi-sdk/share/misc/config.sub "$d/config.sub"; fi
        if [ -f "$d/config.guess" ]; then cp /opt/wasi-sdk/share/misc/config.guess "$d/config.guess"; fi
    done
}

# ensure_compat_lib: build shim/*.c into $BUILD_ROOT/shim/libocmwasi.a (one
# archive member per group) when any source is newer than the archive.
COMPAT_DIR="$BUILD_ROOT/shim"
ensure_compat_lib() {
    local need=0 f o
    local lib="$COMPAT_DIR/libocmwasi.a"
    for f in "$WASI_ROOT"/shim/*.c "$WASI_ROOT"/shim/include/setjmp.h; do
        if [ ! -f "$lib" ] || [ "$f" -nt "$lib" ]; then need=1; fi
    done
    if [ "$need" = 1 ]; then
        log "building libocmwasi.a"
        mkdir -p "$COMPAT_DIR"
        # only ocmwasi_*.c: gnulib_getlocalename.c is compiled inside package
        # build trees (see gnu_autotools_build)
        for f in "$WASI_ROOT"/shim/ocmwasi_*.c; do
            o="$COMPAT_DIR/$(basename "${f%.c}").o"
            $CC $CFLAGS $CPPFLAGS -Wall -Wextra -Wno-unused-parameter -c "$f" -o "$o" || die "compat: $f"
        done
        rm -f "$lib"
        $AR rcs "$lib" "$COMPAT_DIR"/ocmwasi_*.o || die "compat archive"
    fi
    export LDFLAGS="$LDFLAGS -L$COMPAT_DIR"
}

# export_wasm <src> <outname> <tool>: strip, validate, install as
# $OUT_DIR/<outname>.wasm3 and record it in $LOG_DIR/artifacts.tsv
export_wasm() {
    local src="$1" name="$2" tool="$3" tmp="$OUT_DIR/.$2.tmp" size sha
    [ -f "$src" ] || die "export_wasm: $src not found"
    head -c 4 "$src" | grep -q 'asm' || die "export_wasm: $src is not a wasm module"
    cp "$src" "$tmp"
    $STRIP --strip-all "$tmp" || die "strip $src"
    wasm-validate "$tmp" >/dev/null || die "$tmp is not valid after strip"
    mv -f "$tmp" "$OUT_DIR/$name.wasm3"
    size=$(stat -c %s "$OUT_DIR/$name.wasm3")
    sha=$(sha256sum "$OUT_DIR/$name.wasm3" | cut -d' ' -f1)
    # one line per module: replace the previous record of a rebuilt module.
    # Exact match on the file name: "[.wasm3" must not be read as a regex.
    if [ -f "$LOG_DIR/artifacts.tsv" ]; then
        if awk -F'\t' -v n="$name.wasm3" '$2 != n' "$LOG_DIR/artifacts.tsv" > "$LOG_DIR/artifacts.tsv.new"; then
            mv -f "$LOG_DIR/artifacts.tsv.new" "$LOG_DIR/artifacts.tsv"
        else
            rm -f "$LOG_DIR/artifacts.tsv.new"
        fi
    fi
    printf '%s\t%s\t%s\t%s\n' "$tool" "$name.wasm3" "$size" "$sha" >> "$LOG_DIR/artifacts.tsv"
    log "exported $name.wasm3 ($size bytes)"
}

# gnu_autotools_build <tool> [configure options...]
#
# The common shape of the GNU tools: unpack the pinned release, apply
# patches/<tool>/, configure out-of-tree with --host=wasm32-unknown-wasi and
# the environment from env.sh, make. Extra options are appended to configure.
# Leaves GNU_SRC and the current directory (the build tree) set.
gnu_autotools_build() {
    local tool="$1" ver tb sha u1 u2 u3
    shift
    IFS='|' read -r _ ver tb sha u1 u2 u3 <<<"$(pin "$tool")"
    GNU_SRC="$(prepare_src "$tool" "$ver" "$tb" "$sha" "$u1" "$u2" "$u3")"
    ensure_compat_lib
    start_timer "$tool"
    local build="$BUILD_ROOT/$tool-$ver/build-ocm"
    mkdir -p "$build"
    cd "$build"
    refresh_config_scripts "$GNU_SRC"
    if [ ! -f Makefile ]; then
        # Cache answers for the few tests that would otherwise try to run a
        # program (not possible when cross-compiling):
        #  gl_cv_func_strcasecmp_works: strcasecmp() is libc's, and fine.
        #  gl_cv_func_posix_spawnp_secure_exec: there is no posix_spawn at all.
        #  ac_cv_type_getgroups: gid_t, so that gnulib's getgroups replacement
        #    gets the prototype wasi-libc no longer provides.
        "$GNU_SRC/configure" \
            --host="$WASI_HOST_TRIPLE" \
            --build="$(sh /opt/wasi-sdk/share/misc/config.guess)" \
            --prefix=/usr --disable-nls --disable-rpath --disable-dependency-tracking \
            "$@" \
            gl_cv_func_strcasecmp_works="guessing yes" \
            gl_cv_func_posix_spawnp_secure_exec=yes \
            ac_cv_type_getgroups=gid_t \
            LIBS="$LDLIBS"
    fi
    # gnulib's getlocalename_l-unsafe.c cannot be built on WASI ("Please port
    # gnulib getlocalename_l-unsafe.c to your platform!"): drop that one object
    # and link shim/gnulib_getlocalename.c in its place (only the C/POSIX
    # locale exists; same approach as a-Shell-commands' gnu-env build). An
    # edit of the generated Makefiles in the build tree only. Which Makefile
    # compiles it differs: lib/Makefile for most packages, gnulib-tests/ too
    # for sed, the top-level Makefile for coreutils (non-recursive layout,
    # config.h lives in lib/ there).
    local extra_objs="" mk d hdr cfgd
    hdr=$(find "$GNU_SRC" -name getlocalename_l-unsafe.h | head -1)
    cfgd=$(find "$build" -maxdepth 2 -name config.h | head -1)
    [ -n "$hdr" ] && [ -n "$cfgd" ] || true
    for mk in $(find . -name Makefile | sort); do
        d=$(dirname "$mk")
        grep -qE 'am__objects_[0-9]+ *=.*getlocalename_l-unsafe|_OBJECTS *=.*getlocalename_l-unsafe|_SOURCES *=.*getlocalename_l-unsafe' "$mk" || continue
        if [ ! -f "$d/.ocm-localename" ]; then
            log "gnulib: replacing getlocalename_l-unsafe.c with shim/gnulib_getlocalename.c ($d)"
            sed -i -E 's| *getlocalename_l-unsafe\.c||g; s|([A-Za-z0-9_/.-]*_a-\|[a-z0-9_/]+/)?getlocalename_l-unsafe\.\$\(OBJEXT\)||g' "$mk"
            touch "$d/.ocm-localename"
        fi
        [ -f "$d/ocm-getlocalename.o" ] || \
            ( cd "$d" && $CC $CFLAGS $CPPFLAGS -DHAVE_CONFIG_H -I. -I"$(dirname "$cfgd")" -I"$(dirname "$hdr")" \
              -c "$WASI_ROOT/shim/gnulib_getlocalename.c" -o ocm-getlocalename.o ) \
            || die "gnulib getlocalename replacement"
        extra_objs="$extra_objs $PWD/$d/ocm-getlocalename.o"
    done
    make -j"$JOBS" ${extra_objs:+LIBS="$LDLIBS $extra_objs"}
    # the LIBS value of this build, for gnu_relink
    GNU_LINK_LIBS="$LDLIBS $extra_objs"
}

# gnu_relink <library> <program>...: link the named programs of the last
# gnu_autotools_build again, with <library> appended to LIBS (run it in that
# build tree: `cd` back into it first). wasi-libc splits a few optional
# pieces into archives of their own, and an archive is linked only where it
# is named: the 17 KB of long-double printf/scanf code does not belong in
# every module, only in the programs that format or parse a long double.
# The program is removed first: make does not notice a changed LIBS by itself.
gnu_relink() {
    local lib="$1" prog
    shift
    for prog in "$@"; do
        rm -f "$prog"
        make "$prog" LIBS="$GNU_LINK_LIBS $lib" || die "relink $prog with $lib"
    done
}

# gnu_export <tool> <path-in-build-tree> <outname>...: install each
# <name>.wasm3 (by default the basename of the path).
gnu_export() {
    local tool="$1" path="$2" name; shift 2
    for name in "$@"; do
        export_wasm "$path" "$name" "$tool"
    done
}
