#!/usr/bin/env bash
# build.sh [tool ...] - build the WASI command-line tools (runs inside the
# ocm-wasi container; use build.ps1 from Windows).
#
#   tools/wasi/build.sh                 # everything
#   tools/wasi/build.sh grep sed gzip   # a subset
#
# Each tool's output goes to $LOG_DIR/build-<tool>.log, its wall-clock time to
# $LOG_DIR/timing/<tool>.txt and its modules to $OUT_DIR/<name>.wasm3.
# Sources and build trees live in the cache volume and are reused, so a
# second run only rebuilds what changed; delete /cache/build/<tool>-* in the
# volume (or `docker volume rm ocm-wasi-cache`) to build from scratch.
set -uo pipefail

cd "$(dirname "$0")"
LOG_DIR="${LOG_DIR:-/logs}"
ALL=(busybox coreutils findutils grep sed diffutils gawk tar gzip bzip2 xz zip patch openssl)
if [ $# -gt 0 ]; then tools=("$@"); else tools=("${ALL[@]}"); fi

status=0
for t in "${tools[@]}"; do
    script="build-$t.sh"
    if [ ! -f "$script" ]; then
        echo "FAIL $t: no $script" >&2
        status=1
        continue
    fi
    logf="$LOG_DIR/build-$t.log"
    (
        echo "=== $t: start $(date -u +%FT%TZ) jobs=${JOBS:-default} ==="
        bash "$script"
        rc=$?
        echo "=== $t: end $(date -u +%FT%TZ) rc=$rc ==="
        exit $rc
    ) >>"$logf" 2>&1
    if [ $? -eq 0 ]; then
        echo "OK   $t  $(tr '\n' ' ' < "$LOG_DIR/timing/$t.txt")"
    else
        echo "FAIL $t  (see $logf)"
        status=1
    fi
done
exit $status
