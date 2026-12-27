#!/usr/bin/env python3
"""Generate MANIFEST.md and MANIFEST.json for the .wasm3 modules.

Runs inside the ocm-wasi container after build.sh, test/run_tests.py and
test/measure.py:

    python3 /wasi/make_manifest.py [--out /out] [--logs /logs] [--wasi /wasi]
                                   [--image ocm-wasi] [--image-size 1.9GB]

Inputs: the modules in $OUT, the build records ($LOGS/artifacts.tsv,
$LOGS/timing/*.txt), the smoke-test results ($LOGS/results.json) and the
measurements ($LOGS/extra.json). The status of each module is decided on the
app's interpreter (wasm3-ios):
    works              every "core" smoke test passes
    works with notes   core tests pass, but "info" tests fail or the tool has
                       a documented limitation
    broken             a core test fails, or the module does not even start
    untested           no test was run for it
"""

import argparse
import hashlib
import json
import os
import subprocess

TOOLS = ["busybox", "coreutils", "findutils", "grep", "sed", "diffutils", "gawk",
         "tar", "gzip", "bzip2", "xz", "zip", "patch", "openssl"]

# Licence of each tool's sources (SPDX where there is one). The modules are
# built from these sources without changes except patches/<tool>/ (and the
# shim in front of wasi-libc), so they are distributed under the same terms.
LICENSES = {
    "busybox": "GPL-2.0-only",
    "coreutils": "GPL-3.0-or-later",
    "findutils": "GPL-3.0-or-later",
    "grep": "GPL-3.0-or-later",
    "sed": "GPL-3.0-or-later",
    "diffutils": "GPL-3.0-or-later",
    "gawk": "GPL-3.0-or-later",
    "tar": "GPL-3.0-or-later",
    "gzip": "GPL-3.0-or-later",
    "patch": "GPL-3.0-or-later",
    "bzip2": "BSD-like (bzip2 LICENSE file)",
    "xz": "0BSD",
    "zip": "Info-ZIP license (BSD-like; zip 3.0 and unzip 6.0)",
    "openssl": "Apache-2.0",
}

# Documented limitations, written by hand from the sources, the exploration
# steps and the test runs (see README.md, "What does not work, and why").
NOTES = {
    "busybox": "multi-call; dispatches on argv[0] after the `.wasm3` suffix patch. Pipes, `$(...)`, job control, "
               "`find -exec`, `xargs`, `tar -z` need fork and fail; `ash` runs on a setjmp that never jumps "
               "(errors exit with status 2); `sleep` busy-waits.",
    "coreutils": "no fork/exec: `xargs`-style helpers and everything that spawns (`timeout`, `stdbuf`, `nohup`, "
                 "`nice`, `su`, `chroot`, `stty`) cannot work at run time; `sleep` busy-waits; `chmod`/`chown` "
                 "return ENOSYS; no user database (`id` prints numeric ids); `df` has no filesystem data. "
                 "A file operand is read through its own stream/descriptor (patches/coreutils 0002); the forms that "
                 "rebind stdout (`uniq IN OUT`, `shuf -o OUT`, `ptx IN OUT`) fail on ios_system's wasm3 "
                 "(no fd_renumber): redirect instead.",
    "findutils": "`find` works; `-exec`/`-ok` and `xargs` need child processes and fail.",
    "grep": "egrep/fgrep/zgrep/Z are not separate modules (argv[0] aliases); use -E/-F. -z (gzip) needs a helper "
            "process. -r/-R do not work: gnulib's fts() opens the directories with openat() on a descriptor, "
            "which ios_system's wasm3 ignores ((null): DIR: Invalid argument). The app keeps the native BSD grep, "
            "which has -r and --include.",
    "tar": "compressed formats are detected but not decompressed: -z/-j/-J need helper processes; pipe through "
           "the gzip/xz modules. -C DIR is ignored by ios_system's wasm3 (openat() on a directory descriptor): "
           "create and extract from the directory itself.",
    "zip": "zip 3.0 / unzip 6.0 with 64-bit offsets and Zip64. Permissions cannot be restored (no chmod): unzip "
           "prints `fchmod (file attributes) error: Function not implemented` and extracts anyway; timestamps "
           "are restored.",
    "openssl": "no sockets (no s_client/s_server), no async, no engines; `speed -multi` needs fork and is disabled.",
    "gawk": "`cmd | getline` / `print | \"cmd\"` need popen and fail at run time.",
    "xz": "threads disabled; presets above -9 need more memory than the 256 MiB cap to compress.",
    "sed": "`w file`/`e cmd` work except `e` (needs a child process).",
    "diffutils": "no `--from-file=-` with helpers; everything else is single-process.",
    "gzip": "gunzip/zcat are argv[0] aliases of gzip (not exported): use `gzip -d`/`gzip -dc`. Output files keep "
            "the default mode (WASI has no chmod).",
    "bzip2": "output files keep the default mode (WASI has no chmod).",
    "patch": "the permissions of a patched file are not restored (WASI has no chmod); its timestamps are.",
}


