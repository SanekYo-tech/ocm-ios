#!/usr/bin/env bash
# Checks the sed the build applies to the configured Makefile: the framework rule must gain
# MODLIBS, whatever its exact tail. Continuation of rehearse-link.sh.
set -u
BUILD=/work/linkcheck/build
cd "$BUILD"
echo "--- framework rule before ---"
n=$(grep -n -F 'PYTHONFRAMEWORK):' Makefile | head -1 | cut -d: -f1); sed -n "$((n + 4)),$((n + 9))p" Makefile
cp Makefile /tmp/Makefile.before
sed -i -e 's/-framework CoreFoundation \$(LIBS)/-framework CoreFoundation $(LIBS) $(MODLIBS)/' Makefile
echo "--- after ---"
n=$(grep -n -F 'PYTHONFRAMEWORK):' Makefile | head -1 | cut -d: -f1); sed -n "$((n + 4)),$((n + 9))p" Makefile
grep -q -- '-framework CoreFoundation $(LIBS) $(MODLIBS)' Makefile && echo "check: found" || echo "check: NOT found"
echo "--- what MODLIBS resolves to on a host static build (after make) ---"
make -s Modules/config.c >/dev/null 2>&1 || true
grep -n -E '^LOCALMODLIBS=' Makefile | cut -c1-200
make -n Python.framework 2>/dev/null | grep -o -- '-framework CoreFoundation.*' | head -2
