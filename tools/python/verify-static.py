#!/usr/bin/env python3
"""Verify that a CPython built by build-static-cpython.sh really is all-static.

    python3 verify-static.py --framework Python.xcframework/ios-arm64/Python.framework/Python \
        --arch arm64 --stdlib stdlib/python3.13 --inittab build/.../Modules/config.c \
        [--json verification.json] [--nm 'nm -arch {arch} -gU {binary}'] [--otool otool]

Checks, each one a reason the app would die on a device if it failed:

* libpython exports PyInit_<name> for every stdlib extension module the app needs, and
  PyImport_Inittab: the modules are compiled in, there is nothing left to dlopen;
* every entry of the inittab (Modules/config.c of the build tree) has its PyInit symbol,
  so nothing is half-linked;
* the stdlib tree has no *.so and no lib-dynload: no unsigned Mach-O left behind;
* every library the framework links is a system library (otool -L, macOS only); its own
  install name is not one.

The same script runs on Linux against a MODULE_BUILDTYPE=static build made there:
    python3 verify-static.py --framework libpython3.13.so.1.0 --arch x86_64 \\
        --stdlib lib/python3.13 --nm 'nm -D --defined-only {binary}'

Exit status 0 when every required check passes, 1 otherwise; warnings do not fail.
"""

import argparse
import json
import os
import re
import shlex
import subprocess
import sys

# The modules the app imports in its diagnostics and that pip, ssl, sqlite3 and the
# file tools need. A missing one fails the verification.
REQUIRED = [
    "_ssl", "_sqlite3", "zlib", "_ctypes", "select", "_socket", "_hashlib", "_decimal",
    "_bz2", "_lzma", "_elementtree", "pyexpat", "unicodedata", "mmap", "termios", "fcntl",
    "resource", "_multibytecodec", "_csv", "_json", "_pickle", "_struct", "math", "_asyncio",
    "_queue", "_statistics", "_contextvars", "array",
]

# Everything else CPython builds for iOS (what BeeWare's release ships in lib-dynload).
# A missing one is reported but does not fail: the app does not import it.
EXPECTED = [
    "_bisect", "_blake2", "_codecs_cn", "_codecs_hk", "_codecs_iso2022", "_codecs_jp",
    "_codecs_kr", "_codecs_tw", "_datetime", "_dbm", "_heapq", "_interpchannels",
    "_interpqueues", "_interpreters", "_lsprof", "_md5", "_opcode", "_random", "_sha1",
    "_sha2", "_sha3", "_uuid", "_zoneinfo", "binascii", "cmath",
]

# Not available on iOS (configure marks them n/a) or only useful to CPython's own test
# suite: they must not be compiled into libpython.
UNWANTED = [
    "_curses", "_curses_panel", "_gdbm", "_multiprocessing", "_posixshmem", "_posixsubprocess",
    "_scproxy", "_tkinter", "grp", "nis", "readline", "pwd", "spwd", "syslog",
    "xxsubtype", "xxlimited", "xxlimited_35", "_ctypes_test", "_testbuffer", "_testcapi",
    "_testclinic", "_testclinic_limited", "_testexternalinspection", "_testimportmultiple",
    "_testinternalcapi", "_testlimitedcapi", "_testmultiphase", "_testsinglephase", "_xxtestfuzz",
]

STDLIB_FILES = ["os.py", "site.py", "encodings/__init__.py", "ssl.py", "sqlite3/__init__.py",
                "_ios_support.py", "hashlib.py", "ctypes/__init__.py", "decimal.py",
                "importlib/_bootstrap_external.py", "zipimport.py"]
STDLIB_FORBIDDEN = ["lib-dynload", "test", "tkinter", "curses", "idlelib", "turtledemo",
                    "__pycache__", "site-packages"]


def run(command):
    result = subprocess.run(command, capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"verify-static: {' '.join(command)} failed:\n{result.stderr}")
    return result.stdout


def exported_symbols(binary, arch, nm):
    """Defined external symbols of one architecture, without the Mach-O underscore."""
    text = run(shlex.split(nm.replace("{arch}", arch).replace("{binary}", binary)))
    symbols = set()
    for line in text.splitlines():
        fields = line.split()
        if len(fields) >= 3 and fields[1] in "TDS":
            symbols.add(fields[2].lstrip("_") if fields[2].startswith("_") else fields[2])
    return symbols


