# Local checks

Mistakes in the Objective-C shims should surface on the developer's PC, not in a GitHub
Actions macOS run. All checks run in Docker (Docker Desktop); none of them writes to the
repository, and none of them needs Xcode.

## Objective-C: `check-objc.ps1`

```
powershell -NoProfile -ExecutionPolicy Bypass -File dev\check-objc.ps1
```

Compiles every `Sources\*.m` with `clang -fsyntax-only -fobjc-arc` on Linux (Ubuntu 24.04,
clang 18) against the **real** headers: the repository's own, `Vendor\libgit2\include`
(libgit2 1.1.0), the `ios_system` framework in `Vendor`, and BoringSSL at the commit
`scripts\build_boringssl_ios.sh` builds. A wrong argument count, a function that does not
exist in the vendored headers, a misspelled selector or a missing `;` is an error here, on
the PC. The flags are `-Wall -Wextra -Wno-unused-parameter -Wno-gnu`; a warning fails the
check too (`-AllowWarnings` makes warnings non-fatal).

- **Image.** `dev\docker\Dockerfile.objc` builds `ocm-objc:<key>`; the key is a SHA-256 of
  the Dockerfile and of `dev\objc`, so the image is rebuilt only when one of them changes.
  The first build takes about two minutes (clang, GNUstep-base, libobjc2 from source,
  BoringSSL headers), a run a few seconds.
- **Stubs.** `dev\objc` holds declarations copied verbatim from the iOS SDK for what Linux
  does not have: `UIKit`, `Security`, `dispatch`, `os/lock`, `CoreFoundation`, `sys/qos`,
  `MetricKit`, plus `DarwinCompat.h`, a prefix header with the few Foundation / libc pieces
  GNUstep-base and glibc lack (`CFBridgingRetain`, `NSDataReadingMappedIfSafe`,
  `NSJSONWritingWithoutEscapingSlashes`, Darwin's `pthread_setname_np`). Nothing in there is
  written from memory: a wrong signature would hide a real error. When a new check reports
  `use of undeclared identifier` or `no visible @interface ... declares the selector` for an
  API that exists on iOS, add its declaration from the SDK header to the stub.
- **Linux-only diagnostics.** Two things are true only of the Linux toolchain and are not
  counted (they are printed as `[Linux-only, not counted]`; `-Strict` shows them in full):
  a collection or boxed literal as a static initializer (`static NSArray *const a = @[...]`,
  which Xcode accepts since Xcode 13 and open-source clang rejects only in Objective-C, see
  https://github.com/llvm/llvm-project/issues/180673), and `%p` with a `pthread_t` (a pointer
  on Darwin, an integer on Linux). `-Wno-missing-field-initializers` is also passed: that
  `-Wextra` warning fires on every use of libgit2's documented `GIT_XXX_OPTIONS_INIT` idiom
  (18 times in `GitShim.m`), which `-Wall` never showed.
- **Other options.** `-Files GitShim.m,ShellShim.m` checks a subset; `-SourcesDir <dir>`
  checks a scratch copy of the sources instead of `Sources` (used by the mutation tests);
  `-Rebuild` forces the image build.

What it cannot see: everything after `clang -fsyntax-only` (linking against the xcframeworks,
`ld` errors), the contents of a constant collection literal (Xcode checks that every element
is constant), Swift, and anything depending on `BOOL` being `bool` (libobjc2's is
`unsigned char`).

## Everything in one command: `check.ps1`

```
powershell -NoProfile -ExecutionPolicy Bypass -File dev\check.ps1
```

Runs the stages that need no Apple toolchain and prints a summary; the exit code is
non-zero when one failed. `-Stage static,objc` picks stages, `-SkipPackages` leaves the
Swift packages alone. Today, on this PC: static 0 s, parse 3 s, objc 7 s, each package
20?60 s. A change that passes here still needs one macOS run for what only Xcode can do
(type-checking the app's Swift against the iOS SDK, linking, the simulator), but it no
longer loses that run to a typo.

| Stage | What | Where |
|---|---|---|
| `static` | project.yml paths exist; every xcframework has an `ios-arm64` and an x86_64 simulator slice; `DiagnosticsReport.swift` expects exactly the embedded frameworks; both command plists parse | `dev\static-checks.py` |
| `parse` | the Swift parser over every `Sources\*.swift` and `Tests\Unit\*.swift` | `dev\swift-parse.sh`, in `swift:6.2-noble` |
| `objc` | `clang -fsyntax-only -fobjc-arc -Wall -Wextra` over every `Sources\*.m` against the real libgit2, ios_system and BoringSSL headers | `dev\check-objc.ps1` |
| `packages` | `swift test` of every package under `Packages\` on Linux | `dev\devbox.ps1 swift` |

## The Linux box: `devbox.ps1`

```
powershell -NoProfile -ExecutionPolicy Bypass -File dev\devbox.ps1 build     # once
powershell -NoProfile -ExecutionPolicy Bypass -File dev\devbox.ps1 up        # once per boot
powershell -NoProfile -ExecutionPolicy Bypass -File dev\devbox.ps1 sh "clang --version"
powershell -NoProfile -ExecutionPolicy Bypass -File dev\devbox.ps1 put Sources /work/src
powershell -NoProfile -ExecutionPolicy Bypass -File dev\devbox.ps1 swift Packages\ShellCore
```

Ubuntu 24.04 with clang 18, cmake, ninja, autotools, python3, the usual `-dev` libraries
and shellcheck (`dev\docker\Dockerfile.linux`, image `ocm-devbox`). Its files live in the
Docker volume `ocm-work`, mounted at `/work` ? Linux speed, not a Windows mount ? so copy
sources in with `put`. The logic that can leave the app lives in Swift packages under
`Packages\` precisely so that `swift test` runs here against the real compiler in seconds.

## When a macOS run is still needed

Branches do not build by themselves. Push the commit to a `check/<name>` branch (or start
the workflow from the Actions page) to run "Build iOS IPA" and "Simulator tests" once;
`main` builds, tests and publishes on every push.
