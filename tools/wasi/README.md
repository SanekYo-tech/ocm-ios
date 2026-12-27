# tools/wasi - Unix command-line tools as WebAssembly (WASI) for ios_system

This directory builds standard Unix tools to `wasm32-wasip1` modules that the
app can run through the wasm3 interpreter embedded in its vendored ios_system
(`Vendor/shell.xcframework`, ios_system 3.0.6). The modules are plain WASI
preview-1 "command" modules: a file named `<command>.wasm3` on ios_system's
`PATH` is run as `<command>`.

Everything is built and tested in Docker (image `ocm-wasi`). Nothing in the
repository outside `tools/wasi/` is touched.

```
tools/wasi/
  Dockerfile            toolchain image (wasi-sdk, wasm3 x2, wasmtime, autotools)
  build.ps1             Windows entry point: image + build (+ test, + manifest)
  build.sh [tool...]    builds tools inside the container (sourced scripts below)
  env.sh                cross environment: compiler, flags, link layout
  common.sh             helpers: pinned download, patches, export, gnulib fixes
  versions.sh           pinned tarballs with SHA-256 and mirrors
  build-<tool>.sh       one per tool (busybox, coreutils, findutils, grep, sed,
                        diffutils, gawk, tar, gzip, bzip2, xz, zip, patch, openssl)
  patches/<tool>/*.patch  minimal source patches, each with a comment explaining why
  shim/                 compatibility layer linked into every module:
                        ocmwasi_*.c + include/ headers in front of wasi-libc's
  docker/               sources to build the app's exact wasm3 natively (wasm3-ios)
  test/run_tests.py     smoke tests under wasm3-ios, wasm3 (master) and wasmtime
  make_manifest.py      writes MANIFEST.md / MANIFEST.json into the output directory
```