def inittab_entries(path):
    """The extension modules of Modules/config.c: {"_ssl", PyInit__ssl}, ..."""
    entries = []
    with open(path, encoding="utf-8", errors="replace") as handle:
        for match in re.finditer(r'\{"([A-Za-z0-9_]+)",\s*PyInit_([A-Za-z0-9_]+)\}', handle.read()):
            entries.append((match.group(1), match.group(2)))
    return entries


def stdlib_problems(stdlib):
    problems, notes = [], []
    for name in STDLIB_FILES:
        if not os.path.isfile(os.path.join(stdlib, name)):
            problems.append(f"stdlib is missing {name}")
    for name in STDLIB_FORBIDDEN:
        path = os.path.join(stdlib, name)
        if os.path.isdir(path) and (name != "lib-dynload" or os.listdir(path)):
            problems.append(f"stdlib still has {name}/" + (" (not empty)" if name == "lib-dynload" else ""))
    strays = []
    for folder, dirs, files in os.walk(stdlib):
        dirs[:] = [d for d in dirs if d != "__pycache__"]
        for filename in files:
            if filename.endswith((".so", ".dylib")):
                strays.append(os.path.relpath(os.path.join(folder, filename), stdlib))
    if strays:
        problems.append(f"{len(strays)} binary module(s) left in the stdlib tree: {', '.join(strays[:5])}")
    count = sum(len(files) for _, _, files in os.walk(stdlib))
    notes.append(f"{count} files under {stdlib}")
    return problems, notes


# LC_BUILD_VERSION platform numbers.
PLATFORMS = {"1": "macos", "2": "ios", "3": "tvos", "4": "watchos", "5": "bridgeos", "6": "maccatalyst",
             "7": "ios-simulator", "8": "tvos-simulator", "9": "watchos-simulator", "10": "driverkit"}


def parse_otool_l(text, own):
    """The LC_LOAD_DYLIB names out of `otool -L` output. The first line names the binary; in a
    framework or a dylib the next line is its own install name (LC_ID_DYLIB), once per
    architecture of a fat file, each behind a header line that ends with a colon."""
    libraries = []
    for line in text.splitlines()[1:]:
        line = line.strip()
        if not line or line.endswith(":"):
            continue
        name = line.split(" (compatibility")[0]
        if name not in own:
            libraries.append(name)
    return sorted(set(libraries))


def parse_install_names(text):
    """The LC_ID_DYLIB names out of `otool -l` output; none for an executable."""
    names, inside = set(), False
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("cmd "):
            inside = line == "cmd LC_ID_DYLIB"
        elif inside and line.startswith("name "):
            names.add(line.split()[1])
    return names


def parse_platforms(text):
    """(platform, minimum OS) per architecture out of `otool -l` output: LC_BUILD_VERSION, or
    the version-min load command of an older binary ("versionmin", the version it asks for)."""
    platforms, platform, minos, version_min = [], None, None, False
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("cmd "):
            if platform is not None:
                platforms.append((platform, minos))
            platform = minos = None
            version_min = line in ("cmd LC_VERSION_MIN_IPHONEOS", "cmd LC_VERSION_MIN_MACOSX")
        elif line.startswith("platform "):
            platform = PLATFORMS.get(line.split()[1], line.split()[1])
        elif line.startswith("minos "):
            minos = line.split()[1]
        elif version_min and line.startswith("version "):
            platform, minos = "versionmin", line.split()[1]
    if platform is not None:
        platforms.append((platform, minos))
    return platforms


def linked_libraries(binary, otool):
    """The LC_LOAD_DYLIB names of the binary (otool -L), without its own install name."""
    own = parse_install_names(run([otool, "-l", binary]))
    return parse_otool_l(run([otool, "-L", binary]), own)


