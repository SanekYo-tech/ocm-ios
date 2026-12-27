#!/usr/bin/env python3
"""Turn the binary modules of installed packages into framework bundles.

On iOS a binary module only loads when it is a framework in the app's Frameworks/
folder, signed with the app. This takes an installed package tree (what
`pip install --target` produced), moves every .so into its own
`Frameworks/PyExt_<hash>.framework/` with a minimal Info.plist, deletes the .so from
the package, and records the mapping in `PyExtManifest.json`, which
`_ocm_extfinder` reads on the device.

    python3 repack_wheel.py site-packages --out wheelhouse [--append] [--expect-macho]
    python3 repack_wheel.py lean --out wheelhouse/wheels dist/*.whl

`lean` rewrites wheels without their .so entries (RECORD updated). Such a wheel is
only complete inside the app, where the import of the binary module is served from
the framework; it is what `pip install` can use on the device, and it keeps the
unsigned binary out of the user's site-packages.

The frameworks are left unsigned: the app's CI ad-hoc signs them and the
sideloader signs them again with the user's identity.

The module name comes from the path: `numpy/_core/_multiarray_umath.cpython-313-iphoneos.so`
under site-packages is `numpy._core._multiarray_umath`. The framework is named after
a hash of that name, so it contains only [A-Za-z0-9_]: dots in framework names are
legal for codesign, but they confuse enough build tools to be worth avoiding.
"""

import argparse
import csv
import hashlib
import io
import json
import os
import plistlib
import shutil
import sys
import zipfile

