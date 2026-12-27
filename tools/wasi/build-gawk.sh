#!/usr/bin/env bash
# build-gawk.sh - GNU gawk for wasm32-wasi.
#
# Extensions are disabled (no dynamic loading in WASI) and NLS is off.
# `print | "cmd"` / `getline cmd` compile: popen() is a shim that returns
# NULL, so those constructs report "cannot open pipe" at run time. Everything
# else (arrays, regexes, functions, printf, pipes from stdin/stdout) is a
# single process and works.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=gawk
gnu_autotools_build "$TOOL" --disable-extensions
gnu_export "$TOOL" gawk gawk
end_timer "$TOOL"
