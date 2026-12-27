#!/usr/bin/env bash
# The link rules of the configured Makefile (continuation of rehearse-link.sh).
set -u
BUILD=/work/linkcheck/build
cd "$BUILD"
echo "--- MODLIBS family ---"
grep -n -E '^(MODLIBS|LOCALMODLIBS|BASEMODLIBS|LIBS|SYSLIBS|LDLIBRARY|BLDLIBRARY) *=' Makefile
echo "--- lines mentioning MODLIBS ---"
grep -n 'MODLIBS' Makefile | head -20
echo "--- BUILDPYTHON rule ---"
n=$(grep -n -F '$(BUILDPYTHON):' Makefile | head -1 | cut -d: -f1); sed -n "${n},$((n + 8))p" Makefile
echo "--- framework rule ---"
n=$(grep -n -F 'Python:' Makefile | head -3); echo "$n"
n=$(grep -n -F 'PYTHONFRAMEWORK):' Makefile | head -1 | cut -d: -f1); [ -n "$n" ] && sed -n "${n},$((n + 12))p" Makefile
echo "--- Modules/Setup: static modules with libraries ---"
grep -n -E '^\*static\*|_ssl|_sqlite3|zlib|_ctypes|_decimal|_bz2|_lzma|pyexpat|_hashlib' Modules/Setup | head -30
echo "--- Modules/Setup.bootstrap / makesetup output files ---"
ls -la Modules/Setup* Modules/config.c 2>/dev/null | head
echo "--- makesetup: the lines that collect libraries ---"
grep -n -E 'MODLIBS|libs|BASEMODLIBS|LOCALMODLIBS' /work/linkcheck/src/Modules/makesetup | head -30