MANIFEST_NAME = "PyExtManifest.json"
MANIFEST_FORMAT = 1
PREFIX = "PyExt_"
DEFAULT_ROOT = "../.."                 # Resources/python/PyExtManifest.json -> the app bundle
DEFAULT_BUNDLE_ID = "app.opencodemob.ios.pyext"
EXTENSION_SUFFIXES = (".so",)      # covers .cpython-313-iphoneos.so and .abi3.so too
MACHO_MAGICS = (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbf", b"\xce\xfa\xed\xfe")


def framework_name(fullname):
    return PREFIX + hashlib.sha1(fullname.encode("utf-8")).hexdigest()[:12]


def module_name(root, path):
    """The dotted import name of an extension file under root (which is on sys.path)."""
    relative = os.path.relpath(path, root)
    folder, filename = os.path.split(relative)
    stem = filename.split(".", 1)[0]
    parts = [part for part in folder.split(os.sep) if part] if folder else []
    return ".".join(parts + [stem])


def is_extension(filename):
    return filename.endswith(EXTENSION_SUFFIXES)


def is_macho(path):
    with open(path, "rb") as handle:
        return handle.read(4) in MACHO_MAGICS


def find_extensions(root):
    """Yields (path, fullname) for every extension file below root."""
    for folder, dirs, files in os.walk(root):
        dirs[:] = sorted(d for d in dirs if not d.endswith(("-dist-info", ".dist-info")))
        for filename in sorted(files):
            if is_extension(filename):
                yield os.path.join(folder, filename), module_name(root, os.path.join(folder, filename))


def dist_metadata(root):
    """name -> {version, license} and file path -> name, from the *.dist-info folders
    under root. The name is the one in METADATA, not the folder: the folder carries
    the version too (somepkg-1.0.dist-info -> somepkg)."""
    infos = {}
    owners = {}
    for entry in os.listdir(root):
        if not entry.endswith(".dist-info"):
            continue
        folder = os.path.join(root, entry)
        metadata = os.path.join(folder, "METADATA")
        if not os.path.isfile(metadata):
            continue
        fields = {}
        with open(metadata, encoding="utf-8", errors="replace") as handle:
            for line in handle:
                if not line.strip():
                    break            # end of the headers
                key, sep, value = line.partition(":")
                if sep and key.lower() in ("name", "version", "license", "license-expression"):
                    fields[key.lower()] = value.strip()
        if "name" not in fields:
            continue
        infos[fields["name"]] = {
            "version": fields.get("version", "?"),
            "license": fields.get("license-expression") or fields.get("license") or "",
        }
        record = os.path.join(folder, "RECORD")
        if os.path.isfile(record):
            with open(record, encoding="utf-8", newline="") as handle:
                for row in csv.reader(handle):
                    if row:
                        owners[os.path.normpath(row[0])] = fields["name"]
    return infos, owners


def dist_of(owners, root, path):
    """The distribution a file belongs to, by its RECORD; the top-level folder otherwise."""
    relative = os.path.normpath(os.path.relpath(path, root))
    if relative in owners:
        return owners[relative]
    return relative.split(os.sep)[0] if os.sep in relative else None


def plist_for(name, fullname, dist, minimum_ios, bundle_id):
    return {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleExecutable": name,
        "CFBundleIdentifier": f"{bundle_id}.{name[len(PREFIX):]}",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": name,
        "CFBundlePackageType": "FMWK",
        "CFBundleShortVersionString": "1.0.0",
        "CFBundleVersion": "1",
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "MinimumOSVersion": minimum_ios,
        # What this framework is, for whoever opens the bundle.
        "OCMPythonModule": fullname,
        "OCMPythonDistribution": dist or "",
    }


def write_framework(binary, fullname, out, origin, minimum_ios, bundle_id):
    name = framework_name(fullname)
    bundle = os.path.join(out, "Frameworks", name + ".framework")
    if os.path.exists(bundle):
        shutil.rmtree(bundle)
    os.makedirs(bundle)
    target = os.path.join(bundle, name)
    shutil.copy2(binary, target)
    os.chmod(target, 0o755)
    with open(os.path.join(bundle, "Info.plist"), "wb") as handle:
        plistlib.dump(plist_for(name, fullname, origin.get("dist"), minimum_ios, bundle_id),
                      handle, fmt=plistlib.FMT_XML, sort_keys=True)
    # Where the binary came from, relative to the package root (the convention
    # CPython's own .fwork packaging uses for the reverse direction).
    with open(os.path.join(bundle, name + ".origin"), "w", encoding="utf-8", newline="\n") as handle:
        handle.write(origin["path"] + "\n")
    os.remove(binary)
    return name, os.path.relpath(target, out).replace(os.sep, "/")


def write_third_party(out, packages):
    lines = ["# Third-party packages in this wheelhouse", "",
             "Native modules are frameworks in `Frameworks/`; the package trees are in `site-packages/`.", "",
             "| Package | Version | License | Binary modules |", "|---|---|---|---|"]
    for name in sorted(packages):
        info = packages[name]
        modules = ", ".join(f"`{m}`" for m in info["modules"])
        lines.append(f"| {name} | {info['version']} | {info['license'] or 'see METADATA'} | {modules} |")
    with open(os.path.join(out, "THIRD_PARTY.md"), "w", encoding="utf-8", newline="\n") as handle:
        handle.write("\n".join(lines) + "\n")


def warn_stray_dylibs(root):
    stray = []
    for folder, _, files in os.walk(root):
        for filename in files:
            if filename.endswith(".dylib"):
                stray.append(os.path.relpath(os.path.join(folder, filename), root))
    if stray:
        print(f"warning: {len(stray)} shared libraries that are not extension modules stay in the "
              f"package tree and will not load on a device unless their loader finds them: "
              + ", ".join(stray[:5]) + (" ..." if len(stray) > 5 else ""), file=sys.stderr)


def load_manifest(path):
    if not os.path.isfile(path):
        return {"format": MANIFEST_FORMAT, "modules": {}, "packages": {}}
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)
    if data.get("format") != MANIFEST_FORMAT:
        sys.exit(f"{path}: manifest format {data.get('format')!r}, expected {MANIFEST_FORMAT}")
    data.setdefault("modules", {})
    data.setdefault("packages", {})
    return data


