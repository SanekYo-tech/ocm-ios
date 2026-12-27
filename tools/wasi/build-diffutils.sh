#!/usr/bin/env bash
# build-diffutils.sh - GNU diffutils (diff, diff3, sdiff, cmp) for wasm32-wasi.
#
# All four are single-process tools; `diff` on large inputs uses temporary
# files (mkstemp in $TMPDIR, default /tmp) like on Unix. `--from-file`/
# `--to-file` avoid directory recursion helpers; no helper processes exist.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=diffutils
gnu_autotools_build "$TOOL"
gnu_export "$TOOL" src/diff diff
gnu_export "$TOOL" src/diff3 diff3
gnu_export "$TOOL" src/sdiff sdiff
gnu_export "$TOOL" src/cmp cmp
end_timer "$TOOL"
