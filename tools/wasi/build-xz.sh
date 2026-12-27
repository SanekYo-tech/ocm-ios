#!/usr/bin/env bash
# build-xz.sh - xz (liblzma + xz, xzdec, lzmainfo) for wasm32-wasi.
#
# Static liblzma only (no shared objects in WASI), no threads, no NLS.
# xz/xzdec handle stdin/stdout and files; the preset dictionary sizes fit in
# the 256 MiB memory cap up to preset -9 (-9e needs ~700 MiB to *compress*
# and fails there with "Cannot allocate memory"; decompression of -9e streams
# needs 64 MiB and works). `xz --list`, `-t`, multi-block files work.
# xzcat/unxz are argv[0] aliases of xz and are not exported: use `xz -dc`.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=xz
gnu_autotools_build "$TOOL" --disable-shared --enable-static --disable-threads
gnu_export "$TOOL" src/xz/xz xz
gnu_export "$TOOL" src/xzdec/xzdec xzdec
gnu_export "$TOOL" src/lzmainfo/lzmainfo lzmainfo
end_timer "$TOOL"
