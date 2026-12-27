#!/usr/bin/env python3
"""Measurements for the manifest: large inputs, speed, memory.

    python3 test/measure.py [--out /out] [--results /logs/extra.json]

Runs the same module through the app's interpreter (wasm3-ios, cwd = the iOS
app's "/"), upstream wasm3 and wasmtime, next to the native tool:
  * `sort` on a 50 MB file (does linear memory grow that far? how long?)
  * grep / gzip / xz / bzip2 / sha256sum on a 10 MB file
  * interpreter throughput (gawk arithmetic loop)
Peak memory is the host process' max RSS (includes the interpreter itself).
"""

import argparse
import json
import os
import shutil
import subprocess
import time


def run(cmd, cwd, stdin=None, stdout=None, timeout=3600):
    t0 = time.time()
    p = subprocess.run(["/usr/bin/time", "-f", "%M"] + cmd, cwd=cwd, stdin=stdin, stdout=stdout,
                       stderr=subprocess.PIPE, timeout=timeout)
    dt = time.time() - t0
    rss = 0
    try:
        rss = int(p.stderr.decode().strip().splitlines()[-1])
    except Exception:
        pass
    return dt, rss, p.returncode


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="/out")
    ap.add_argument("--results", default="/logs/extra.json")
    ap.add_argument("--sort-mb", type=int, default=50)
    a = ap.parse_args()
    out = os.path.abspath(a.out)
    sb = "/tmp/measure"
    shutil.rmtree(sb, ignore_errors=True)
    os.makedirs(sb + "/tmp", exist_ok=True)
    env = dict(os.environ, LC_ALL="C", TZ="UTC", HOME="/home/u", PWD="/")
    for k in ("CC", "CFLAGS", "CPPFLAGS", "LDFLAGS", "LDLIBS", "CXX", "CXXFLAGS"):
        env.pop(k, None)

    # corpus: ~50 MB of shuffled numbers (7 lines of 7 digits per 10 bytes)
    subprocess.run("head -c %d /dev/urandom | base64 | head -c %d > big.txt" % (a.sort_mb * 1024 * 1024, a.sort_mb * 1024 * 1024),
                   shell=True, cwd=sb, check=True)
    subprocess.run("seq 1 %d | shuf --random-source=<(head -c 40000000 /dev/urandom) > lines.txt" % (a.sort_mb * 130000),
                   shell=True, cwd=sb, check=True, executable="/bin/bash")
    subprocess.run("head -c 10000000 big.txt > ten.txt", shell=True, cwd=sb, check=True)
    size_lines = os.path.getsize(sb + "/lines.txt")

    def ios(mod, *args):
        return ["wasm3-ios", "%s/%s.wasm3" % (out, mod)] + list(args)

    def w3(mod, *args):
        return ["wasm3", "--stack-size", "1048576", "%s/%s.wasm3" % (out, mod)] + list(args)

    def wt(mod, *args):
        return ["wasmtime", "--dir", sb + "::/", "%s/%s.wasm3" % (out, mod)] + list(args)

    res = {"sort_input_bytes": size_lines, "sort": {}, "throughput": {}}
    devnull = open(os.devnull, "wb")
    for name, cmd in [("wasm3-ios", ios("sort")), ("wasm3", w3("sort")), ("wasmtime", wt("sort")), ("native", ["sort"])]:
        with open(sb + "/lines.txt", "rb") as f:
            try:
                dt, rss, rc = run(cmd, sb, stdin=f, stdout=devnull)
                res["sort"][name] = {"seconds": round(dt, 1), "max_rss_mb": round(rss / 1024), "rc": rc}
            except subprocess.TimeoutExpired:
                res["sort"][name] = {"seconds": ">3600", "max_rss_mb": None, "rc": None}
            except FileNotFoundError:
                res["sort"][name] = None
        print("sort", name, res["sort"][name], flush=True)

    jobs = [
        ("grep-count", "grep", ["-c", "the"], "ten.txt"),
        ("gzip-compress", "gzip", ["-c"], "ten.txt"),
        ("xz-compress", "xz", ["-c"], "ten.txt"),
        ("bzip2-compress", "bzip2", ["-c"], "ten.txt"),
        ("sha256sum", "sha256sum", [], "ten.txt"),
    ]
    for jname, mod, args, fn in jobs:
        if not os.path.exists("%s/%s.wasm3" % (out, mod)):
            continue
        res["throughput"][jname] = {}
        for name, cmd in [("wasm3-ios", ios(mod, *args)), ("wasm3", w3(mod, *args)), ("wasmtime", wt(mod, *args)), ("native", [mod] + args)]:
            if name == "native" and not shutil.which(mod):
                continue
            with open(sb + "/" + fn, "rb") as f:
                try:
                    dt, rss, rc = run(cmd, sb, stdin=f, stdout=devnull)
                    res["throughput"][jname][name] = {"seconds": round(dt, 2), "max_rss_mb": round(rss / 1024), "rc": rc}
                except Exception as e:
                    res["throughput"][jname][name] = "error: %s" % type(e).__name__
        print(jname, res["throughput"][jname], flush=True)

    # gawk arithmetic: interpreter-bound, no I/O
    prog = 'BEGIN{for(i=0;i<3000000;i++)s+=i*1.5;printf "%.0f\\n",s}'
    res["throughput"]["gawk-loop"] = {}
    for name, cmd in [("wasm3-ios", ios("gawk", prog)), ("wasm3", w3("gawk", prog)), ("wasmtime", wt("gawk", prog)), ("native", ["gawk", prog])]:
        if name == "native" and not shutil.which("gawk"):
            continue
        try:
            t0 = time.time(); p = subprocess.run(cmd, cwd=sb, capture_output=True, env=env, timeout=1800); dt = time.time() - t0
            res["throughput"]["gawk-loop"][name] = {"seconds": round(dt, 2), "rc": p.returncode, "out": p.stdout.decode().strip()[:20]}
        except Exception as e:
            res["throughput"]["gawk-loop"][name] = "error: %s" % type(e).__name__
    print("gawk-loop", res["throughput"]["gawk-loop"], flush=True)

    with open(a.results, "w") as f:
        json.dump(res, f, indent=1)
    print("wrote", a.results)


if __name__ == "__main__":
    main()
