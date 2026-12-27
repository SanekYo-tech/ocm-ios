#!/usr/bin/env bash
# build-findutils.sh - GNU findutils (find, xargs) for wasm32-wasi.
#
# `find` itself works: it is a single process walking the tree. Everything
# that needs a child fails at run time, cleanly: `-exec ... ;`, `-exec ... +`
# and `-ok` (fork/exec return ENOSYS, see shim/ocmwasi_process.c), so do
# `xargs` and `find -print0 | xargs -0`. Use find's `-printf`/`-delete` and
# pipes to other wasm commands instead.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=findutils
gnu_autotools_build "$TOOL" --disable-threads
gnu_export "$TOOL" find/find find
gnu_export "$TOOL" xargs/xargs xargs
end_timer "$TOOL"
