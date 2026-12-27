#!/usr/bin/env python3
"""Write the manifest of the modules the app embeds: Resources/wasm/MANIFEST.json.

The app ships a subset of the modules built by tools/wasi (build.ps1 -Test
writes the full MANIFEST.json into the output directory). This script derives
the bundle manifest from that full one, in the same structure, for exactly the
`.wasm3` files that lie next to it, and checks every file against the SHA-256
of the build it came from:

    python tools\\wasi\\bundle_manifest.py                       # write
    python tools\\wasi\\bundle_manifest.py --check               # verify only
    python tools\\wasi\\bundle_manifest.py --full <MANIFEST.json> --bundle <dir>

Runs on the host (Python 3) or in the ocm-wasi container. `Tests/Unit/
WasiUtilitiesTests.swift` reads the bundle manifest to enumerate the embedded
tools, so a module that is not listed there is not tested, and a listed module
that is not in the bundle fails the `which` test.
"""

import argparse
import hashlib
import json
import os
import sys


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def build(full, bundle_dir):
    files = sorted(f for f in os.listdir(bundle_dir) if f.endswith(".wasm3"))
    by_file = {m["file"]: m for m in full.get("modules", [])}
    problems = []
    modules = []
    for f in files:
        m = by_file.get(f)
        if m is None:
            problems.append("%s is not in the build manifest" % f)
            continue
        p = os.path.join(bundle_dir, f)
        digest = sha256(p)
        if digest != m["sha256"]:
            problems.append("%s differs from the build (sha256 %s... != %s...)" % (f, digest[:12], m["sha256"][:12]))
            continue
        if os.path.getsize(p) != m["size"]:
            problems.append("%s has %d bytes, the build had %d" % (f, os.path.getsize(p), m["size"]))
            continue
        entry = dict(m)
        modules.append(entry)

    groups = {}
    for m in modules:
        g = groups.setdefault(m["tool"], dict(files=0, size=0, modules=[], version=m.get("version", "?"),
                                              license=m.get("license", "?")))
        g["files"] += 1
        g["size"] += m["size"]
        g["modules"].append(m["module"])
    for g in groups.values():
        g["modules"].sort()

    bundle = dict(
        path="Resources/wasm",
        modules=len(modules),
        bytes=sum(m["size"] for m in modules),
        status_on_wasm3_ios={s: sum(1 for m in modules if m.get("status") == s)
                             for s in ("works", "works with notes", "broken", "untested")},
        full_manifest=dict(image=full.get("info", {}).get("image"),
                           wasi_sdk=full.get("info", {}).get("wasi_sdk"),
                           wasm3_ios=full.get("info", {}).get("wasm3_ios")),
    )
    manifest = dict(
        info=full.get("info", {}),
        busybox_applets=full.get("busybox_applets", []) if any(m["tool"] == "busybox" for m in modules) else [],
        busybox_applet_smoke_failures=full.get("busybox_applet_smoke_failures", {}) if any(m["tool"] == "busybox" for m in modules) else {},
        groups=groups,
        modules=modules,
        bundle=bundle,
    )
    return manifest, problems


def main():
    repo = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap = argparse.ArgumentParser()
    ap.add_argument("--full", default=os.path.join(os.environ.get("LOCALAPPDATA", ""), "Temp", "opencode", "wasi", "out", "MANIFEST.json"),
                    help="the full MANIFEST.json of the build (default: tools/wasi's output directory)")
    ap.add_argument("--bundle", default=os.path.join(repo, "Resources", "wasm"),
                    help="the directory of the embedded modules (default: Resources/wasm)")
    ap.add_argument("--check", action="store_true", help="only verify the bundle against the build manifest")
    a = ap.parse_args()

    try:
        full = json.load(open(a.full, encoding="utf-8"))
    except OSError as e:
        sys.exit("cannot read the build manifest %s: %s (run build.ps1 -Test first)" % (a.full, e))
    if "modules" not in full:
        sys.exit("%s has no modules: not a build manifest" % a.full)

    manifest, problems = build(full, a.bundle)
    out = os.path.join(a.bundle, "MANIFEST.json")
    current = None
    if os.path.exists(out):
        try:
            current = json.load(open(out, encoding="utf-8"))
        except ValueError:
            current = None

    for p in problems:
        print("ERROR: " + p)
    if problems:
        sys.exit(1)

    if a.check:
        old = (current or {}).get("modules", [])
        new = manifest["modules"]
        same_modules = len(old) == len(new) and all(
            o.get("file") == n["file"] and o.get("sha256") == n["sha256"] and o.get("status") == n.get("status")
            and o.get("size") == n.get("size") for o, n in zip(old, new))
        if current is None or not same_modules or current.get("bundle", {}).get("modules") != manifest["bundle"]["modules"]:
            print("STALE: %s does not describe the bundle: run bundle_manifest.py" % out)
            sys.exit(1)
        print("ok: %s lists the %d embedded modules (%d bytes)" % (out, manifest["bundle"]["modules"], manifest["bundle"]["bytes"]))
        return

    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(manifest, f, indent=1, sort_keys=True, ensure_ascii=False)
        f.write("\n")
    print("wrote %s: %d modules, %d bytes" % (out, manifest["bundle"]["modules"], manifest["bundle"]["bytes"]))
    for tool, g in sorted(manifest["groups"].items()):
        print("  %-12s %2d files %9d bytes  %s" % (tool, g["files"], g["size"], g["license"]))


if __name__ == "__main__":
    main()
