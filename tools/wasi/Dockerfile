# ---------------------------------------------------------------------------
# ocm-wasi: toolchain image for building Unix command-line tools to
# WebAssembly (WASI preview 1) so that an iOS app can run them through the
# wasm3 interpreter embedded in ios_system (see tools/wasi/README.md).
#
# Contents (everything pinned; tarballs are verified with SHA-256):
#   - upstream wasi-sdk 34.0 (clang 22 / wasi-libc)  -> /opt/wasi-sdk
#   - wasm3, upstream master @28ecb9a (stock CLI)   -> /usr/local/bin/wasm3
#   - the app's exact interpreter: holzschu/wasm3 @0e791b3 (the submodule
#     ios_system v3.0.6/3.0.7 builds into Vendor/shell.xcframework) plus
#     ios_system's own driver shell_cmds_ios/wasm3.c (v3.0.6), compiled
#     natively with a small Linux compat layer -> /usr/local/bin/wasm3-ios
#   - wasmtime v52.0.1 (binary release, second interpreter)
#   - autotools, cmake, ninja, and the usual GNU build dependencies
#
# Why upstream wasi-sdk and not holzschu/wasi-sdk (the a-Shell fork):
#   1. The fork's only usable release ("wasi-sdk-aShell-22", wasi-sdk 33 +
#      LLVM 22.1) ships macOS binaries only: bin/clang-22 and bin/lld are
#      Mach-O universal files (x86_64 + arm64), which cannot run here.
#   2. The fork's libc replaces WASI's environ/getcwd/chdir/mkstemp/system with
#      a-Shell-specific host imports (wasi_snapshot_preview1.ashell_getenv,
#      ashell_getcwd, ...). Modules built with it only run on ios_system's
#      wasm3 build, not on stock wasm3, wasmtime or any other WASI runtime.
#      a-Shell's own CI builds its GNU tools with upstream wasi-sdk 34 too.
# ---------------------------------------------------------------------------
FROM ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09

ARG DEBIAN_FRONTEND=noninteractive
ENV TZ=UTC \
    LANG=C.UTF-8 \
    WASI_SDK_PATH=/opt/wasi-sdk \
    WASMTIME_HOME=/opt/wasmtime \
    PATH=/opt/wasi-sdk/bin:/opt/wasmtime/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# --- OS packages -----------------------------------------------------------