def sh(cmd):
    try:
        return subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=60).stdout.strip()
    except Exception:
        return ""


def read_versions(path):
    v = {}
    for line in open(path):
        parts = line.strip().split("|")
        if len(parts) >= 2 and not line.startswith("#"):
            v[parts[0]] = parts[1]
    return v


def read_tsv(path):
    d = {}
    if os.path.exists(path):
        for line in open(path):
            p = line.rstrip("\n").split("\t")
            if len(p) == 4:
                d[p[1]] = dict(tool=p[0], file=p[1], size=int(p[2]), sha256=p[3])
    return d


def read_timing(d):
    out = {}
    if os.path.isdir(d):
        for f in os.listdir(d):
            rec = {}
            for line in open(os.path.join(d, f)):
                if "=" in line:
                    k, _, val = line.strip().partition("=")
                    rec[k] = val
            out[f[:-4]] = rec
    return out


def fmt_extra(extra):
    L = []
    srt = extra.get("sort") or {}
    if srt:
        L.append("`sort` on a %d MB file (%d lines):" % (extra.get("sort_input_bytes", 0) // 1048576, 0))
        L.append("")
        L.append("| engine | seconds | max RSS (MB) | rc |")
        L.append("|---|---:|---:|---:|")
        for name in ["wasm3-ios", "wasm3", "wasmtime", "native"]:
            v = srt.get(name)
            if v is None:
                continue
            if isinstance(v, dict):
                L.append("| %s | %s | %s | %s |" % (name, v.get("seconds"), v.get("max_rss_mb"), v.get("rc")))
            else:
                L.append("| %s | %s | - | - |" % (name, v))
        L.append("")
    thr = extra.get("throughput") or {}
    if thr:
        L.append("Throughput on a 10 MB input (seconds; the native tool for scale):")
        L.append("")
        L.append("| job | wasm3-ios | wasm3 | wasmtime | native |")
        L.append("|---|---:|---:|---:|---:|")
        for job, vals in thr.items():
            cells = []
            for name in ["wasm3-ios", "wasm3", "wasmtime", "native"]:
                v = vals.get(name)
                cells.append(("%.2f" % v["seconds"]) if isinstance(v, dict) else ("-"))
            L.append("| %s | %s |" % (job, " | ".join(cells)))
        L.append("")
    return L


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="/out")
    ap.add_argument("--logs", default="/logs")
    ap.add_argument("--wasi", default="/wasi")
    ap.add_argument("--image", default="ocm-wasi")
    ap.add_argument("--image-size", default="")
    ap.add_argument("--primary", default="wasm3-ios")
    a = ap.parse_args()

    versions = read_versions(os.path.join(a.wasi, "versions.sh"))
    tsv = read_tsv(os.path.join(a.logs, "artifacts.tsv"))
    timing = read_timing(os.path.join(a.logs, "timing"))
    results_path = os.path.join(a.logs, "results.json")
    results = json.load(open(results_path)) if os.path.exists(results_path) else None
    extra_path = os.path.join(a.logs, "extra.json")
    extra = json.load(open(extra_path)) if os.path.exists(extra_path) else {}

    files = sorted(f for f in os.listdir(a.out) if f.endswith(".wasm3"))
    modules = []
    for f in files:
        p = os.path.join(a.out, f)
        tool = tsv.get(f, {}).get("tool", "unknown")
        h = hashlib.sha256(open(p, "rb").read()).hexdigest()
        ver = versions.get(tool, "?")
        if tool == "zip":
            ver = "3.0" if f[:-6] == "zip" else "6.0"
        modules.append(dict(file=f, module=f[:-6], tool=tool, version=ver,
                            size=os.path.getsize(p), sha256=h, license=LICENSES.get(tool, "?")))

    # per-module test status
    eng = {}
    if results:
        for ename, E in results["engines"].items():
            eng[ename] = {}
            for tid, r in E["results"].items():
                tt = results["tests"][tid]
                for mod in tt["modules"]:
                    eng[ename].setdefault(mod, []).append((tid, tt["severity"], r))
    for m in modules:
        mod = m["module"]
        m["status"] = "untested"
        if results and a.primary in eng:
            tests = eng[a.primary].get(mod, [])
            core_failed = [t[0] for t in tests if t[1] == "core" and not t[2]["pass_"]]
            failed = [t[0] for t in tests if not t[2]["pass_"]]
            m["tests_total"] = len(tests)
            m["tests_failed"] = failed
            if tests and core_failed:
                status = "broken"
            elif tests and (failed or NOTES.get(mod)):
                status = "works with notes"
            elif tests:
                status = "works"
            else:
                status = "untested"
            m["status"] = status
            for ename in results["engines"]:
                e_tests = eng.get(ename, {}).get(mod, [])
                m["pass_" + ename] = "%d/%d" % (sum(1 for t in e_tests if t[2]["pass_"]), len(e_tests))
        if NOTES.get(mod):
            m["notes"] = NOTES[mod]

    groups = {}
    for m in modules:
        g = groups.setdefault(m["tool"], dict(files=0, size=0, modules=[], version=versions.get(m["tool"], "?"),
                                              license=LICENSES.get(m["tool"], "?")))
        g["files"] += 1
        g["size"] += m["size"]
        g["modules"].append(m["module"])
    gnu_total = sum(g["size"] for t, g in groups.items() if t != "busybox")
    bb_size = groups.get("busybox", {}).get("size", 0)

    bb_applets = []
    bb_smoke_fail = {}
    if results:
        for ename, E in results["engines"].items():
            if "busybox_applets" in E:
                bb_applets = E["busybox_applets"]
                bb_smoke_fail[ename] = E.get("busybox_smoke_failures", {})

    lat = {}
    if results:
        for ename, E in results["engines"].items():
            if "latency_ms" in E:
                lat[ename] = E["latency_ms"]
        lat["native"] = results.get("native_latency_ms", {})

    wasi_version = "?"
    try:
        wasi_version = open(os.path.join(os.environ.get("WASI_SDK_PATH", "/opt/wasi-sdk"), "VERSION")).read().strip().splitlines()[0]
    except Exception:
        pass
    info = {
        "image": a.image, "image_size": a.image_size,
        "wasi_sdk": wasi_version,
        "wasm3_master": sh("wasm3 --version | head -n 2 | tr '\\n' ' '"),
        "wasm3_ios": "holzschu/wasm3@0e791b31dd43 (the wasm3 submodule of ios_system v3.0.6/3.0.7) + ios_system shell_cmds_ios/wasm3.c",
        "wasmtime": sh("wasmtime --version"),
        "build_times_seconds": {t: timing.get(t, {}).get("seconds") for t in TOOLS if timing.get(t)},
        "gnu_total_bytes": gnu_total, "busybox_bytes": bb_size,
        "busybox_applet_count": len(bb_applets),
        "latency_ms": lat, "measurements": extra,
    }

    manifest = dict(info=info, groups=groups, busybox_applets=bb_applets,
                    busybox_applet_smoke_failures=bb_smoke_fail, modules=modules)
    with open(os.path.join(a.out, "MANIFEST.json"), "w") as f:
        json.dump(manifest, f, indent=1, sort_keys=True)

    # --- markdown -----------------------------------------------------------
    L = []
    L.append("# WASI command-line tools for ios_system's wasm3 - manifest\n")
    L.append("Generated by `tools/wasi/make_manifest.py`. Status is decided on the app's own interpreter "
             "(**%s**: holzschu/wasm3 @0e791b3, the wasm3 submodule of ios_system 3.0.6/3.0.7, plus ios_system's "
             "`wasm3` driver); the `wasm3`/`wasmtime` columns show the pass counts of the same smoke tests on "
             "upstream wasm3 master and on wasmtime.\n" % a.primary)
    L.append("Toolchain: wasi-sdk %s, %s, %s. Image `%s`%s.\n" % (
        info["wasi_sdk"], info["wasm3_master"], info["wasmtime"], a.image,
        (" (%s)" % a.image_size) if a.image_size else ""))
    L.append("Link flags of every module: `-Os -std=gnu17`, `-Wl,--stack-first`, `-Wl,-z,stack-size=1048576` "
             "(1 MiB C stack), `-Wl,--max-memory=268435456` (256 MiB cap), `--wrap` of `poll_oneoff`; linked "
             "with `libocmwasi.a` (compatibility layer, tools/wasi/shim/) and wasi-libc's "
             "`-lwasi-emulated-signal -lwasi-emulated-mman -lwasi-emulated-getpid -lwasi-emulated-process-clocks`. "
             "The coreutils programs that format a long double (`seq`, `printf`, `sort`, `od`, `numfmt`, "
             "`getlimits`) also link `-lc-printscan-long-double`.\n")
    L.append("## Summary\n")
    L.append("| what | value |")
    L.append("|---|---|")
    L.append("| modules | %d |" % len(modules))
    L.append("| GNU/other modules (everything except busybox) | %d files, %.2f MiB |" % (
        len(modules) - (1 if "busybox" in groups else 0), gnu_total / 1048576))
    L.append("| busybox.wasm3 | 1 file, %.2f MiB, %d applets |" % (bb_size / 1048576, len(bb_applets)))
    L.append("| status on %s | works: %d, works with notes: %d, broken: %d, untested: %d |" % (
        a.primary,
        sum(1 for m in modules if m["status"] == "works"),
        sum(1 for m in modules if m["status"] == "works with notes"),
        sum(1 for m in modules if m["status"] == "broken"),
        sum(1 for m in modules if m["status"] == "untested")))
    L.append("")
    L.append("## Sizes per tool\n")
    L.append("| tool | version | licence | files | bytes |")
    L.append("|---|---|---|---:|---:|")
    for tname in TOOLS:
        if tname in groups:
            L.append("| %s | %s | %s | %d | %d |" % (tname, versions.get(tname, "?"), LICENSES.get(tname, "?"),
                                                   groups[tname]["files"], groups[tname]["size"]))
    L.append("")
    L.append("### Build time (wall clock, inside Docker)\n")
    L.append("| tool | seconds |")
    L.append("|---|---:|")
    for tname in TOOLS:
        s = info["build_times_seconds"].get(tname)
        if s is not None:
            L.append("| %s | %s |" % (tname, s))
    L.append("")
    L.append("### Start-up latency (ms per run, mean of 20, including the host process)\n")
    engines = [e for e in ["wasm3-ios", "wasm3", "wasmtime"] if e in lat]
    L.append("| command | %s | native |" % " | ".join(engines))
    L.append("|---|" + "---:|" * (len(engines) + 1))
    for cmd, label in [("true", "coreutils `true`"), ("seq", "coreutils `seq 1 5`"),
                       ("openssl-version", "`openssl version` (2.6 MB module)"), ("busybox-true", "busybox `true`")]:
        cells = []
        any_v = False
        for e in engines:
            v = lat.get(e, {}).get(cmd)
            any_v = any_v or v is not None
            cells.append("%.1f" % v if isinstance(v, (int, float)) else "-")
        nat = lat.get("native", {}).get(cmd)
        if any_v or nat is not None:
            L.append("| %s | %s | %s |" % (label, " | ".join(cells), "%.1f" % nat if isinstance(nat, (int, float)) else "-"))
    L.append("")
    L.append("Every invocation re-parses and re-compiles the module (ios_system keeps no cache), so start-up "
             "grows with module size and with the number of functions actually reached.\n")
    if extra:
        L.append("### Measurements\n")
        L.extend(fmt_extra(extra))
    L.append("## Modules\n")
    L.append("| module | tool | version | licence | size (bytes) | SHA-256 | status (%s) | wasm3 master | wasmtime | notes |" % a.primary)
    L.append("|---|---|---|---|---:|---|---|---|---|---|")
    for m in modules:
        note = (m.get("notes", "") + (" Failed: " + ", ".join(m.get("tests_failed", [])) if m.get("tests_failed") else "")).strip()
        L.append("| %s | %s | %s | %s | %d | `%s` | %s | %s | %s | %s |" % (
            m["module"], m["tool"], m["version"], m.get("license", "?"), m["size"], m["sha256"], m["status"],
            m.get("pass_wasm3", "-"), m.get("pass_wasmtime", "-"), note or "-"))
    L.append("")
    L.append("## BusyBox applets (%d)\n" % len(bb_applets))
    L.append("From `busybox.wasm3 --list` on %s. Every applet was started with `--help` on each engine; the ones that "
             "crashed the interpreter are listed after the list.\n" % a.primary)
    for i in range(0, len(bb_applets), 10):
        L.append(", ".join(bb_applets[i:i + 10]) + "  ")
    L.append("")
    for ename, fails in bb_smoke_fail.items():
        L.append("- `--help` crashes on **%s**: %s" % (ename, ", ".join("%s (%s)" % kv for kv in sorted(fails.items())) or "none"))
    L.append("")
    L.append("## What does not work, and why\n")
    L.append(OPEN_NOTES)
    with open(os.path.join(a.out, "MANIFEST.md"), "w") as f:
        f.write("\n".join(L) + "\n")
    print("wrote %s (%d modules, %d busybox applets)" % (os.path.join(a.out, "MANIFEST.md"), len(modules), len(bb_applets)))


OPEN_NOTES = """\
* **fork/exec, pipes inside a tool, `$(...)`, xargs, `find -exec`, `tar -z**: a WebAssembly module cannot create processes. The shims make `fork`/`exec`/`system`/`popen` fail with `ENOSYS`; the tools report an error instead of hanging. Pipes between two wasm *commands* are fine: ios_system runs each side as its own thread.
* **setjmp/longjmp**: wasi-libc 34 only offers them through the exception-handling proposal, and the app's wasm3 refuses to parse such modules ("wasm3 does not handle exceptions or setjmp/longjmp (yet)"). All tools are built with a setjmp that never jumps (shim/include/setjmp.h); busybox `ash` therefore exits (status 2) instead of unwinding on errors, and `vi` cannot be interrupted. GNU tools do not use setjmp.
* **poll_oneoff**: not implemented by the app's wasm3 (its source marks it "TODO?"). wasi-libc's `nanosleep`/`sleep` go through it and would abort with "missing imported function"; the modules wrap the import and wait on the clock instead (busy-wait, shim/ocmwasi_poll.c). `poll`/`select` on descriptors return ENOSYS.
* **chmod/chown/fchown/statfs**: WASI has no such calls; wasi-libc returns ENOSYS (`chmod` prints "Function not implemented"), `df` has nothing to report. rename works, so `sed -i` and `patch` work.
* **users**: no `/etc/passwd`, no uids. The shim reports uid/gid 501 ("mobile" on iOS); `ls -l`, `id` print numbers; `whoami`/`logname` have no name to print.
* **terminals**: no `/dev/tty`, no `ioctl`; `isatty` is false for all descriptors (ios_system wires stdio to files/pipes anyway), so there is no colour, no progress bars and no interactive `vi`/`less`.
* **locale/timezone**: only the C/POSIX locale exists (`LANG` is ignored; `sort` is byte-order). No `/usr/share/zoneinfo`: `date` with `TZ=<zone>` falls back to UTC; `-u` and `TZ=UTC` work.
* **network**: no sockets at all (`openssl s_client`, `nc`, `wget` are not built).
* **paths**: at most 511 bytes (ios_system's WASI shim returns EINVAL beyond), and a wasm command's working directory is the app's `/` unless the shell exports `PWD` (the shim's constructor calls `chdir(getenv("PWD"))`; in the app the process directory is `/` and `PWD` is the job directory below it).
* **directory descriptors**: ios_system's wasm3 ignores the directory descriptor of every `*at()` call and resolves the path against the process directory. Tools that walk a tree through descriptors therefore fail: `tar -C DIR`, GNU `grep -r`, `find`; and nothing can rebind stdin/stdout to a file (`freopen()` needs fd_renumber, `dup2()` does not exist), so `uniq FILE` & co. are patched to read through a stream of their own (patches/coreutils/0002) and `uniq IN OUT` & co. fail.
* **memory**: each module declares a 256 MiB maximum; `malloc` beyond it fails cleanly ("out of memory") on wasm3 and wasmtime instead of taking the app down. wasm3 grows the linear memory as needed (`memory.grow` works; without a declared maximum a module grew to 1.5 GiB under the app's interpreter).
* **interpreter stack**: ios_system gives wasm3 a 1 MiB runtime stack; deep recursion (a few thousand nested calls) traps with "stack overflow" regardless of the C stack size.
"""

if __name__ == "__main__":
    main()