def repack(args):
    roots = [os.path.abspath(r) for r in args.roots]
    out = os.path.abspath(args.out)
    os.makedirs(os.path.join(out, "Frameworks"), exist_ok=True)
    manifest_path = os.path.join(out, MANIFEST_NAME)
    if os.path.exists(manifest_path) and not args.append:
        sys.exit(f"{manifest_path} exists; pass --append to add to it, or remove it")
    manifest = load_manifest(manifest_path)
    manifest["format"] = MANIFEST_FORMAT
    manifest["python"] = args.python_version
    manifest["root"] = args.root
    if args.wheels:
        manifest["wheels"] = args.wheels
    packages = manifest["packages"]

    count = 0
    for root in roots:
        infos, owners = dist_metadata(root)
        for path, fullname in find_extensions(root):
            if args.expect_macho and not is_macho(path):
                sys.exit(f"{path}: not a Mach-O file, refusing to make a framework of it")
            name = framework_name(fullname)
            rel = os.path.relpath(path, root).replace(os.sep, "/")
            existing = manifest["modules"].get(fullname)
            if existing and existing != f"Frameworks/{name}.framework/{name}":
                sys.exit(f"{fullname}: already mapped to {existing}, refusing to replace it with {rel}")
            dist = dist_of(owners, root, path)
            info = infos.get(dist, {})
            origin = {"path": rel, "dist": f"{dist} {info.get('version', '')}".strip() if dist else ""}
            if existing and os.path.exists(os.path.join(out, existing)):
                os.remove(path)           # the same module came with two trees
            else:
                _, rel_target = write_framework(path, fullname, out, origin, args.minimum_ios, args.bundle_id)
                manifest["modules"][fullname] = rel_target
                package = packages.setdefault(dist or "(unknown package)", {
                    "version": info.get("version", "?"), "license": info.get("license", ""), "modules": []})
                package["modules"].append(fullname)
            count += 1
        warn_stray_dylibs(root)

    for info in packages.values():
        info["modules"] = sorted(set(info["modules"]))
    with open(manifest_path, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(manifest, handle, indent=2, sort_keys=True)
        handle.write("\n")
    write_third_party(out, packages)
    frameworks = len([n for n in os.listdir(os.path.join(out, "Frameworks")) if n.endswith(".framework")])
    print(f"repacked {count} binary module(s) into {frameworks} framework(s) under {out}/Frameworks; "
          f"manifest: {manifest_path}")


def lean(args):
    """Wheels without their binary modules, for pip on the device."""
    os.makedirs(args.out, exist_ok=True)
    for wheel in args.wheels:
        removed = []
        buffer = io.BytesIO()
        with zipfile.ZipFile(wheel) as source, zipfile.ZipFile(buffer, "w") as target:
            for entry in source.infolist():
                if is_extension(entry.filename):
                    removed.append(entry.filename)
                    continue
                if entry.filename.endswith(".dist-info/RECORD"):
                    continue
                target.writestr(entry, source.read(entry))
            for entry in source.infolist():
                if not entry.filename.endswith(".dist-info/RECORD"):
                    continue
                rows = [row for row in csv.reader(io.TextIOWrapper(source.open(entry), encoding="utf-8"))
                        if row and row[0] not in removed]
                text = io.StringIO()
                csv.writer(text, lineterminator="\n").writerows(rows)
                target.writestr(entry.filename, text.getvalue())
        with open(os.path.join(args.out, os.path.basename(wheel)), "wb") as handle:
            handle.write(buffer.getvalue())
        print(f"{os.path.basename(wheel)}: {len(removed)} binary module(s) left out")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)

    rep = sub.add_parser("repack", help="move the .so files of installed packages into frameworks (the default command)")
    rep.add_argument("roots", nargs="+", help="installed package tree, e.g. site-packages")
    rep.add_argument("--out", required=True, help="wheelhouse folder: Frameworks/, PyExtManifest.json, THIRD_PARTY.md")
    rep.add_argument("--append", action="store_true", help="merge into the manifest that already exists in --out")
    rep.add_argument("--root", default=DEFAULT_ROOT, help=f"the app bundle, relative to the manifest (default {DEFAULT_ROOT})")
    rep.add_argument("--wheels", default="", help="folder of lean wheels for pip, relative to the app bundle")
    rep.add_argument("--python-version", default="3.13", help="the Python the binaries were built for; recorded in the manifest")
    rep.add_argument("--minimum-ios", default=None, help="MinimumOSVersion of the frameworks (default 13.0)")
    rep.add_argument("--bundle-id", default=DEFAULT_BUNDLE_ID, help="prefix of the frameworks' CFBundleIdentifier")
    rep.add_argument("--expect-macho", action="store_true", help="refuse files that are not Mach-O")
    rep.set_defaults(func=repack, minimum_ios="13.0")

    lea = sub.add_parser("lean", help="rewrite wheels without their .so files")
    lea.add_argument("wheels", nargs="+")
    lea.add_argument("--out", required=True)
    lea.set_defaults(func=lean)
    argv = sys.argv[1:]
    if argv and argv[0] not in ("repack", "lean", "-h", "--help"):
        argv.insert(0, "repack")
    args = parser.parse_args(argv)
    args.func(args)


if __name__ == "__main__":
    main()
