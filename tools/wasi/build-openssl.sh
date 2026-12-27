#!/bin/bash
# build-openssl.sh - OpenSSL 3.5 LTS command-line tool for wasm32-wasi.
#
# OpenSSL has no WASI target; linux-generic32 is the closest (generic 32-bit
# POSIX) and Configure only needs the compiler and flags overridden. What is
# switched off, and why:
#   no-asm        no assembler for wasm32; the C implementations are used
#   no-threads    single-threaded target (ios_system runs the command in one
#                 thread; there is no pthread_create in WASI)
#   no-async      no fibers/setjmp-based context switching
#   no-sock       WASI has no sockets: s_client/s_server etc. are not built
#   no-ui-console no tty to prompt on; passwords come from -passin
#   no-dso no-module  no dynamic loading; the legacy provider is compiled in
#   no-shared     static libcrypto/libssl only
#   no-tests no-docs
# Everything else is stock OpenSSL: x509, rsa, ec, dgst, enc, genrsa, req,
# verify, pkcs12, ... use getentropy() for randomness (wasi random_get).
set -euo pipefail
. "$(dirname "$0")/common.sh"

TOOL=openssl
IFS='|' read -r _ VER TB SHA U1 U2 <<<"$(pin "$TOOL")"
src="$(prepare_src "$TOOL" "$VER" "$TB" "$SHA" "$U1" "$U2")"
ensure_compat_lib
start_timer "$TOOL"

cd "$src"
if [ ! -f Makefile ]; then
    # Toolchain via the environment (Configure refuses make variables mixed
    # with flags on the command line); -Os is a command-line option.
    CC="$CC" AR="$AR" RANLIB="$RANLIB" CPPFLAGS="$CPPFLAGS" LDFLAGS="$LDFLAGS" \
    ./Configure linux-generic32 "$OCM_OPT" \
        no-asm no-threads no-async no-sock no-ui-console no-dso no-module no-shared \
        no-tests no-docs no-engine \
        --prefix=/usr --openssldir=/etc/ssl --libdir=lib
fi
make -j"$JOBS" build_programs

gnu_export "$TOOL" apps/openssl openssl
end_timer "$TOOL"