Outputs go to `%LOCALAPPDATA%\Temp\opencode\wasi\out\` (bind-mounted as `/out`):
one `<name>.wasm3` per command, `busybox.wasm3`, `MANIFEST.md`, `MANIFEST.json`.
Logs go to `...\wasi\logs\`.

## Rebuild

```powershell
# from the repository root (PowerShell; the machine's execution policy blocks .ps1
# files, hence -ExecutionPolicy Bypass)
powershell -ExecutionPolicy Bypass -File ocm-ios\tools\wasi\build.ps1            # all tools
powershell -ExecutionPolicy Bypass -File ocm-ios\tools\wasi\build.ps1 -Tools grep,sed,gzip
powershell -ExecutionPolicy Bypass -File ocm-ios\tools\wasi\build.ps1 -Test       # build + smoke tests + MANIFEST
powershell -ExecutionPolicy Bypass -File ocm-ios\tools\wasi\build.ps1 -TestOnly   # tests + MANIFEST only
powershell -ExecutionPolicy Bypass -File ocm-ios\tools\wasi\build.ps1 -RebuildImage
```

`build.ps1` builds `ocm-wasi` if missing, creates the cache volume
`ocm-wasi-cache` (sources and build trees, reused across runs), then runs
`docker run --rm` (never `-it`) with `tools\wasi` mounted read-only at `/wasi`,
the cache volume at `/cache`, the output directory at `/out` and the logs at
`/logs`. Sources are downloaded once per volume; every tarball is checked
against the SHA-256 in `versions.sh`. Delete the volume (`docker volume rm
ocm-wasi-cache`) to build everything from scratch; reproducibility of the
resulting modules was checked by rebuilding from a fresh volume (same SHA-256
for every module, see MANIFEST.md).

Overrides: `-Jobs N` (parallel make jobs, default 12), `-OutDir`, `-LogDir`,
and for the scripts themselves `OCM_OPT=-O2`, `OCM_STACK_SIZE`,
`OCM_MAX_MEMORY`, `OCM_INITIAL_MEMORY` (see `env.sh`).

## Test one binary

Inside the container (`docker run --rm -it ocm-wasi` on a terminal, or
`docker run --rm ocm-wasi sh -c ...`), with the outputs mounted at `/out`:

```sh
# the app's interpreter, exactly as ios_system invokes it (cwd plays the iOS app's "/")
mkdir -p /tmp/sb && cd /tmp/sb && wasm3-ios /out/grep.wasm3 -c foo /etc/hosts
# upstream wasm3 (master) and wasmtime for comparison
wasm3 --stack-size 1048576 /out/grep.wasm3 -c foo /etc/hosts
wasmtime --dir /etc::/etc /out/grep.wasm3 -c foo /etc/hosts
# busybox applets: by name, or through a copy/symlink named <applet>.wasm3
wasm3-ios /out/busybox.wasm3 sort file
cp /out/busybox.wasm3 ./ls.wasm3 && wasm3-ios ./ls.wasm3 -l
```

`python3 /wasi/test/run_tests.py` runs the whole smoke-test set under the
three engines and writes `/logs/results.json`; `python3 /wasi/make_manifest.py`
turns it into the manifest.

## Toolchain

| piece | version | why |
|---|---|---|
| wasi-sdk | **34.0** (upstream, clang 23.1, wasi-libc of 2026-08) | holzschu's a-Shell fork (`wasi-sdk-aShell-22`, based on wasi-sdk 33) was tried first and rejected: its only release ships **macOS Mach-O binaries** (`bin/clang-22`, `bin/lld` are Mach-O universal files), so it cannot run in a Linux container; moreover its libc replaces `getenv`/`getcwd`/`chdir`/`system` with a-Shell-specific imports (`wasi_snapshot_preview1.ashell_getenv`, ...), which only a-Shell's own runtime provides. a-Shell's own CI builds its GNU tools with upstream wasi-sdk 34 too. |
| wasm3 (the app's) | holzschu/wasm3 @`0e791b3` (2026-09-23) + ios_system 3.0.6 `shell_cmds_ios/wasm3.c` | the exact sources compiled into `shell.xcframework` (the `wasm3` submodule of ios_system v3.0.6 and v3.0.7). Built natively as `wasm3-ios` with a small compat layer (`docker/`) so that the real interpreter can be tested on Linux. It is a 2021-era wasm3 snapshot with ios_system patches, **not** wasm3 master. |
| wasm3 (reference) | upstream master @`28ecb9a` (v0.9.2, 2026-09-29) | stock CLI, for comparison. Its WASI layer is *less* complete than the fork's (see below). |
| wasmtime | v52.0.1 binary release | second, complete interpreter for cross-checking. |

Image: `ocm-wasi`, 1.9 GB (`ubuntu:24.04` + wasi-sdk + wasmtime + build tools).

## What every module is built with (`env.sh`)

* `-Os -std=gnu17`: wasm3 compiles each function the first time it is
  executed, so smaller code also starts faster. C17 because current autoconf
  puts `-std=gnu23` into `CC`, under which the gnulib shipped with older
  releases (tar 1.35, gawk, gzip 1.15, ...) rejects `<stdbool.h>`.
* `-Wl,--stack-first -Wl,-z,stack-size=1048576`: the C stack (1 MiB instead of
  wasi-sdk's 64 KiB) is placed at the very start of linear memory, so an
  overflow traps with "out of bounds memory access" instead of silently
  corrupting data (verified: with the default layout a deep recursion prints
  its output and then crashes). wasm3's *own* runtime stack (ios_system: 1 MiB)
  separately caps recursion at a few thousand nested calls.
* `-Wl,--max-memory=268435456`: linear memory may grow to 256 MiB. With a
  declared maximum, an oversized `malloc` fails cleanly ("out of memory") on
  wasm3, the ios_system fork and wasmtime alike (verified with 250 MB ok /
  300 MB failing). Commands run **in-process** on iOS, so this is what keeps
  a runaway command from taking the whole app down. Initial memory is left to
  the linker (stack + static data). wasm3 supports `memory.grow` (the fork:
  `d_m3MaxLinearMemoryPages 65536`, i.e. no cap of its own); without a
  declared maximum a module grew to 1.5 GiB under `wasm3-ios`.
* `-Wl,--wrap=__imported_wasi_snapshot_preview1_poll_oneoff`: the app's wasm3
  does not implement `poll_oneoff` (its source marks it "TODO?"), which
  wasi-libc uses for `nanosleep`/`sleep`/`usleep`/`poll`/`select`. Without the
  wrap, `sleep 1` aborts with `Error: missing imported function
  ('wasi_snapshot_preview1.poll_oneoff')`. `shim/ocmwasi_poll.c` waits on the
  clock instead (busy-wait; there is nothing to block on).
* `-lwasi-emulated-signal -lwasi-emulated-mman -lwasi-emulated-getpid
  -lwasi-emulated-process-clocks` (with the matching `-D_WASI_EMULATED_*`):
  wasi-libc's opt-in emulations - `signal()`/`raise()` (handlers only run
  through `raise()`), a malloc-based `mmap`, a constant pid, process clocks.
  There is **no** process emulation in wasi-sdk 34 (`fork`/`exec` are not
  provided at all; the shim supplies failing versions).
* `-locmwasi`: the compatibility layer below.
* `-mexec-model=command` is the only execution model of the `wasm32-wasip1`
  triple (a module exporting `_start` that runs `main` and exits - what wasm3
  and ios_system look for); wasi-sdk 34's clang no longer accepts the flag.

## Compatibility layer (`shim/`)

wasi-libc 34 is much narrower than wasi-libc 24/25 (which a-Shell's tools were
built against): it has no `setjmp`, no `mkstemp`, no user/group database, no
terminals, and it no longer even *declares* `getuid`, `fchown`, `umask`,
`popen`, `qsort_r`, `isatty`, ... The layer is one static library with one
member per group, so a program only gets the groups it references:

| file | provides |
|---|---|
| `ocmwasi_process.c` | `fork`/`vfork`/`exec*`/`posix_spawn` fail with ENOSYS, `waitpid` with ECHILD, `system`/`popen` fail. Programs report "cannot fork" instead of failing to build or link. |
| `ocmwasi_signals.c` | `sigaction`, `sigprocmask`, sigset ops, `sigaltstack`, `sigwait` as no-ops/failures, `kill` EPERM (nothing but `raise()` is ever delivered). |
| `ocmwasi_identity.c` | uid/gid fixed to 501 ("mobile" on iOS), `getppid` 1, all `getpw*`/`getgr*` lookups fail (ENOENT): names stay numeric. |
| `ocmwasi_misc.c` | `mkstemp`/`mkdtemp`/`mktemp` (removed from wasi-libc), `tzset` no-op, `timezone` = 0, `umask`, `alarm`, `fchdir`/`chown`/`fchown` failing, and a constructor that **sets the working directory from `$PWD`** (see "Working directory"). |
| `ocmwasi_poll.c` | the `poll_oneoff` stand-in (sleep = busy-wait on the clock; waiting on descriptors = ENOSYS). |
| `ocmwasi_setjmp.c` + `include/setjmp.h` | a setjmp that never jumps: `setjmp` returns 0, `longjmp` exits with status 2. wasi-libc's setjmp needs the exception-handling proposal, which the app's wasm3 refuses to parse. |
| `ocmwasi_termios.c` + `include/termios.h` | the termios API reporting ENOTTY (`tcgetattr`...), `struct winsize`/`TIOCGWINSZ`. |
| `ocmwasi_resource.c` + `include/sys/resource.h` | `struct rlimit`, `getrlimit` (RLIMIT_NOFILE = 4096, else EINVAL), `setrlimit` EPERM. |
| `ocmwasi_netdb.c` + `include/netdb.h` | name resolution that always fails. |
| `ocmwasi_mntent.c` + `include/mntent.h` | no mount table. |
| `ocmwasi_syslog.c` + `include/syslog.h` | `openlog`/`syslog`/`closelog` no-ops (no `/dev/log`). |
| `ocmwasi_unix_stubs.c` | `statfs`, utmp/utmpx, `prctl`, `sendfile`, `setresuid`, `setsid`, `sync`, `clock_settime`, pseudo-terminals, scheduler, `sysinfo`, the socket API, `hstrerror`. |
| completion headers in `include/` | `<signal.h>`, `<unistd.h>`, `<sys/stat.h>`, `<sys/wait.h>`, `<stdlib.h>`, `<stdio.h>`, `<time.h>`, `<sys/socket.h>`, `<sys/ioctl.h>`, `<sched.h>`, `<sys/sysinfo.h>`, `<pwd.h>`, `<grp.h>`, `<paths.h>`, `<sys/sysmacros.h>`, `<sys/statfs.h>`, `<utmp.h>`, `<utmpx.h>`, `<sys/prctl.h>`, `<sys/sendfile.h>`: `include_next` of wasi-libc's header plus the declarations/constants it lacks. |
| `gnulib_getlocalename.c` | compiled inside each GNU package: replaces gnulib's `getlocalename_l-unsafe.c`, which has no WASI port ("Please port gnulib ... to your platform!"). Only the C/POSIX locale exists. |

Patches, one per tool, each with a comment: busybox (`.wasm3` suffix), openssl
(`speed -multi` needs fork), xz (`mythread_sigmask` under WASI), and grep,
patch, tar, findutils (gnulib's four-argument `opendirat()` renamed, because
wasi-libc declares a two-argument `opendirat()`).

## How ios_system runs a `.wasm3` file (from the sources, ios_system 3.0.6/3.0.7)

Command lookup (`ios_system.m`, "search for 4 possibilities"): for each
directory of `PATH` it tries `name`, then `name.wasm3`, then `name.wasm`.
Inside the app bundle the executable bit is ignored; outside, `stat()` must
succeed. For a `.wasm3` file it builds `argv = ["wasm3", "<full path>", args...]`
and runs its own `wasm3` command (`shell_cmds_ios/wasm3.c`), which:

* reads the module and creates a runtime with a **1 MiB stack**
  (`argStackSize = 4 * 256*1024`);
* links `SpecTest`, `LibC` and `WASI` (`m3_LinkWASI`, holzschu's
  `source/m3_api_wasi.c`), then calls `_start`. A module without `_start`
  does not run;
* passes `argv[0] = basename(module path)` (e.g. `ls.wasm3`), followed by the
  arguments - which is what makes busybox's applet dispatch work;
* propagates the exit code through `ios_exit(wasi_ctx->exit_code)`; an
  interpreter error is printed to the thread's stderr as `Error: <reason>`
  and the command exits with 1;
* **parses and compiles the module on every invocation** - there is no cache.

The WASI layer of the fork:

* **stdio**: descriptors 0/1/2 are `fileno(thread_stdin/stdout/stderr)`, the
  per-thread streams ios_system sets up for the command. `echo hi | grep.wasm3 hi`
  and redirections therefore behave like for native commands. `isatty` is
  false for all of them unless ios_system's own tty is attached; there is no
  `ioctl`, no window size, no colour.
* **environment**: `environ_get` returns `environmentVariables(ios_currentPid())`,
  the session's environment as maintained by `ios_setenv`/`setenv`. `PATH`,
  `HOME`, `LANG`, `PWD` ... are visible; `export VAR=x cmd` works.
* **files**: two preopens, `/` and `./`, both opened relative to the **process
  working directory** (on iOS the app's cwd is `/`). `path_open` calls
  `open(path)` relative to that cwd and retries with a leading `/` if the
  first attempt fails; other path calls do the same. Absolute paths into the
  app's sandbox work; `TMPDIR` is not mapped. Paths are limited to **511
  bytes** (`path_len >= 512` → EINVAL).
* **working directory**: wasi-libc starts at `/` and knows nothing about the
  shell's `cd`. The shim's constructor does `chdir(getenv("PWD"))` before
  `main`, so relative paths resolve against the session's directory as long as
  the shell exports `PWD` (ios_system already answers `getenv("PWD")` with the
  session's current directory for native commands).
* **not implemented** (missing imports, a call aborts with `Error: missing
  imported function`): `poll_oneoff` (wrapped by the shim), `proc_raise`,
  `sched_yield`, `sock_*`. Implemented: `fd_read/write/seek/pread/pwrite/
  close/tell/fdstat_get/filestat_get/filestat_set_size/filestat_set_times/
  readdir/sync/datasync/advise/allocate`, `path_open/filestat_get/
  filestat_set_times/create_directory/remove_directory/unlink_file/rename/
  readlink/symlink/link`, `clock_time_get`, `random_get`, `args_*`, `environ_*`.
  There is no `chmod`/`chown`/`statfs` in WASI: wasi-libc returns ENOSYS.
* **interpreter limits**: wasm3's value stack of 1 MiB caps recursion (a few
  thousand nested wasm calls); linear memory is whatever the module declares
  (256 MiB here); no exception handling and no setjmp/longjmp ("wasm3 does not
  handle exceptions or setjmp/longjmp (yet)" is a parse-time rejection);
  `--stack-first` makes C-stack overflows trap.

Upstream wasm3 master (`v0.9.2`) was also tested: its stock CLI ignores
`--dir` (maps `/` to the current directory), and its WASI layer dies with
"missing imported function path_filestat_set_times" on the first `utime` -
i.e. **the fork inside ios_system is more complete than upstream master**, and
`wasm3-ios` is the reference for "does it work in the app".

## Wiring the modules into the app

1. **Ship the files.** Put the `.wasm3` files in a folder of the app bundle,
   e.g. `Resources/wasm-bin/` (add it as a folder reference in
   `project.yml`/Xcode so the files are copied as-is). The bundle strips the
   executable bit, which ios_system explicitly tolerates for files inside the
   bundle. Suggested minimum set: `busybox.wasm3` (about 0.5 MiB, hundreds of
   applets, see MANIFEST.md) plus the GNU tools whose behaviour matters
   (`grep`, `sed`, `gawk`, `diff`, `tar`, `gzip`, `xz`, `patch`, `openssl`).
   The GNU coreutils alone are ~100 modules; ship them only if size permits.
   Apple may compress/bundle resources; keep the `.wasm3` extension.

2. **Put the folder on ios_system's PATH.** ios_system searches `$PATH`
   (`getenv("PATH")`) for `name`, `name.wasm3`, `name.wasm`, and builds its
   search path from the app dir (`$APPDIR/bin`, `$APPDIR/Library/bin`),
   `~/Library/bin` and `~/Documents/bin`. The app sets it with
   `ios_setenv("PATH", ...)` in `Sources\ShellShim.m` - that file is not
   touched here. Add the bundle folder (absolute: `[NSBundle mainBundle]
   resourcePath` + `/wasm-bin`) in front of the existing value, once, at
   initialisation (the same place the current PATH is built). Directories
   inside the bundle come first so the wasm versions win over any
   `~/Documents/bin` copies a user may install later with a-Shell's `pkg`.

3. **Expose busybox applets by name.** ios_system never dispatches on the
   first word for wasm files: `ls` needs a file named `ls.wasm3` on the PATH.
   An IPA may not carry symlinks reliably, so at first launch create them in a
   writable directory that is on the PATH - `~/Library/bin` (ios_system adds
   it automatically) or a dedicated `~/Library/wasm-bin` that step 2 adds:

   ```objc
   NSString *src = [bundlePath stringByAppendingPathComponent:@"wasm-bin/busybox.wasm3"];
   NSString *bin = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/wasm-bin"];
   [NSFileManager.defaultManager createDirectoryAtPath:bin withIntermediateDirectories:YES attributes:nil error:nil];
   for (NSString *applet in applets) {            // the list in MANIFEST.md, or `busybox --list`
       NSString *dst = [bin stringByAppendingPathComponent:[applet stringByAppendingString:@".wasm3"]];
       if (![NSFileManager.defaultManager fileExistsAtPath:dst]) {
           if (![NSFileManager.defaultManager createSymbolicLinkAtPath:dst withDestinationPath:src error:nil])
               [NSFileManager.defaultManager copyItemAtPath:src toPath:dst error:nil];   // fallback: ~0.5 MiB per applet
       }
   }
   ```

   busybox.wasm3 finds the applet from `basename(argv[0])` after stripping
   `.wasm3` (patch `patches/busybox/0001-applet-name-strip-wasm3-suffix.patch`),
   verified by running a copy named `ls.wasm3`. Re-create the links when the
   bundled module changes (compare modification dates); names that collide
   with native ios_system commands (`ls`, `cat`, `grep`, `sed`, ... are native
   in ios_system) are resolved by PATH order: native commands win when they
   come first. If the GNU versions should win for some names, put their
   directory first and prefix them as `grep.wasm3` etc.

4. **Environment.** Export `PWD` (the working-directory shim relies on it);
   `HOME`, `TMPDIR` (a writable directory inside the sandbox; `mktemp -p
   $TMPDIR`), `LANG=C.UTF-8`, `TZ` as desired. `TMPDIR` inside the sandbox is
   an absolute path such as `/var/mobile/Containers/Data/Application/<id>/tmp`
   and works through the `/` preopen.

5. **Known limits** (what users will hit): no pipes between two *wasm*
   commands inside one module (ios_system pipes are between commands and are
   fine: `grep.wasm3 x f | sort.wasm3` works because each side is its own
   process-like thread); inside a tool, anything that forks fails (`xargs`,
   `find -exec`, `tar -z`, `sed -e w`'s helpers, `$(cmd)` in ash); `chmod`/
   `chown`/`df` cannot work; `sleep` busy-waits; no locale, no zoneinfo
   (`date` is UTC unless `TZ` is a fixed offset); every start-up re-compiles
   the module (~1 ms for small tools, tens of ms for openssl, see
   MANIFEST.md); a command can use up to 256 MiB of memory before it fails.

## What does not work, and why

| what | why | how it shows |
|---|---|---|
| `fork`, `exec`, `xargs`, `find -exec`, `tar -z`, `$(...)` and pipes in `ash`, `openssl speed -multi`, `sort --parallel` | a WASI module cannot create processes; ios_system itself runs commands as threads | "Function not implemented"/"cannot fork"; exit status 123 for xargs |
| `setjmp`/`longjmp` | wasi-sdk implements them with the exception-handling proposal; the app's wasm3 rejects such modules at parse time | tools are built with a non-jumping setjmp: busybox `ash` exits (status 2) where it would unwind, `vi` cannot be interrupted; GNU tools do not use setjmp |
| `poll`/`select` on descriptors, `sleep` | `poll_oneoff` is not linked by the app's wasm3 | `sleep` busy-waits (wrapped); `poll`/`select` return ENOSYS |
| `chmod`, `chown`, `df`, `stat -f` | no such WASI calls | ENOSYS ("Function not implemented") |
| `id`/`whoami`/`ls -l` names | no `/etc/passwd` | numeric uid/gid 501 |
| terminals: `stty`, `less`, `vi` full-screen, colours | no `/dev/tty`, no `ioctl`; stdio is a pipe/file | ENOTTY; `vi -es` (ex mode) works |
| locale, timezone | C/POSIX locale only; no `/usr/share/zoneinfo` | `LANG` ignored, `date` in UTC |
| network | no sockets | not built (`openssl s_client`, `nc`, `wget`) |
| paths ≥ 512 bytes | ios_system's WASI shim returns EINVAL | "Invalid argument" |
| interpreted speed | wasm3 is an interpreter; 3-10x slower than native for text tools, more for compression | see timings in MANIFEST.md |
