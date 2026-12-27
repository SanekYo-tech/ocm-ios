#!/usr/bin/env bash
# build-tar.sh - GNU tar for wasm32-wasi.
#
# Plain archives work (create/extract/list/update; compressed formats are
# detected and reported, not decompressed). Compression needs helper programs
# run through fork/exec, which cannot exist here, so `-z`, `-j`, `-J` fail at
# run time. Compress/decompress with a pipe through the gzip/xz modules:
#     tar cf - dir | gzip -c > dir.tar.gz
#     gzip -dc dir.tar.gz | tar xf -
# External compressors are disabled so configure does not look for them.
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=tar
gnu_autotools_build "$TOOL" --disable-threads \
    --without-gzip --without-bzip2 --without-xz --without-lzma --without-zstd \
    --without-compress --without-label --without-selinux --disable-acl --disable-xattr
gnu_export "$TOOL" src/tar tar
end_timer "$TOOL"
