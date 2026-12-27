#!/usr/bin/env bash
# build-gzip.sh - GNU gzip for wasm32-wasi.
#
# Only the `gzip` module is exported: gunzip/zcat are the same program
# selected through argv[0], which ios_system always sets to the module path.
# Use `gzip -d` / `gzip -cd`. In-memory and on-disk compression, `.gz`
# headers with name/timestamp, `--rsyncable` and `lzip`-free operation all
# work; `gzip -l`, `-t`, `-v` too. zdiff/zgrep are shell scripts, not built.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=gzip
gnu_autotools_build "$TOOL"
gnu_export "$TOOL" gzip gzip
end_timer "$TOOL"
