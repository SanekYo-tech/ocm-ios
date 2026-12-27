#!/usr/bin/env bash
# Only the parser: every Swift file of the app and of its tests must be well formed.
# This cannot type-check (that needs the iOS SDK), but a bracket, a quote or a misplaced
# keyword is caught here, in seconds, instead of in a macOS runner.
#
#   docker run --rm -v <repo>:/src:ro -v <dev>:/devtools:ro swift:6.2-noble bash /devtools/swift-parse.sh
set -u
cd /src
failed=0
count=0
for f in Sources/*.swift Tests/Unit/*.swift; do
    count=$((count + 1))
    if ! diag=$(swiftc -parse "$f" 2>&1); then
        echo "== $f"
        echo "$diag" | head -20
        failed=1
    fi
done
if [ "$failed" = 0 ]; then
    echo "parsed $count Swift files: no syntax errors"
fi
exit $failed
