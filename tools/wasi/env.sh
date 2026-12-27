# env.sh - common cross-compilation environment for all tools/wasi build scripts.
#
# Target: WASI preview 1 (wasm32-wasip1) built with upstream wasi-sdk 34.0, so
# that the modules load in the wasm3 build embedded in ios_system (see README).
#
# Sourced by common.sh; override any variable via the environment, e.g.
#   OCM_OPT=-O2 OCM_STACK_SIZE=8388608 tools/wasi/build.sh coreutils

: "${WASI_SDK_PATH:=/opt/wasi-sdk}"
export WASI_SDK_PATH
export WASI_SYSROOT="$WASI_SDK_PATH/share/wasi-sysroot"
# wasi-sdk >= 25 calls the preview-1 triple wasm32-wasip1 (wasm32-wasi is an
# alias). Autoconf's canonical spelling of the same thing:
export WASI_TARGET="${WASI_TARGET:-wasm32-wasip1}"
export WASI_HOST_TRIPLE="${WASI_HOST_TRIPLE:-wasm32-unknown-wasi}"

WASI_BIN="$WASI_SDK_PATH/bin"
# CC/CXX carry the target and sysroot so that every build system (autoconf,
# cmake, hand-written Makefiles, busybox Kbuild) uses them without patching.
export CC="$WASI_BIN/clang --target=$WASI_TARGET --sysroot=$WASI_SYSROOT"
export CXX="$WASI_BIN/clang++ --target=$WASI_TARGET --sysroot=$WASI_SYSROOT"
export AR="$WASI_BIN/llvm-ar"
export RANLIB="$WASI_BIN/llvm-ranlib"
export NM="$WASI_BIN/llvm-nm"
export STRIP="$WASI_BIN/llvm-strip"
export OBJCOPY="$WASI_BIN/llvm-objcopy"
export LD="$WASI_BIN/wasm-ld"

# --- optimisation -----------------------------------------------------------
# -Os: wasm3 compiles every function it executes at run time, so smaller code
# also means faster start-up; set OCM_OPT=-O2 for compute-bound tools.
# -std=gnu17: current autoconf puts `-std=gnu23` into $CC, and under C23 the
# <stdbool.h> of wasi-libc no longer defines __bool_true_false_are_defined,
# which the gnulib snapshot shipped with older releases (tar 1.35, gzip 1.15,
# gawk, ...) rejects. C17 is the common denominator of all the tools here;
# packages that name their own -std (xz) still get theirs, later on the line.
# (The command execution model - a module exporting _start that calls main(),
# which is what wasm3 and ios_system look for - is the only model of the
# wasm32-wasip1 triple; wasi-sdk 34's clang no longer accepts -mexec-model.)
export OCM_OPT="${OCM_OPT:--Os}"
export CFLAGS="$OCM_OPT -std=gnu17"
export CXXFLAGS="$OCM_OPT -std=gnu++17"

# --- wasi-libc "opt-in" emulation libraries ---------------------------------
# wasi-libc only provides these families when the matching macro is defined
# while compiling AND the matching library is linked. They are pure-software
# emulations: signal handlers are never delivered, mmap is malloc, the pid is
# a constant.
export OCM_EMUL_DEFINES="-D_WASI_EMULATED_SIGNAL -D_WASI_EMULATED_MMAN -D_WASI_EMULATED_GETPID -D_WASI_EMULATED_PROCESS_CLOCKS"
export OCM_EMUL_LIBS="-lwasi-emulated-signal -lwasi-emulated-mman -lwasi-emulated-getpid -lwasi-emulated-process-clocks"
export CPPFLAGS="$OCM_EMUL_DEFINES"

# --- linear-memory layout ---------------------------------------------------
# wasm3 does not check the linear-memory (C) stack for overflow. With
# --stack-first the stack is placed at the very start of memory, so an
# overflow runs into address 0 and traps ("out of bounds memory access")
# instead of silently corrupting data. 1 MiB is ~8x the default 64 KiB and
# costs nothing but initial memory. Note that wasm3's own runtime stack
# (ios_system: 1 MiB) separately caps recursion at a few thousand frames.
export OCM_STACK_SIZE="${OCM_STACK_SIZE:-1048576}"
# Initial memory: left to the linker, which sizes it to hold the stack plus
# the static data (a fixed 2 MiB turned out too small for bzip2). Set
# OCM_INITIAL_MEMORY to override.
if [ -n "${OCM_INITIAL_MEMORY:-}" ]; then
    _OCM_INITIAL="-Wl,--initial-memory=$OCM_INITIAL_MEMORY"
else
    _OCM_INITIAL=""
fi
# Cap linear memory so that a runaway command fails with "out of memory"
# instead of taking the whole app down (commands run in-process on iOS).
# 256 MiB. With a declared maximum, malloc() beyond it fails cleanly on
# wasm3, wasm3 (ios_system fork) and wasmtime (verified).
export OCM_MAX_MEMORY="${OCM_MAX_MEMORY:-268435456}"
# --wrap: the app's wasm3 does not implement poll_oneoff, which wasi-libc
# uses for nanosleep/sleep/poll/select. shim/ocmwasi.c provides a clock-based
# stand-in, otherwise `sleep 1` aborts with "missing imported function".
export LDFLAGS="-Wl,--stack-first -Wl,-z,stack-size=$OCM_STACK_SIZE $_OCM_INITIAL -Wl,--max-memory=$OCM_MAX_MEMORY -Wl,--wrap=__imported_wasi_snapshot_preview1_poll_oneoff"

# --- compatibility layer ----------------------------------------------------
# libocmwasi.a (built from shim/ocmwasi.c): the pieces of POSIX that wasi-libc
# 34 does not have at all and that GNU code expects to link: fork/exec/wait,
# signal sets and sigaction, user/group identity, setjmp for programs that
# cannot avoid it (busybox ash). Everything either fails with ENOSYS or is a
# harmless constant; see the file for details.
export LDLIBS="-locmwasi $OCM_EMUL_LIBS"

# --- reproducibility --------------------------------------------------------
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"
export LC_ALL=C.UTF-8
export TZ=UTC
