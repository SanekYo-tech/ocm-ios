#!/usr/bin/env bash
# build-sed.sh - GNU sed for wasm32-wasi.
#
# `sed -i` works: WASI can rename (path_rename), and the temporary file is
# created next to the target. `-i` on a file inside a directory the host did
# not grant write access to fails with "Permission denied", as on Unix.
# `-e w file`, read/write and hold space all work in a single process.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=sed
gnu_autotools_build "$TOOL"
gnu_export "$TOOL" sed/sed sed
end_timer "$TOOL"