# wabt (wasm-objdump, wasm2wat) and binaryen (wasm-opt) are used to inspect
# modules (imports, memory limits) and are not needed to build them.
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential git curl ca-certificates xz-utils zstd libzstd-dev \
        cmake ninja-build pkg-config \
        autoconf automake libtool gettext texinfo gperf bison flex \
        python3 perl file rsync patch bc time zip unzip bzip2 \
        wabt binaryen xxd openssl less \
    && rm -rf /var/lib/apt/lists/*

# --- wasi-sdk 34.0 (upstream, Linux x86_64) ---------------------------------
# https://github.com/WebAssembly/wasi-sdk/releases/tag/wasi-sdk-34
# Same archive and checksum as a-Shell-commands' CI (.github/workflows/wasm-pkg.yml).
ARG WASI_SDK_TAG=wasi-sdk-34
ARG WASI_SDK_VERSION=34.0
ARG WASI_SDK_SHA256=b761e3a0721dbae9c09a0059e5fdb2bf917d1b4a8a7b430fb3b5aafb0984b2c4
RUN test "$(uname -m)" = x86_64 \
    && curl -fsSL --retry 8 --retry-delay 5 --retry-all-errors -C - \
         -o /tmp/wasi-sdk.tar.gz \
         "https://github.com/WebAssembly/wasi-sdk/releases/download/${WASI_SDK_TAG}/wasi-sdk-${WASI_SDK_VERSION}-x86_64-linux.tar.gz" \
    && echo "${WASI_SDK_SHA256}  /tmp/wasi-sdk.tar.gz" | sha256sum -c --strict - \
    && mkdir -p /opt/wasi-sdk \
    && tar -xzf /tmp/wasi-sdk.tar.gz --strip-components=1 -C /opt/wasi-sdk \
    && rm /tmp/wasi-sdk.tar.gz

# --- wasmtime v52.0.1 (binary release) -------------------------------------
# https://github.com/bytecodealliance/wasmtime/releases/tag/v52.0.1
ARG WASMTIME_VERSION=v52.0.1
ARG WASMTIME_SHA256=d9ba28a44c5eef07c6ca9290264433087895a601aef48ba7ea37d92922fdca9b
RUN mkdir -p /opt/wasmtime \
    && curl -fsSL --retry 8 --retry-delay 5 --retry-all-errors -C - \
         -o /tmp/wasmtime.tar.xz \
         "https://github.com/bytecodealliance/wasmtime/releases/download/${WASMTIME_VERSION}/wasmtime-${WASMTIME_VERSION}-x86_64-linux.tar.xz" \
    && echo "${WASMTIME_SHA256}  /tmp/wasmtime.tar.xz" | sha256sum -c --strict - \
    && tar -xJf /tmp/wasmtime.tar.xz --strip-components=1 -C /opt/wasmtime \
    && mkdir -p /opt/wasmtime/bin && mv /opt/wasmtime/wasmtime /opt/wasmtime/bin/wasmtime \
    && rm /tmp/wasmtime.tar.xz

# --- wasm3 sources ---------------------------------------------------------
# Upstream master (the "reference" interpreter, stock CLI):
ARG WASM3_COMMIT=28ecb9af6d2040e474a70f7cb7f43666740141fb
# holzschu's fork at the commit ios_system v3.0.6 and v3.0.7 pin as a submodule
# (https://github.com/holzschu/ios_system -> wasm3):
ARG WASM3_IOS_COMMIT=0e791b31dd4335cc8928bec6a74a9c39edcdefad
# ios_system's driver, tag v3.0.6 (byte-identical in v3.0.7):
ARG IOS_WASM3_C_SHA256=95be4385749f652241994c6346412846474647224ddd7807ad531d90af294094
RUN git clone -q https://github.com/wasm3/wasm3 /opt/src/wasm3 \
    && git -C /opt/src/wasm3 checkout -q "${WASM3_COMMIT}" \
    && git -C /opt/src/wasm3 rev-parse HEAD | grep -q "^${WASM3_COMMIT}$" \
    && git clone -q https://github.com/holzschu/wasm3 /opt/src/wasm3-ios \
    && git -C /opt/src/wasm3-ios checkout -q "${WASM3_IOS_COMMIT}" \
    && git -C /opt/src/wasm3-ios rev-parse HEAD | grep -q "^${WASM3_IOS_COMMIT}$" \
    && mkdir -p /opt/src/wasm3-ios-driver \
    && curl -fsSL --retry 8 --retry-delay 5 --retry-all-errors \
         -o /opt/src/wasm3-ios-driver/wasm3.c \
         "https://raw.githubusercontent.com/holzschu/ios_system/v3.0.6/shell_cmds_ios/wasm3.c" \
    && echo "${IOS_WASM3_C_SHA256}  /opt/src/wasm3-ios-driver/wasm3.c" | sha256sum -c --strict -

# Stock wasm3 CLI from upstream master.
RUN cmake -S /opt/src/wasm3 -B /opt/src/wasm3/build -DCMAKE_BUILD_TYPE=Release -DDEBUGINFO=OFF > /tmp/wasm3-cmake.log \
    && cmake --build /opt/src/wasm3/build --target wasm3 -j"$(nproc)" > /tmp/wasm3-build.log 2>&1 \
    && install -m 755 /opt/src/wasm3/build/wasm3 /usr/local/bin/wasm3 \
    && rm -rf /opt/src/wasm3/build

# The app's interpreter, natively (fork + ios_system driver + compat layer).
COPY docker/wasm3-ios-compat/ /opt/src/wasm3-ios-driver/
COPY docker/build-wasm3-ios.sh /opt/src/build-wasm3-ios.sh
RUN sh /opt/src/build-wasm3-ios.sh /usr/local/bin/wasm3-ios

WORKDIR /work
