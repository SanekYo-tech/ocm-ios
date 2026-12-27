"""Static consistency checks that need no toolchain: what the project declares must exist.

usage: python static-checks.py <repo>

Checks:
- every `framework:` path in project.yml exists (Vendor/BoringSSL.xcframework is built in CI
  and is the one allowed absence), and every `path:` source or resource exists;
- every xcframework the app embeds has an `ios-arm64` slice and a simulator slice with x86_64
  (the simulator tests run on an Intel runner);
- the `expected` frameworks list in DiagnosticsReport.swift equals the `embed: true` set of
  project.yml;
- both command plists are valid XML plists and every entry has the documented shape
  (`[binary, function, getopt, operatesOn]` or `{"bin": ..., "func": ...}`);
- every plist entry whose framework is embedded names an existing framework binary.
"""

import os
import plistlib
import re
import sys

repo = sys.argv[1]
problems = []


def read(path):
    with open(os.path.join(repo, path), encoding="utf-8") as handle:
        return handle.read()


# --- project.yml ---------------------------------------------------------------------------

project = read("project.yml")
frameworks = re.findall(r"^\s*- framework:\s*(\S+)", project, re.M)
embedded = []
for path in frameworks:
    if path.startswith("Vendor/BoringSSL"):
        continue
    if not os.path.isdir(os.path.join(repo, path)):
        problems.append("project.yml: framework %s does not exist" % path)
        continue
    info = os.path.join(repo, path, "Info.plist")
    if not os.path.isfile(info):
        problems.append("%s: no Info.plist" % path)
        continue
    with open(info, "rb") as handle:
        libraries = plistlib.load(handle).get("AvailableLibraries", [])
    identifiers = {library.get("LibraryIdentifier") for library in libraries}
    # libssh2 names its device slice ios-arm64_arm64e; CI thins it to arm64.
    if not any(identifier.startswith("ios-arm64") and "simulator" not in identifier and "maccatalyst" not in identifier for identifier in identifiers):
        problems.append("%s: no ios-arm64 slice" % path)
    simulator = [identifier for identifier in identifiers if "simulator" in identifier]
    if not simulator:
        problems.append("%s: no simulator slice" % path)
    else:
        archs = set()
        for library in libraries:
            if "simulator" in library.get("LibraryIdentifier", ""):
                archs.update(library.get("SupportedArchitectures", []))
        if "x86_64" not in archs:
            problems.append("%s: simulator slice has no x86_64 (the simulator tests need it)" % path)

for path in re.findall(r"^\s*- path:\s*(\S+)", project, re.M):
    if not os.path.exists(os.path.join(repo, path)):
        problems.append("project.yml: path %s does not exist" % path)

# `embed: true` follows the framework line it belongs to.
blocks = re.findall(r"- framework:\s*(\S+)\n((?:\s+\w+:.*\n)+)", project)
for path, options in blocks:
    if re.search(r"embed:\s*true", options):
        embedded.append(os.path.basename(path).replace(".xcframework", ""))
embedded.sort()

# --- DiagnosticsReport.swift ---------------------------------------------------------------

report = read("Sources/DiagnosticsReport.swift")
match = re.search(r"let expected\s*=\s*\[([^\]]*)\]", report)
if not match:
    problems.append("DiagnosticsReport.swift: `let expected = [...]` not found")
else:
    expected = sorted(re.findall(r'"([^"]+)"', match.group(1)))
    if expected != sorted(embedded):
        problems.append("DiagnosticsReport.swift expected %s, project.yml embeds %s" % (expected, sorted(embedded)))

# --- command plists ------------------------------------------------------------------------

frameworks_dir_names = {os.path.basename(path).replace(".xcframework", "") for path in frameworks if os.path.isdir(os.path.join(repo, path))}
for name in ("Resources/commandDictionary.plist", "Resources/extraCommandsDictionary.plist"):
    with open(os.path.join(repo, name), "rb") as handle:
        try:
            table = plistlib.load(handle)
        except Exception as error:  # noqa: BLE001 - any parse failure is the finding
            problems.append("%s: %s" % (name, error))
            continue
    for command, value in sorted(table.items()):
        binary = value[0] if isinstance(value, list) and value else (value.get("bin") if isinstance(value, dict) else None)
        if binary is None or not isinstance(binary, str):
            problems.append("%s: %s has no binary" % (name, command))
            continue
        if binary in ("SELF", "MAIN"):
            continue
        framework = binary.split("/")[0].replace(".framework", "")
        if framework not in frameworks_dir_names:
            continue  # listed but not vendored: the shell reports it as not available
        slice_path = os.path.join(repo, "Vendor", framework + ".xcframework", "ios-arm64", binary)
        if not os.path.isfile(slice_path):
            problems.append("%s: %s names %s, which is not in the vendored %s.xcframework" % (name, command, binary, framework))

print("\n".join(problems) if problems else "static checks: %d frameworks, %d embedded, plists readable: OK" % (len(frameworks), len(embedded)))
sys.exit(1 if problems else 0)
