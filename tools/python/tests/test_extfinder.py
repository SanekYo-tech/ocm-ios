"""Tests of _ocm_extfinder and repack_wheel, run inside the python:3.13 container.

tools/python/test.ps1 starts them:

    docker run --rm -e OCM_TEST_ROOT=/tmp/ocm-tests -v tools/python:/tp:ro python:3.13 \
        python -m unittest discover -s /tp/tests -v

The tests build a mock of the app bundle under $OCM_TEST_ROOT (or a temp folder): a
Python home with a copy of the container's stdlib, the finder in its site-packages, the
frameworks in Frameworks/ and the manifest next to lib/. A real native module of the
container's stdlib (_ssl, _json) is moved into a framework by repack_wheel.py; a small
package with its own compiled extension covers the package-relative case. The mock
should live on the container's own filesystem (tmpfs), not on a bind mount from Windows,
where a freshly written zip is not always whole when it is read back at once.
"""

import glob
import json
import os
import plistlib
import shutil
import subprocess
import sys
import sysconfig
import tempfile
import time
import unittest
import zlib
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
TOOLS = os.path.dirname(HERE)
STDLIB_SRC = sysconfig.get_paths()["stdlib"]
DYNOLOAD_SRC = os.path.join(STDLIB_SRC, "lib-dynload")
WORK = os.environ.get("OCM_TEST_ROOT") or tempfile.mkdtemp(prefix="ocm-pyext-")
TAG = sysconfig.get_config_var("EXT_SUFFIX")          # .cpython-313-x86_64-linux-gnu.so
MOVED = ["_ssl", "_json"]                              # stdlib modules that move into frameworks
HOME_REL = os.path.join("Resources", "python")


def sh(*args, **kwargs):
    kwargs.setdefault("capture_output", True)
    kwargs.setdefault("text", True)
    kwargs.setdefault("timeout", 600)
    return subprocess.run(args, **kwargs)


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        handle.write(text)


def build_stage(name="stage"):
    """An 'installed' tree: a top-level native module, a package with its own one, a
    namespace package, and the metadata of a distribution."""
    stage = os.path.join(WORK, name)
    shutil.rmtree(stage, ignore_errors=True)
    os.makedirs(stage)
    for name in MOVED:
        source = glob.glob(os.path.join(DYNOLOAD_SRC, name + TAG))[0]
        shutil.copy2(source, os.path.join(stage, os.path.basename(source)))

    write(os.path.join(stage, "somepkg", "__init__.py"), "VALUE = 7\n")
    write(os.path.join(stage, "somepkg", "_ext.c"), """\
#include <Python.h>
static PyObject *add(PyObject *self, PyObject *args) {
    long a, b;
    if (!PyArg_ParseTuple(args, "ll", &a, &b)) return NULL;
    return PyLong_FromLong(a + b);
}
static PyMethodDef methods[] = {{"add", add, METH_VARARGS, "add two integers"}, {NULL, NULL, 0, NULL}};
static struct PyModuleDef module = {PyModuleDef_HEAD_INIT, "_ext", NULL, -1, methods, NULL, NULL, NULL, NULL};
PyMODINIT_FUNC PyInit__ext(void) { return PyModule_Create(&module); }
""")
    include = sysconfig.get_paths()["include"]
    ext = os.path.join(stage, "somepkg", "_ext" + TAG)
    result = sh(sysconfig.get_config_var("CC"), "-shared", "-fPIC", "-I" + include, "-o", ext,
                os.path.join(stage, "somepkg", "_ext.c"))
    if result.returncode != 0:
        raise RuntimeError("the test extension did not compile:\n" + result.stderr)
    # A namespace package (no __init__.py anywhere): the name is derived from the path.
    os.makedirs(os.path.join(stage, "nested", "nspkg"))
    shutil.copy2(glob.glob(os.path.join(DYNOLOAD_SRC, "_json" + TAG))[0],
                 os.path.join(stage, "nested", "nspkg", "_json" + TAG))
    os.makedirs(os.path.join(stage, "somepkg-1.0.dist-info"))
    write(os.path.join(stage, "somepkg-1.0.dist-info", "METADATA"),
          "Metadata-Version: 2.1\nName: somepkg\nVersion: 1.0\nLicense-Expression: MIT\n\n")
    write(os.path.join(stage, "somepkg-1.0.dist-info", "RECORD"),
          f"somepkg/__init__.py,,\nsomepkg/_ext{TAG},,\n")
    return stage


