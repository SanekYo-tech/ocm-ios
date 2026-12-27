#!/usr/bin/env bash
# What in a configured tree says the modules are static (continuation of rehearse-link.sh).
set -u
BUILD=/work/linkcheck/build
cd "$BUILD"
echo "--- Modules/Setup.stdlib: head ---"
head -5 Modules/Setup.stdlib
echo "--- occurrences of the build-type markers ---"
grep -n -E '^\*(static|shared)\*' Modules/Setup.stdlib Modules/Setup.local Modules/Setup 2>/dev/null | head
echo "--- configure's own record ---"
grep -n 'MODULE_BUILDTYPE' Makefile Modules/Setup.stdlib config.status 2>/dev/null | head -8
echo "--- config.c: the inittab built from Setup (static modules are listed) ---"
grep -c 'PyInit_' Modules/config.c
grep -n -E '_ssl|_sqlite3|zlib|_ctypes|_decimal' Modules/config.c | head -8
