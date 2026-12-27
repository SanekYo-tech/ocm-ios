# Python engine v2

An iOS app that sideloads cannot load Python's binary extension modules the way the
desktop does. This folder holds the replacement: an all-static CPython, a way to ship
third-party native packages so that they survive signing, and the tools around them.

| File | What it is |
|---|---|
| `build-static-cpython.sh` | macOS: builds CPython 3.13 with every stdlib extension module compiled into `libpython` |
| `verify-static.py` | the checks that the build is really all-static (runs on macOS and Linux) |
| `sim-smoke.m` | imports the binary modules on the iOS simulator after the build |
| `build-wheels.sh` | macOS: the iOS wheelhouse (native packages as frameworks) |
| `repack_wheel.py` | moves the `.so` files of installed packages into `PyExt_*.framework` bundles, writes the manifest, makes lean wheels |
| `_ocm_extfinder.py` | the import hook that loads those frameworks (also installed in `site-packages`) |
| `fetch-python-engine.ps1` | downloads a static-CPython release into `Vendor/` and `Resources/python/` |
| `fetch-wheelhouse.ps1` | downloads a wheelhouse release; `-IntoApp` merges it into the app |
| `update-deps-lock.ps1`, `deps.lock` | the sha256 of every file the CPython build downloads |
| `test.ps1`, `tests/` | the tests that run on this machine through Docker |
| `.github/workflows/python-engine.yml` | the two jobs that run on macOS runners |

## Why

iOS enforces library validation: a process loads only Mach-O code signed by its own
team. The stdlib's `.so` files (`_ssl`, `_sqlite3`, `zlib`, ...) were ad-hoc signed in CI
and nobody re-signed them afterwards: `codesign --deep` only signs "the main binary" of
an iOS-style bundle, and Sideloadly/AltStore visit `Frameworks/*.framework` and
`PlugIns/`, not a custom `lib-dynload/` folder inside a framework. Every binary module
died with "code signature invalid". A framework in `Frameworks/` is signed by all of
them, so that is where Python's native code has to live.

## A. The engine: all-static CPython

`build-static-cpython.sh` follows BeeWare's recipe (Python-Apple-support: the same
CPython tarball, `Python.patch`, prebuilt bzip2/xz/mpdecimal/OpenSSL/libffi, the same
configure flags) and adds two settings:

- `MODULE_BUILDTYPE=static`: `Modules/Setup.stdlib` starts with `*static*`, so
  `makesetup` puts every extension module into `libpython`'s inittab. BeeWare's Makefile
  has no switch for this; it builds every module as a separate `.so` file.
- `--disable-test-modules`: the C test modules are the only ones `Setup.stdlib` insists on
  building as separate shared libraries.

Result: `Python.framework/Python` is the only Mach-O of Python, `sys.builtin_module_names`
grows from 33 entries to about 85 (96 in the Linux build with the same flags, which has
curses, readline and the other modules iOS lacks), and the stdlib tree has no
`lib-dynload`. BeeWare's framework ships 57 extension modules as separate `.so` files
(72 with the test modules). Modules that configure marks n/a on iOS stay absent (`pwd`,
`grp`, `nis`, `_posixsubprocess`, `_multiprocessing`, `_curses`, `_tkinter`, `readline`,
`syslog`); the rest is compiled in. The same mechanism is what CPython uses for WASI. On
Linux, a build of 3.13.18 with these flags produced 96 builtin modules and an empty
`lib-dynload`; the macOS build adds nothing but the Apple cross tools.

### Running it

GitHub Actions, manual (`macos-15-intel`, about 45-60 minutes, mostly three CPython
builds):

    gh workflow run python-engine.yml -f job=engine
    gh workflow run python-engine.yml -f job=engine -f cpython=3.13.18 -f beeware_ref=3.13-b20 \
        -f simulator_x86_64=true -f simulator_test=optional

Inputs: `cpython` and `beeware_ref` must fit each other (the patch is version specific;
`3.13-b20` patches 3.13.18, `3.13-b18` patches 3.13.17). `force` rebuilds a tag that
already exists. `simulator_x86_64` adds the Intel simulator slice that the repository's
simulator tests need on an Intel runner. `simulator_test`: `required` fails the build when
the modules do not import on a simulator, `optional` only records it.

The job produces a release `python-ios-static-<cpython>-<run>` with:

| Asset | Contents |
|---|---|
| `Python.xcframework.tar.gz` | `ios-arm64` and `ios-arm64_x86_64-simulator`; each slice has `Python.framework` (one Mach-O), `Headers`, `bin/` compiler stubs, `platform-config/` for cross builds |
| `stdlib-python3.13.tar.gz` | `python3.13/`: the pure-Python library, no `lib-dynload`, `test`, `tkinter`, `curses`, `idlelib`, `ensurepip`, `venv`, `__pycache__` |
| `BUILDINFO.json` | versions of every dependency, flags, Xcode and SDK versions, the builtin module list, sizes, the simulator result |
| `verification.json` | what `verify-static.py` found, symbol by symbol |
| `SHA256SUMS`, `summary.md` | |

