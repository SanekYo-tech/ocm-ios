#!/usr/bin/env bash
# build-coreutils.sh - GNU coreutils for wasm32-wasip1, one module per command.
#
# ios_system passes the module path as argv[0], so nothing can dispatch by
# name: every command is exported as its own <name>.wasm3 (no single binary).
#
# Cross-compiling coreutils only needs the usual configure treatment: no NLS,
# no threads, no extended attributes/ACLs/capabilities (WASI has neither), no
# GMP (factor falls back to C). Process-related commands link against the
# shim's failing fork/exec (see shim/ocmwasi_process.c).
#
# Patches (patches/coreutils/):
#   0001 gnulib's opendirat() renamed (clashes with wasi-libc's).
#   0002 a file operand is read through its own stream/descriptor instead of
#        freopen()/fd_reopen(): both need descriptor renumbering, which neither
#        wasi-libc (no dup2) nor ios_system's wasm3 (no fd_renumber) offers.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=coreutils
gnu_autotools_build "$TOOL" \
    --disable-threads --disable-acl --disable-xattr --disable-libcap \
    --without-selinux --without-libgmp

# wasi-libc keeps its long-double printf/scanf code in an archive of its own
# (-lc-printscan-long-double, 17 KB); without it vfprintf() answers
# "Support for formatting long double values is currently disabled" and traps
# ("unreachable executed"). Only these programs format or parse a long double:
#   seq      every non-integer step, -s, -f, -w (seq 1 5 alone is integer-only)
#   printf   %e %f %g (gnulib's vasnprintf goes through long double)
#   sort     -g (strtold)
#   od       -t fL
#   numfmt   %Lf formats, --debug
#   getlimits  the long double limits
# Everything else stays 17 KB smaller.
cd "$BUILD_ROOT/$TOOL-$(pin "$TOOL" | cut -d'|' -f2)/build-ocm"
gnu_relink -lc-printscan-long-double src/seq src/printf src/sort src/od src/numfmt src/getlimits

# One module per command: every executable in src/ (anything but the build's
# own .o/.Po files, which carry the same \0asm magic) becomes <name>.wasm3.
exported=0
for f in $(find src -maxdepth 1 -type f ! -name '*.o' ! -name '*.Po' ! -name '*.Plo' ! -name '*.a' | sort); do
    head -c 4 "$f" | grep -qa 'asm' || continue
    export_wasm "$f" "$(basename "$f")" "$TOOL"
    exported=$((exported + 1))
done
# executables also built in libexec/ (none today, kept for symmetry)
for f in $(find libexec -maxdepth 1 -type f 2>/dev/null | sort); do
    head -c 4 "$f" | grep -qa 'asm' || continue
    export_wasm "$f" "$(basename "$f")" "$TOOL"
    exported=$((exported + 1))
done
end_timer "$TOOL"
log "coreutils: exported $exported commands"
