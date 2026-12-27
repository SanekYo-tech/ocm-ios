#!/usr/bin/env bash
# Rehearses the download/pin stage of build-static-cpython.sh on Linux, where the cross
# build itself cannot run: every input must be found, pinned and unpacked.
#
#   docker run --rm -v <repo>:/src:ro -v ocm-python-engine-work:/work ocm-devbox:latest bash /src/tools/python/rehearse-fetch.sh
set -euo pipefail
command -v shasum >/dev/null 2>&1 || ln -s "$(command -v sha256sum)" /usr/local/bin/shasum
HERE=/src/tools/python
WORK=/work/rehearsal
mkdir -p "$WORK"
source <(sed -e '/^main() {/,$d' "$HERE/build-static-cpython.sh")
LOCK="$HERE/deps.lock"
fetch_inputs
echo "VERSIONS: $bzip2_VERSION $xz_VERSION $mpdecimal_VERSION $openssl_VERSION $libffi_VERSION"
echo "DEP_VERSIONS: $DEP_VERSIONS"
ls -la "$DL" | sed -n '1,25p'
echo "--- BeeWare Makefile pins ---"
grep -E '^(BZIP2|XZ|MPDECIMAL|OPENSSL|LIBFFI|PYTHON)_VERSION' "$BEEWARE/Makefile"
echo "--- patch dir ---"
ls "$BEEWARE/patch/Python/" | head -20
echo "--- CPython tarball unpacks and the patch applies (dry run, first 3 hunks) ---"
mkdir -p "$WORK/src" && tar -zxf "$DL/Python-$CPYTHON.tgz" --strip-components=1 -C "$WORK/src"
(cd "$WORK/src" && patch --dry-run --force --forward -p1 < "$BEEWARE/patch/Python/Python.patch" > "$WORK/patch-dryrun.log" 2>&1 && echo "patch dry-run: clean") || { echo "patch dry-run FAILED"; tail -20 "$WORK/patch-dryrun.log"; }
find "$WORK/src" -name '*.rej' | head -5
if [ -d "$WORK/src/Platforms/Apple/iOS/Resources/bin" ]; then apple="$WORK/src/Platforms/Apple/iOS"; elif [ -d "$WORK/src/iOS/Resources/bin" ]; then apple="$WORK/src/iOS"; else apple=none; fi
echo "apple resources dir: $apple"; ls "$apple/Resources" 2>/dev/null | head
echo "--- the dependency stage of every target: unpack and check the static libraries ---"
for target in $TARGETS; do
  inst="$WORK/inst-${target%.*}.${target#*.}"
  rm -rf "$inst" && mkdir -p "$inst"
  unpack_deps "${target%.*}" "${target#*.}" "$inst"
  echo "$target: $(find "$inst" -name '*.a' | xargs -n1 basename | sort | tr '\n' ' ')"
done