def build_platforms(binary, otool):
    return parse_platforms(run([otool, "-l", binary]))


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--framework", required=True, help="the libpython binary (a framework binary or .so)")
    parser.add_argument("--arch", action="append", default=[], help="architecture to read with nm (repeatable)")
    parser.add_argument("--nm", default=None, help="nm command template with {arch} and {binary}")
    parser.add_argument("--otool", default="otool", help="otool for the load commands ('' to skip)")
    parser.add_argument("--stdlib", help="the lib/pythonX.Y tree that ships with the framework")
    parser.add_argument("--inittab", help="Modules/config.c of the build tree")
    parser.add_argument("--json", help="write the full result here")
    args = parser.parse_args()

    archs = args.arch or ["all"]
    nm = args.nm or ("nm -arch {arch} -gU {binary}" if sys.platform == "darwin" else "nm -D --defined-only {binary}")
    result = {"framework": args.framework, "archs": {}, "problems": [], "warnings": [], "notes": []}

    all_modules = None
    for arch in archs:
        symbols = exported_symbols(args.framework, arch, nm)
        inits = sorted(name[len("PyInit_"):] for name in symbols if name.startswith("PyInit_"))
        missing_required = [m for m in REQUIRED if f"PyInit_{m}" not in symbols]
        missing_expected = [m for m in EXPECTED if f"PyInit_{m}" not in symbols]
        unwanted = [m for m in UNWANTED if f"PyInit_{m}" in symbols]
        if "PyImport_Inittab" not in symbols:
            missing_required.append("PyImport_Inittab")
        result["archs"][arch] = {"pyinit": inits, "count": len(inits),
                                 "missing_required": missing_required, "missing_expected": missing_expected,
                                 "unwanted": unwanted, "has_inittab": "PyImport_Inittab" in symbols}
        for module in missing_required:
            result["problems"].append(f"[{arch}] libpython does not export PyInit_{module}")
        for module in missing_expected:
            result["warnings"].append(f"[{arch}] PyInit_{module} not compiled in")
        for module in unwanted:
            result["warnings"].append(f"[{arch}] PyInit_{module} is compiled in but is not wanted")
        if all_modules is None:
            all_modules = set(inits)
        else:
            all_modules &= set(inits)
    result["builtin_modules"] = sorted(all_modules or [])

    if args.inittab:
        entries = inittab_entries(args.inittab)
        symbols = exported_symbols(args.framework, archs[0], nm)
        broken = [name for name, init in entries if f"PyInit_{init}" not in symbols]
        result["inittab"] = {"entries": len(entries), "without_symbol": broken}
        result["notes"].append(f"inittab of Modules/config.c: {len(entries)} extension modules")
        for name in broken:
            result["problems"].append(f"inittab entry {name} has no exported PyInit symbol")

    if args.stdlib:
        problems, notes = stdlib_problems(args.stdlib)
        result["stdlib"] = {"path": args.stdlib, "problems": problems}
        result["problems"] += problems
        result["notes"] += notes

    if args.otool and sys.platform == "darwin":
        libs = linked_libraries(args.framework, args.otool)
        platforms = build_platforms(args.framework, args.otool)
        result["linked_libraries"] = libs
        result["platform"] = {"slices": [{"platform": p, "minos": m} for p, m in platforms]}
        if platforms:
            result["platform"]["name"], result["platform"]["minos"] = platforms[0]
        external = [lib for lib in libs if not lib.startswith(("/usr/lib/", "/System/Library/"))]
        for lib in external:
            result["problems"].append(f"links a library that is not a system library: {lib}")
        named = ", ".join(f"{p} {m}" for p, m in platforms) or "unknown"
        result["notes"].append(f"platform {named}; links {len(libs)} system libraries")

    print(f"framework: {args.framework}")
    for arch in archs:
        info = result["archs"][arch]
        print(f"  [{arch}] {info['count']} PyInit_ symbols, PyImport_Inittab {'present' if info['has_inittab'] else 'MISSING'}")
        print(f"       modules: {' '.join(info['pyinit'])}")
    for note in result["notes"]:
        print(f"  {note}")
    for warning in result["warnings"]:
        print(f"  warning: {warning}")
    for problem in result["problems"]:
        print(f"  PROBLEM: {problem}")
    result["ok"] = not result["problems"]
    if args.json:
        with open(args.json, "w", encoding="utf-8", newline="\n") as handle:
            json.dump(result, handle, indent=2, sort_keys=True)
            handle.write("\n")
    print("verify-static: OK" if result["ok"] else f"verify-static: {len(result['problems'])} problem(s)")
    sys.exit(0 if result["ok"] else 1)


if __name__ == "__main__":
    main()
