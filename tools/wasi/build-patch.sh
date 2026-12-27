#!/usr/bin/env bash
# build-patch.sh - GNU patch for wasm32-wasi.
#
# Works on regular files: patch reads the original, writes the result to a
# temporary file in the same directory and renames it over the target (WASI
# has rename). Backup suffixes, `-p<n>`, `--dry-run`, `-u`/`-c`/`-e` diffs and
# fuzz all work. `-t`/interactive questions read from stdin; there is no tty.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=patch
gnu_autotools_build "$TOOL"
gnu_export "$TOOL" src/patch patch
end_timer "$TOOL"
