#!/usr/bin/env bash
# build-patch.sh - GNU patch for wasm32-wasip1.
#
# Works on regular files: patch reads the original, writes the result to a
# temporary file in the same directory and renames it over the target (WASI
# has rename). Backup suffixes, `-p<n>`, `--dry-run`, `-u`/`-c`/`-e` diffs and
# fuzz all work. `-t`/interactive questions read from stdin; there is no tty.
# The permissions of the patched file are not restored (WASI has no chmod).
#
# Patches (patches/patch/): 0001 gnulib's opendirat() renamed (clashes with
# wasi-libc's); 0002 set_file_attributes() no longer fails when chmod()
# answers ENOSYS (it did so after writing the output: "Failed to set the
# permissions of file f.oXXXXXX", exit status 2, target unchanged).
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=patch
gnu_autotools_build "$TOOL"
gnu_export "$TOOL" src/patch patch
end_timer "$TOOL"