Only the downloaded tarballs (about 45 MB) are cached between runs; the build trees are
rebuilt every time.

### Into the app

    powershell -ExecutionPolicy Bypass -File tools\python\fetch-python-engine.ps1 -Force
    powershell -ExecutionPolicy Bypass -File tools\python\fetch-python-engine.ps1 -Tag python-ios-static-3.13.18-42 -Force

Replaces `Vendor\Python.xcframework` and `Resources\python\lib\python3.13` (keeping
`site-packages`), after checking every file against `SHA256SUMS`; the previous trees are
backed up under `%LOCALAPPDATA%\Temp\opencode\python-engine\backup`. The script refuses
to replace BeeWare's framework without `-Force` and refuses a second time when the same
tag is already installed. In `ios.yml` the same call runs on macOS (`pwsh ... -Force`,
or `tar -xzf` by hand).

## B. Third-party native packages

### The layout

Every binary module becomes a framework of its own, `Frameworks/PyExt_<hash>.framework/`,
where `<hash>` is the first 12 hex digits of the sha1 of the full module name
(`numpy._core._multiarray_umath` -> `PyExt_0f1e2d3c4b5a`). The binary inside is the
extension's Mach-O unchanged, named as the framework; `Info.plist` names it
(`CFBundleExecutable`), so codesign, Xcode and the sideloaders find it. A sidecar
`PyExt_...origin` records where it came from, and `PyExtManifest.json` maps module names
to framework paths. The package tree stays in `site-packages` without its `.so` files.

Dots in framework names are legal (CPython's own documentation proposes
`foo.bar._whiz.framework`), but they trip other tooling (MSBuild truncates at the second
dot, Flutter needed a patch), so the names here have only `[A-Za-z0-9_]`.

### The import hook

`site-packages/_ocm_extfinder.pth` runs `import _ocm_extfinder` at interpreter start.
The module reads `PyExtManifest.json` (from `$OCM_PYEXT_MANIFEST`, `$OCM_PYEXT_ROOT`, or
`PyExtManifest.json` next to the Python home, which is `Resources/python/` in the app)
and puts one finder in front of the path finder:

- a name in the manifest gets an `ExtensionFileLoader` over the framework binary: one
  dict lookup per import, one `stat` only when the module is about to load;
- every other name goes to the normal machinery untouched;
- a listed name whose framework is missing raises `ImportError` that names the path;
- the path finder's own extension loaders come back wrapped, so a native module that iOS
  refuses to `dlopen` (pip installed it at run time) fails with one sentence of
  explanation instead of dyld's wording;
- when the manifest names a wheel folder, `PIP_FIND_LINKS` is set to it, so pip on the
  device offers the prebuilt wheels.

`__file__` of a framework module is the binary in `Frameworks/`; `importlib.reload`
works; a zipped stdlib works. `OCM_PYEXT_OFF=1` starts without any of it.

### Building the wheelhouse

    gh workflow run python-engine.yml -f job=wheels
    gh workflow run python-engine.yml -f job=wheels -f wheel_set=all -f wheel_packages="ciso8601"

`build-wheels.sh` gets its packages three ways and reports each one separately:

1. downloaded from PyPI, which has iOS wheels for some packages since cibuildwheel grew
   iOS support (pillow 13, cffi 2.1, markupsafe, charset-normalizer, aiohttp, multidict,
   xxhash, mmh3, pyobjus, lru-dict);
2. built from source with cibuildwheel 4.4.0, which turns a macOS venv into a cross venv
   with BeeWare's support package: numpy (its own CI's settings: Accelerate in ILP64 mode,
   deployment target 17.0), msgpack, regex, ujson, lxml;
3. built in a cross venv of our own, for the builds that need the command line: pyyaml
   with a libyaml compiled for iOS.

With `wheel_set=all` the Rust packages follow (rpds-py, orjson, pydantic-core,
cryptography): `rustup target add aarch64-apple-ios`, `CARGO_BUILD_TARGET`,
`CARGO_TARGET_AARCH64_APPLE_IOS_LINKER=arm64-apple-ios-clang`, `PYO3_CROSS_PYTHON_VERSION`,
`PYO3_CROSS_LIB_DIR`. They are phase 2: nobody has run them here yet.

The release `wheels-ios-<run>` holds one tarball with `Frameworks/`, `site-packages/`,
`wheels/` (lean wheels, without `.so`), `original/` (the wheels as built), the manifest,
`THIRD_PARTY.md` and `index.json`. `fetch-wheelhouse.ps1 -IntoApp` puts the package trees
and the manifest into the app and prints the frameworks `project.yml` has to embed.

### pip on the device

`pip install numpy` finds numpy already in the bundle's `site-packages` and stops there.
`pip install --force-reinstall numpy` or `pip download` resolves through `PIP_FIND_LINKS`
to the lean wheels in `Resources/python/wheelhouse/`. For everything else pip goes to
PyPI as before: a package that publishes an iOS wheel (`ios_13_0_arm64_iphoneos` and
lower match an iOS 17+ device through `packaging.tags`) installs, but its `.so` files
land unsigned in the user site and fail at import, with the explanation above. A package
that is only an sdist fails at "no matching distribution" instead of trying a compiler
when `pip.conf` in the Python home sets `only-binary = :all:`:

    # Resources/python/pip.conf (read because it sits under sys.prefix)
    [install]
    only-binary = :all:

## C. Tests on this machine

    powershell -ExecutionPolicy Bypass -File tools\python\test.ps1        # finder + repack tool
    powershell -ExecutionPolicy Bypass -File tools\python\test.ps1 -All  # + the fetch scripts

`tests/test_extfinder.py` runs in the `python:3.13` container with a mock of the app
bundle built in the container's own `/tmp` (a Windows bind mount made the same tests a
hundred times slower and once returned a half-written zip): a real native module of the
container's stdlib (`_ssl`, `_json`) is moved into a framework by `repack_wheel.py`, a
small package with its own compiled extension covers the package-relative case, and
`_ocm_extfinder` is exercised through child interpreters started with `PYTHONHOME`
pointing at the mock. Checked: the import works through the framework and fails without
the finder, a missing framework is a clear `ImportError`, names outside the manifest
behave as before, `somepkg._ext`, `importlib.reload`, a zipped stdlib, manifest discovery
and corrupt manifests, the explanation for a refused module, and that importing 200
unrelated modules costs nothing measurable (125 ms against 130 ms in the last run).
`tests/test-fetch-scripts.ps1` runs the two fetch scripts against fake releases served
by a container: 19 checks. `python:3.13-slim` has no compiler: `-Image python:3.13-slim`
skips the compiled extension.

## D. Integration (written, not done)

**project.yml.** Nothing changes for the engine: `- framework: Vendor/Python.xcframework`
with `embed: true, link: false` stays, the framework is simply the static one. The
wheelhouse frameworks need an entry each for builds from Xcode (XcodeGen does not glob
`framework:` paths); `fetch-wheelhouse.ps1` prints them:
`- framework: Vendor/wheelhouse-ios/Frameworks/PyExt_<hash>.framework`, `embed: true`,
`link: false`.

**ios.yml, "Package unsigned IPA".** Delete the block that moves
`python/lib/python3.13/lib-dynload` into `Python.framework/lib-dynload`, and the slimming,
`strip` and `codesign` loops over `$DYN`: there is no `lib-dynload` any more. Keep a guard
that fails loudly if one appears (`find "$PAYLOAD_APP/python" -name '*.so' | grep .`),
add `cp -R Vendor/wheelhouse-ios/Frameworks/*.framework "$PAYLOAD_APP/Frameworks/"`
before the existing `codesign --force --deep --sign -` loop over `Frameworks/*.framework`
(which then signs the static framework and every `PyExt_*`), and after it count the
`PyExt_*.framework` against `PyExtManifest.json`. Before the archive step, fetch the
release: `pwsh tools/python/fetch-python-engine.ps1 -Force` (or commit the fetched trees).

**PythonShim.m, `initializePython`.** Drop `dynload` from the `sys.path` bootstrap:
`[lib, site-packages]` at the front, the user site appended, as today. `PYTHONHOME` stays;
`setenv("PIP_USER", "1")` stays; `_ocm_extfinder` sets `PIP_FIND_LINKS` itself. Add
`Resources/python/pip.conf` with `[install] only-binary = :all:` (read because it sits
under `sys.prefix`). The stdlib may ship as a directory (as the release does) or as
`lib/python313.zip`; in both cases `lib/python3.13/site-packages` stays a real directory
for the `.pth`. Extensions find `@rpath/Python.framework/Python` through the app binary's
`@executable_path/Frameworks` rpath, the mechanism the old `.so` files used. Worth a log
line after the bootstrap: `len(sys.builtin_module_names)` is about 85 for the static build
and 33 for the old one.

**PythonTests.swift.** `testMissingBinaryModuleFailsCleanly` becomes
`testBinaryModulesLoad` (`import ssl, sqlite3, zlib, hashlib, ctypes, decimal, lzma, bz2`
succeeds on the x86_64 simulator slice; `sys.builtin_module_names` contains `_ssl`).
Drop the `XCTSkipIf` on `select` in `testPipReportsItsVersion` and the `ssl` skip in
`testPipInstallsAPurePythonPackage`. Add: a wheelhouse package imports through its
framework, and a module whose framework is deleted raises `ImportError` with "is missing".

**DiagnosticsReport.swift.** `bundle()`: the two `soCount(in: ...lib-dynload)` calls go;
count `PyExt_*.framework` in `Frameworks/` and compare with the modules of
`PyExtManifest.json`; `ok` when no `lib-dynload` exists, nothing under `python/` ends in
`.so`, and the counts agree. `python-imports` keeps its list; print
`len(sys.builtin_module_names)` in the detail.

**Release notes.** "ssl/sqlite3 are included" becomes "the binary modules of the standard
library are compiled into the framework; native packages from the wheelhouse ship as
frameworks; pip on the device installs pure Python and the bundled prebuilt wheels".