def repack(stage, out, *extra, root="../..", wheels=None):
    args = [sys.executable, os.path.join(TOOLS, "repack_wheel.py"), stage, "--out", out, "--root", root]
    if wheels:
        args += ["--wheels", wheels]
    args += list(extra)
    result = sh(*args)
    if result.returncode != 0:
        raise RuntimeError("repack_wheel.py failed:\n" + result.stderr + result.stdout)
    return result


def build_app(name, zipped=False, finder=True, install_finder=True):
    """A mock of the app: <work>/<name>/Mock.app with the python home of the container."""
    app = os.path.join(WORK, name, "Mock.app")
    home = os.path.join(app, *HOME_REL.split(os.sep))
    shutil.rmtree(os.path.join(WORK, name), ignore_errors=True)
    lib = os.path.join(home, "lib", "python3.13")
    ignore = shutil.ignore_patterns("__pycache__", "site-packages")
    if zipped:
        os.makedirs(os.path.join(home, "lib"))
        with zipfile.ZipFile(os.path.join(home, "lib", "python313.zip"), "w", zipfile.ZIP_DEFLATED) as archive:
            for folder, dirs, files in os.walk(STDLIB_SRC):
                dirs[:] = [d for d in dirs if d != "__pycache__" and d != "lib-dynload" and d != "site-packages"]
                for filename in files:
                    full = os.path.join(folder, filename)
                    archive.write(full, os.path.relpath(full, STDLIB_SRC))
        with zipfile.ZipFile(os.path.join(home, "lib", "python313.zip")) as archive:
            if archive.testzip() is not None:
                raise RuntimeError("the zipped stdlib is corrupt where it was written")
        os.makedirs(lib)
    else:
        shutil.copytree(STDLIB_SRC, lib, ignore=ignore)
        for module in MOVED:
            for path in glob.glob(os.path.join(lib, "lib-dynload", module + ".*so")):
                os.remove(path)
    # The stdlib keeps its binary modules except the ones that moved into frameworks.
    # (On iOS the static build has no lib-dynload at all; here zlib is still needed
    # by zipimport and by everything else.)
    os.makedirs(os.path.join(lib, "lib-dynload"), exist_ok=True)
    for source in glob.glob(os.path.join(DYNOLOAD_SRC, "*.so")):
        if not any(os.path.basename(source).startswith(module + ".") for module in MOVED) \
                and not os.path.exists(os.path.join(lib, "lib-dynload", os.path.basename(source))):
            shutil.copy2(source, os.path.join(lib, "lib-dynload", os.path.basename(source)))
    os.makedirs(os.path.join(lib, "site-packages"))
    if finder:
        site = os.path.join(lib, "site-packages")
        shutil.copy2(os.path.join(TOOLS, "_ocm_extfinder.py"), os.path.join(site, "_ocm_extfinder.py"))
        if install_finder:
            write(os.path.join(site, "_ocm_extfinder.pth"), "import _ocm_extfinder\n")
    return app, home


