#!/usr/bin/env bash
# build-grep.sh - GNU grep for wasm32-wasi.
#
# Only the `grep` module is exported: egrep/fgrep are the same program
# selected through argv[0], and ios_system always passes the module path
# ("<name>.wasm3") there. Use `grep -E` / `grep -F`. Likewise `-z` and -Z
# cannot work (they spawn gzip); pipe through the gzip module instead.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=grep
gnu_autotools_build "$TOOL" --disable-perl-regexp
gnu_export "$TOOL" src/grep grep
end_timer "$TOOL"
