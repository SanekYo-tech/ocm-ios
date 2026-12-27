#!/usr/bin/env bash
# build-coreutils.sh - GNU coreutils for wasm32-wasi, one module per command.
#
# ios_system passes the module path as argv[0], so nothing can dispatch by
# name: every command is exported as its own <name>.wasm3 (no single binary).
#
# Cross-compiling coreutils only needs the usual configure treatment: no NLS,
# no threads, no extended attributes/ACLs/capabilities (WASI has neither), no
# GMP (factor falls back to C). Process-related commands link against the
# shim's failing fork/exec (see shim/ocmwasi_process.c).
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=coreutils
gnu_autotools_build "$TOOL" \
    --disable-threads --disable-acl --disable-xattr --disable-libcap \
    --without-selinux --without-libgmp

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