def read_json(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def run_python(home, code, env_extra=None, mode="-c"):
    env = {"PYTHONHOME": home, "PYTHONNOUSERSITE": "1", "HOME": "/nonexistent",
           "PATH": os.environ.get("PATH", ""), "LANG": "C.UTF-8"}
    if env_extra:
        env.update(env_extra)
    return sh(sys.executable, mode, code, env=env)


def imports(code):
    """'import x' statements wrapped so that one failure does not hide the others."""
    blocks = ["import importlib, json, sys", "results = {}"]
    for name in code:
        blocks.append(f"try:\n    importlib.import_module({name!r}); results[{name!r}] = 'ok'\n"
                      f"except BaseException as e:\n    results[{name!r}] = type(e).__name__ + ': ' + str(e)")
    blocks.append("print(json.dumps(results))")
    return "\n".join(blocks) + "\n"


class Sandbox:
    """Built once for the whole run: the stage tree, the wheelhouse, and two apps."""
    def __init__(self):
        os.makedirs(WORK, exist_ok=True)
        self.stage = build_stage()
        self.wheelhouse = os.path.join(WORK, "wheelhouse")
        shutil.rmtree(self.wheelhouse, ignore_errors=True)
        repack(self.stage, self.wheelhouse, wheels="Resources/python/wheelhouse")
        self.manifest = read_json(os.path.join(self.wheelhouse, "PyExtManifest.json"))
        self.apps = {}

    def app(self, key, zipped=False, install_finder=True):
        if key not in self.apps:
            app, home = build_app(key, zipped=zipped, install_finder=install_finder)
            # What the app build does with a wheelhouse: the frameworks go next to the
            # executable, the package trees into the bundle's site-packages, the manifest
            # next to lib/, the lean wheels into the folder pip is pointed at.
            shutil.copytree(os.path.join(self.wheelhouse, "Frameworks"), os.path.join(app, "Frameworks"))
            shutil.copytree(self.stage, os.path.join(home, "lib", "python3.13", "site-packages"), dirs_exist_ok=True)
            os.makedirs(os.path.join(home, "wheelhouse"))
            write(os.path.join(home, "wheelhouse", "demo-1.0-py3-none-any.whl"), "not a wheel, only a marker\n")
            shutil.copy2(os.path.join(self.wheelhouse, "PyExtManifest.json"), os.path.join(home, "PyExtManifest.json"))
            self.apps[key] = (app, home)
        return self.apps[key]


SANDBOX = None


def setUpModule():
    global SANDBOX
    if not glob.glob(os.path.join(DYNOLOAD_SRC, "_ssl" + TAG)):
        raise unittest.SkipTest("this interpreter has no binary _ssl module to move")
    SANDBOX = Sandbox()


class RepackTests(unittest.TestCase):
    def test_framework_layout(self):
        modules = SANDBOX.manifest["modules"]
        self.assertEqual(sorted(modules), sorted(["_ssl", "_json", "somepkg._ext", "nested.nspkg._json"]))
        out = SANDBOX.wheelhouse
        for fullname, relative in modules.items():
            name = os.path.basename(os.path.dirname(relative))
            self.assertTrue(name.startswith("PyExt_") and name.endswith(".framework"), name)
            self.assertRegex(name, r"^PyExt_[0-9a-f]{12}\.framework$")
            binary = os.path.join(out, relative)
            self.assertTrue(os.path.isfile(binary), binary)
            with open(os.path.join(out, os.path.dirname(relative), "Info.plist"), "rb") as handle:
                info = plistlib.load(handle)
            self.assertEqual(info["CFBundleExecutable"], name[:-len(".framework")])
            self.assertEqual(info["CFBundlePackageType"], "FMWK")
            self.assertEqual(info["CFBundleName"], name[:-len(".framework")])
            self.assertEqual(info["MinimumOSVersion"], "13.0")
            self.assertEqual(info["OCMPythonModule"], fullname)
            self.assertIn("CFBundleIdentifier", info)
            self.assertIn("CFBundleShortVersionString", info)
            self.assertIn("CFBundleVersion", info)
            with open(binary + ".origin", encoding="utf-8") as handle:
                origin = handle.read().strip()
            expected = {"_ssl": f"_ssl{TAG}", "somepkg._ext": f"somepkg/_ext{TAG}"}.get(fullname)
            if expected:
                self.assertEqual(origin, expected)

    def test_binaries_left_the_package_tree(self):
        remaining = [p for p in glob.glob(os.path.join(SANDBOX.stage, "**", "*.so"), recursive=True)]
        self.assertEqual(remaining, [], "the .so files must be moved out of the package tree")
        self.assertTrue(os.path.isdir(os.path.join(SANDBOX.stage, "somepkg")))
        self.assertTrue(os.path.exists(os.path.join(SANDBOX.stage, "somepkg", "__init__.py")))

    def test_manifest_and_third_party(self):
        manifest = SANDBOX.manifest
        self.assertEqual(manifest["format"], 1)
        self.assertEqual(manifest["python"], "3.13")
        self.assertEqual(manifest["root"], "../..")
        self.assertEqual(manifest["wheels"], "Resources/python/wheelhouse")
        self.assertIn("somepkg", manifest["packages"])
        self.assertEqual(manifest["packages"]["somepkg"]["version"], "1.0")
        self.assertEqual(manifest["packages"]["somepkg"]["license"], "MIT")
        self.assertEqual(manifest["packages"]["somepkg"]["modules"], ["somepkg._ext"])
        with open(os.path.join(SANDBOX.wheelhouse, "THIRD_PARTY.md"), encoding="utf-8") as handle:
            text = handle.read()
        self.assertIn("| somepkg | 1.0 | MIT | `somepkg._ext` |", text)

    def test_refuses_to_overwrite_without_append(self):
        result = sh(sys.executable, os.path.join(TOOLS, "repack_wheel.py"), SANDBOX.stage,
                    "--out", SANDBOX.wheelhouse)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--append", result.stderr)

    def test_append_is_idempotent(self):
        before = read_json(os.path.join(SANDBOX.wheelhouse, "PyExtManifest.json"))
        shutil.copytree(SANDBOX.wheelhouse, os.path.join(WORK, "wheelhouse-copy"))
        copy = os.path.join(WORK, "wheelhouse-copy")
        # A second tree with the same modules: the frameworks exist, the files just go.
        again = build_stage("stage-again")
        repack(again, copy, "--append", wheels="Resources/python/wheelhouse")
        after = read_json(os.path.join(copy, "PyExtManifest.json"))
        self.assertEqual(before["modules"], after["modules"])
        self.assertEqual([], glob.glob(os.path.join(again, "**", "*.so"), recursive=True))
        self.assertEqual(before["packages"]["somepkg"], after["packages"]["somepkg"])
        self.assertEqual(sorted(before["packages"]), sorted(after["packages"]))

    def test_expect_macho_refuses_elf(self):
        out = os.path.join(WORK, "wheelhouse-macho")
        shutil.rmtree(out, ignore_errors=True)
        result = sh(sys.executable, os.path.join(TOOLS, "repack_wheel.py"), build_stage("stage-elf"), "--out", out,
                    "--expect-macho")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not a Mach-O", result.stderr + result.stdout)

    def test_lean_wheel_drops_binaries_and_fixes_record(self):
        dist = os.path.join(WORK, "lean", "demo-2.0.dist-info")
        pkg = os.path.join(WORK, "lean", "demo")
        write(os.path.join(pkg, "__init__.py"), "")
        write(os.path.join(pkg, "pure.py"), "")
        shutil.copy2(glob.glob(os.path.join(DYNOLOAD_SRC, "_md5" + TAG))[0], os.path.join(pkg, "_md5" + TAG))
        write(os.path.join(dist, "METADATA"), "Metadata-Version: 2.1\nName: demo\nVersion: 2.0\n")
        write(os.path.join(dist, "RECORD"),
              f"demo/__init__.py,,\ndemo/pure.py,,\ndemo/_md5{TAG},,\ndemo-2.0.dist-info/METADATA,,\n"
              f"demo-2.0.dist-info/RECORD,,\n")
        wheel = os.path.join(WORK, "lean", "demo-2.0-cp313-cp313-ios_13_0_arm64_iphoneos.whl")
        root = os.path.join(WORK, "lean")
        with zipfile.ZipFile(wheel, "w") as archive:
            for rel in ["demo/__init__.py", "demo/pure.py", "demo/_md5" + TAG, "demo-2.0.dist-info/METADATA",
                        "demo-2.0.dist-info/RECORD"]:
                archive.write(os.path.join(root, rel), rel)
        out = os.path.join(WORK, "lean-out")
        shutil.rmtree(out, ignore_errors=True)
        result = sh(sys.executable, os.path.join(TOOLS, "repack_wheel.py"), "lean", "--out", out, wheel)
        self.assertEqual(result.returncode, 0, result.stderr)
        with zipfile.ZipFile(os.path.join(out, os.path.basename(wheel))) as archive:
            names = archive.namelist()
            self.assertNotIn("demo/_md5" + TAG, names)
            self.assertIn("demo/pure.py", names)
            record = archive.read("demo-2.0.dist-info/RECORD").decode()
        self.assertNotIn("_md5", record)
        self.assertIn("demo/pure.py", record)
        self.assertIn("demo-2.0.dist-info/RECORD", record)


class FinderTests(unittest.TestCase):
    def test_import_works_through_the_framework(self):
        _, home = SANDBOX.app("dir")
        result = run_python(home, """\
import json, ssl, sys
import _ocm_extfinder
finder = [f for f in sys.meta_path if isinstance(f, _ocm_extfinder.ExtFinder)][0]
print(json.dumps({
    "ssl": ssl.OPENSSL_VERSION,
    "origin": sys.modules["_ssl"].__spec__.origin,
    "file": sys.modules["_ssl"].__file__,
    "loader": type(sys.modules["_ssl"].__spec__.loader).__name__,
    "in_frameworks": "/Frameworks/PyExt_" in sys.modules["_ssl"].__spec__.origin,
    "modules": sorted(finder.modules()),
    "pip_find_links": __import__("os").environ.get("PIP_FIND_LINKS", ""),
}))
""")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertTrue(data["ssl"].startswith("OpenSSL 3"), data)
        self.assertTrue(data["in_frameworks"], data)
        self.assertRegex(data["origin"], r"/Frameworks/PyExt_[0-9a-f]{12}\.framework/PyExt_[0-9a-f]{12}$")
        self.assertEqual(data["file"], data["origin"])
        self.assertEqual(data["loader"], "ExtensionFileLoader")
        self.assertEqual(data["modules"], ["_json", "_ssl", "nested.nspkg._json", "somepkg._ext"])
        self.assertEqual(data["pip_find_links"], os.path.join(home, "wheelhouse"))

    def test_import_fails_without_the_finder(self):
        _, home = SANDBOX.app("dir-no-finder", install_finder=False)
        result = run_python(home, imports(["_ssl"]))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(result.stdout)["_ssl"].startswith("ModuleNotFoundError"), result.stdout)
        # And with the finder switched off by the environment variable.
        _, home = SANDBOX.app("dir")
        result = run_python(home, imports(["_ssl", "ssl"]),
                            {"OCM_PYEXT_OFF": "1"})
        results = json.loads(result.stdout)
        self.assertTrue(results["_ssl"].startswith("ModuleNotFoundError"), result.stdout)
        self.assertTrue(results["ssl"].startswith("ModuleNotFoundError"), result.stdout)

    def test_missing_framework_is_a_clear_import_error(self):
        app, home = SANDBOX.app("dir-missing")
        manifest = read_json(os.path.join(home, "PyExtManifest.json"))
        for binary in glob.glob(os.path.join(app, "Frameworks", "*", "PyExt_*")):
            os.remove(binary)
        result = run_python(home, imports(["_ssl", "somepkg._ext"]))
        results = json.loads(result.stdout)
        self.assertIn("ImportError: the framework of the binary module '_ssl' is missing", results["_ssl"])
        self.assertIn(manifest["modules"]["_ssl"], results["_ssl"])
        self.assertIn("PyExtManifest.json", results["_ssl"])
        self.assertIn("the framework of the binary module 'somepkg._ext' is missing", results["somepkg._ext"])

    def test_names_outside_the_manifest_behave_as_before(self):
        _, home = SANDBOX.app("dir")
        result = run_python(home, imports(["json", "email.parser", "http.client", "sqlite3", "no_such_module_xyz",
                                           "collections.abc", "somepkg", "urllib.parse", "xml.etree.ElementTree"]))
        results = json.loads(result.stdout)
        for name in ["json", "email.parser", "http.client", "sqlite3", "collections.abc", "somepkg",
                     "urllib.parse", "xml.etree.ElementTree"]:
            self.assertEqual(results[name], "ok", (name, results[name]))
        self.assertTrue(results["no_such_module_xyz"].startswith("ModuleNotFoundError"), results)
        # A module the stdlib still ships in lib-dynload loads through the normal path.
        result = run_python(home, imports(["zlib", "math", "_ctypes"]))
        self.assertEqual(json.loads(result.stdout), {"zlib": "ok", "math": "ok", "_ctypes": "ok"})

    def test_package_relative_module(self):
        _, home = SANDBOX.app("dir")
        result = run_python(home, """\
import json, sys
import somepkg, somepkg._ext
from somepkg import _ext
import nested.nspkg._json as leaf
print(json.dumps({"value": somepkg.VALUE, "sum": somepkg._ext.add(2, 3), "same": _ext is somepkg._ext,
                  "package": somepkg._ext.__package__, "name": somepkg._ext.__name__,
                  "file": somepkg._ext.__file__.split("/")[-1],
                  "encoded": leaf.encode_basestring_ascii("é")}))
""")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["value"], 7)
        self.assertEqual(data["sum"], 5)
        self.assertTrue(data["same"])
        self.assertEqual(data["package"], "somepkg")
        self.assertEqual(data["name"], "somepkg._ext")
        self.assertTrue(data["file"].startswith("PyExt_"), data)
        self.assertEqual(data["encoded"], '"\\u00e9"')

    def test_reload(self):
        _, home = SANDBOX.app("dir")
        result = run_python(home, """\
import importlib, json, sys
import _ssl, somepkg._ext
before = (id(_ssl), id(somepkg._ext))
first = importlib.reload(_ssl)
second = importlib.reload(somepkg._ext)
importlib.reload(somepkg)
third = importlib.reload(somepkg._ext)
print(json.dumps({"same": [first is _ssl, second is somepkg._ext, third is somepkg._ext],
                  "ids": [id(_ssl), id(somepkg._ext)] == list(before),
                  "sum": somepkg._ext.add(20, 22), "loader": type(_ssl.__spec__.loader).__name__,
                  "find_spec": importlib.util.find_spec("_ssl").origin == _ssl.__spec__.origin}))
""")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["same"], [True, True, True])
        self.assertTrue(data["ids"])
        self.assertEqual(data["sum"], 42)
        self.assertEqual(data["loader"], "ExtensionFileLoader")
        self.assertTrue(data["find_spec"])

    def test_zip_stdlib(self):
        _, home = SANDBOX.app("zip", zipped=True)
        result = run_python(home, """\
import json, sys, ssl
print(json.dumps({"zip_on_path": [p for p in sys.path if p.endswith(".zip")],
                  "frozen": sys.modules["importlib._bootstrap"].__spec__.origin == "frozen",
                  "ssl": ssl.OPENSSL_VERSION,
                  "origin": sys.modules["_ssl"].__spec__.origin.split("/")[-1]}))
""")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(len(data["zip_on_path"]), 1)
        self.assertTrue(data["frozen"])
        self.assertTrue(data["ssl"].startswith("OpenSSL 3"))
        self.assertTrue(data["origin"].startswith("PyExt_"))

    def test_manifest_discovery(self):
        app, home = SANDBOX.app("dir")
        code = "import _ocm_extfinder, sys; f = sys.meta_path[2]; print(f.manifest, f.root)"
        found = run_python(home, code)
        self.assertEqual(found.returncode, 0, found.stderr)
        manifest, root = found.stdout.strip().rsplit(" ", 1)
        self.assertEqual(os.path.normpath(manifest), os.path.join(home, "PyExtManifest.json"))
        self.assertEqual(os.path.normpath(root), app)
        # A copy of the manifest somewhere else, named through the environment.
        other = os.path.join(WORK, "elsewhere")
        os.makedirs(os.path.join(other, "Frameworks"), exist_ok=True)
        for framework in os.listdir(os.path.join(app, "Frameworks")):
            os.symlink(os.path.join(app, "Frameworks", framework), os.path.join(other, "Frameworks", framework))
        write(os.path.join(other, "other.json"), json.dumps({**SANDBOX.manifest, "root": "."}))
        for env in ({"OCM_PYEXT_MANIFEST": os.path.join(other, "other.json")},
                    {"OCM_PYEXT_ROOT": os.path.join(WORK, "root-holder")}):
            if "OCM_PYEXT_ROOT" in env:
                os.makedirs(env["OCM_PYEXT_ROOT"], exist_ok=True)
                write(os.path.join(env["OCM_PYEXT_ROOT"], "PyExtManifest.json"),
                      json.dumps({**SANDBOX.manifest, "root": os.path.join("..", "elsewhere")}))
            result = run_python(home, "import _ssl, sys; print(sys.modules['_ssl'].__spec__.origin)", env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn(os.path.join("elsewhere", "Frameworks"), result.stdout)

    def test_bad_manifest_does_not_stop_the_interpreter(self):
        app, home = SANDBOX.app("dir-bad")
        write(os.path.join(home, "PyExtManifest.json"), "{ not json")
        result = run_python(home, "import json; print(json.dumps({'ok': 1}))")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), '{"ok": 1}')
        self.assertIn("_ocm_extfinder:", result.stderr)
        write(os.path.join(home, "PyExtManifest.json"), json.dumps({"format": 99, "modules": {}}))
        result = run_python(home, "import json; print('alive')")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "alive")
        self.assertIn("manifest format 99", result.stderr)
        write(os.path.join(home, "PyExtManifest.json"), json.dumps({"format": 1, "modules": {"x": "/abs/x"}}))
        result = run_python(home, "import json; print('alive')")
        self.assertEqual(result.returncode, 0)
        self.assertIn("relative to the bundle root", result.stderr)

    def test_install_is_idempotent_and_ordered(self):
        _, home = SANDBOX.app("dir")
        result = run_python(home, """\
import importlib.machinery, json, sys
import _ocm_extfinder
finders = [f for f in sys.meta_path if isinstance(f, _ocm_extfinder.ExtFinder)]
again = _ocm_extfinder.install()
order = [getattr(f, "__name__", type(f).__name__) for f in sys.meta_path]
print(json.dumps({"count": len(finders), "again": again is finders[0], "order": order}))
""")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["count"], 1)
        self.assertTrue(data["again"])
        self.assertEqual(data["order"][:3], ["BuiltinImporter", "FrozenImporter", "ExtFinder"])
        self.assertIn("PathFinder", data["order"])

    def test_explained_loader(self):
        _, home = SANDBOX.app("dir")
        result = run_python(home, """\
import importlib.machinery, json, os, sys
import _ocm_extfinder as m
base = m._ExplainedLoader.__mro__[1]
real = base.create_module

def failing(message):
    def raise_message(self, spec):
        raise ImportError(message)
    base.create_module = raise_message
    try:
        loader = m._ExplainedLoader("pkg._mod", "/x/y.so")
        spec = importlib.machinery.ModuleSpec("pkg._mod", loader, origin="/x/y.so")
        loader.create_module(spec)
        return None
    except ImportError as e:
        return str(e), e.name, e.path
    finally:
        base.create_module = real

signed = failing("dlopen(/x/y.so, 0x0002): tried: '/x/y.so' (code signature in '/x/y.so' not valid for use in process: mapped file has no cdhash, completely unsigned)")
other = failing("dlopen(/x/y.so, 0x0002): symbol 'PyInit__mod' not found")
# A real failure through a wrapped loader of the path finder: a file that is not a module.
site = os.path.join(os.environ["PYTHONHOME"], "lib", "python3.13", "site-packages")
with open(os.path.join(site, "broken" + sysconfig_tag), "wb") as f:
    f.write(b"this is not an extension module")
try:
    import broken
    real_failure = "imported?!"
except ImportError as e:
    real_failure = str(e)
print(json.dumps({"hint_in_signed": m._HINT in signed[0] and "code signature" in signed[0],
                  "signed_meta": [signed[1], signed[2]],
                  "other_unchanged": other == ("dlopen(/x/y.so, 0x0002): symbol 'PyInit__mod' not found", None, None),
                  "real_has_no_hint": m._HINT not in real_failure and "broken" in real_failure}))
""".replace("sysconfig_tag", repr(TAG)))
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertTrue(data["hint_in_signed"], result.stdout)
        self.assertEqual(data["signed_meta"], ["pkg._mod", "/x/y.so"])
        self.assertTrue(data["other_unchanged"], result.stdout)
        self.assertTrue(data["real_has_no_hint"], result.stdout)
        os.remove(os.path.join(home, "lib", "python3.13", "site-packages", "broken" + TAG))

    def test_wrapped_loader_leaves_working_modules_alone(self):
        # Modules that are first imported after start-up come through the wrapped loader;
        # the ones start-up itself loads (zlib on some builds) keep their own. Either
        # way they must work.
        _, home = SANDBOX.app("dir")
        result = run_python(home, """\
import json, sys, zlib, math, _ctypes, _sqlite3, _decimal
names = ("zlib", "math", "_ctypes", "_sqlite3", "_decimal")
out = {name: type(sys.modules[name].__spec__.loader).__name__ for name in names}
print(json.dumps({"loaders": out, "crc": zlib.crc32(b"data"), "sqrt": math.sqrt(16),
                  "sum": _sqlite3.connect(":memory:").execute("select 1 + 1").fetchone()[0],
                  "ten": str(_decimal.Decimal("2") * 5)}))
""")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        for name in ("_ctypes", "_sqlite3", "_decimal"):
            self.assertEqual(data["loaders"].get(name), "_ExplainedLoader", data["loaders"])
        self.assertEqual(data["crc"], zlib.crc32(b"data"))
        self.assertEqual(data["sqrt"], 4.0)
        self.assertEqual(data["sum"], 2)
        self.assertEqual(data["ten"], "10")

    def test_import_time_of_unrelated_modules_is_unchanged(self):
        _, home = SANDBOX.app("dir")
        # 200 pure modules of the stdlib that are not imported at start-up: every
        # top-level one, then the submodules of the bigger packages.
        names = sorted(os.path.basename(p)[:-3] for p in glob.glob(os.path.join(STDLIB_SRC, "*.py"))
                       if not os.path.exists(os.path.join(DYNOLOAD_SRC, os.path.basename(p)[:-3] + TAG)))
        names = [n for n in names if n not in ("this", "antigravity", "idlelib", "turtle", "turtledemo")]
        for package in ("email", "json", "logging", "collections", "importlib", "http", "xml", "urllib",
                        "asyncio", "unittest", "ctypes", "multiprocessing", "concurrent", "wsgiref", "sqlite3"):
            for path in sorted(glob.glob(os.path.join(STDLIB_SRC, package, "*.py"))):
                leaf = os.path.basename(path)[:-3]
                if leaf != "__init__" and not os.path.exists(os.path.join(DYNOLOAD_SRC, leaf + TAG)):
                    names.append(f"{package}.{leaf}")
        names = names[:200]
        self.assertEqual(len(names), 200)
        code = "import importlib, time\nstart = time.perf_counter()\n" + "".join(
            f"try:\n    importlib.import_module({name!r})\nexcept BaseException:\n    pass\n" for name in names
        ) + "print(time.perf_counter() - start)\n"
        timings = {}
        for label, env in (("finder_on", {}), ("finder_off", {"OCM_PYEXT_OFF": "1"})):
            samples = [float(run_python(home, code, env).stdout) for _ in range(4)]
            timings[label] = min(samples)
        print(f"\n200 unrelated imports: finder on {timings['finder_on'] * 1000:.0f} ms, "
              f"off {timings['finder_off'] * 1000:.0f} ms", file=sys.stderr)
        self.assertLess(timings["finder_on"], timings["finder_off"] * 1.25 + 0.05,
                        f"the finder costs more than it should: {timings}")

    def test_startup_cost(self):
        _, home = SANDBOX.app("dir")
        code = "pass"
        timings = {}
        for label, env in (("finder_on", {}), ("finder_off", {"OCM_PYEXT_OFF": "1"})):
            samples = []
            for _ in range(6):
                start = time.perf_counter()
                run_python(home, code, env)
                samples.append(time.perf_counter() - start)
            timings[label] = min(samples)
        print(f"\ninterpreter start-up: finder on {timings['finder_on'] * 1000:.0f} ms, "
              f"off {timings['finder_off'] * 1000:.0f} ms", file=sys.stderr)
        self.assertLess(timings["finder_on"], timings["finder_off"] * 1.25 + 0.10, f"{timings}")


if __name__ == "__main__":
    unittest.main()
