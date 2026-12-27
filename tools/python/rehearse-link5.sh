#!/usr/bin/env bash
# Rehearses the static check of build-static-cpython.sh on the configured host tree.
set -u
src=/work/linkcheck/build
{
  grep 'MODULE_BUILDTYPE' "$src/config.status"
  grep -n -E '^\*(static|shared)\*' "$src/Modules/Setup.stdlib"
  echo "inittab entries: $(grep -c 'PyInit_' "$src/Modules/config.c")"
}
value="$(sed -n 's/^S\["MODULE_BUILDTYPE"\]="\(.*\)"$/\1/p' "$src/config.status")"
echo "parsed value: [$value]"
[ "$value" = static ] && echo "check 1: static" || echo "check 1: FAILED"
for module in _ssl zlib _sqlite3 _ctypes _decimal; do
  if grep -q "{\"$module\", PyInit_$module}" "$src/Modules/config.c"; then echo "  $module: in the inittab"; else echo "  $module: MISSING"; fi
done
