"""Import binary extension modules from framework bundles.

iOS loads only Mach-O code that was signed with the app. A ``.so`` that pip puts
into site-packages keeps whatever signature it had, so on a device ``import`` of a
native module installed at run time dies with "code signature invalid". The app
therefore ships every native module as a framework of its own in ``Frameworks/``
(``PyExt_<hash>.framework``), where the sideloader signs it with everything else,
and this finder tells ``import`` where those frameworks are.

``_ocm_extfinder.pth`` in site-packages imports this module at interpreter start,
which installs one finder in front of the path finder. The finder reads a manifest
written by ``tools/python/repack_wheel.py``:

    {
      "format": 1,
      "root": "../..",
      "modules": {
        "numpy._core._multiarray_umath":
          "Frameworks/PyExt_0f1e2d3c4b5a.framework/PyExt_0f1e2d3c4b5a"
      },
      "wheels": "Resources/python/wheelhouse"
    }

``root`` is the app bundle, relative to the manifest's own folder; the module paths
are relative to it. The manifest is found through $OCM_PYEXT_MANIFEST (the file) or
$OCM_PYEXT_ROOT (a folder that contains PyExtManifest.json); without either,
``PyExtManifest.json`` next to the Python home is used, which is
``Resources/python/PyExtManifest.json`` in the app, two levels below the bundle.

What the finder promises:

* a name listed in the manifest resolves to the framework binary through an
  ExtensionFileLoader: one dict lookup per import, and a stat only when the module
  is about to be loaded;
* every other name goes to the normal machinery untouched;
* a listed name whose framework is missing raises ImportError that names the path.

The path finder's own extension loaders are wrapped on their way out, so a native
module that iOS refuses to dlopen fails with one sentence of explanation in place
of dyld's wording. Set $OCM_PYEXT_OFF=1 to start without any of this.
"""

import importlib.abc
import importlib.machinery
import importlib.util
import json
import os
import sys

MANIFEST_NAME = "PyExtManifest.json"
FORMAT = 1

# dyld's wording for a signature the process is not allowed to load. Anything else
# (a missing symbol, a truncated file) is passed on as it is.
_SIGNATURE_FAILURES = (
    "code signature",
    "signature invalid",
    "completely unsigned",
    "library validation",
    "disallowed by system policy",
    "not valid for use in process",
)

_HINT = (
    "A binary module only loads on this device when it was signed with the app, "
    "which means it has to ship inside the app as a framework in Frameworks/. "
    "pip cannot produce such a signature at run time. Use a package from the "
    "bundled wheelhouse; if the package is missing there, it has to be added to "
    "the wheelhouse build (tools/python/README.md)."
)


def _looks_like_signature_failure(error):
    text = str(error).lower()
    return any(marker in text for marker in _SIGNATURE_FAILURES)


class _ExplainedLoader(importlib.machinery.ExtensionFileLoader):
    """An extension loader that explains the one failure a user can act on."""

    __slots__ = ()

    def create_module(self, spec):
        try:
            return super().create_module(spec)
        except ImportError as error:
            if not _looks_like_signature_failure(error):
                raise
            raise ImportError(f"{error}\n\n{_HINT}", name=spec.name, path=spec.origin) from error


class ExtFinder(importlib.abc.MetaPathFinder):
    """Serves the modules of the manifest from their frameworks; passes the rest on."""

    def __init__(self):
        self._modules = {}
        self._manifest = None
        self._root = None
        self._wheels = None

    def load(self, manifest_path):
        """Reads the manifest. Paths stay unresolved until first use, so a bundle that
        moves (iOS gives every install a new container path) still works."""
        with open(manifest_path, encoding="utf-8") as handle:
            data = json.load(handle)
        if data.get("format") != FORMAT:
            raise ValueError(f"{manifest_path}: manifest format {data.get('format')!r}, expected {FORMAT}")
        modules = data.get("modules") or {}
        bad = [name for name, path in modules.items() if not isinstance(path, str) or os.path.isabs(path)]
        if bad:
            raise ValueError(f"{manifest_path}: module paths must be relative to the bundle root: {bad[0]!r}")
        manifest_dir = os.path.dirname(os.path.abspath(manifest_path))
        root = os.path.normpath(os.path.join(manifest_dir, data.get("root") or ".."))
        self._modules = {name: os.path.join(root, path) for name, path in modules.items()}
        self._root = root
        self._manifest = os.path.abspath(manifest_path)
        self._wheels = data.get("wheels")

    @property
    def manifest(self):
        return self._manifest

    @property
    def root(self):
        return self._root

    def modules(self):
        """A copy of the table: full module name to framework binary."""
        return dict(self._modules)

    def wheels(self):
        """The folder of prebuilt wheels the manifest names, if it exists."""
        if self._root and self._wheels:
            folder = os.path.join(self._root, self._wheels)
            if os.path.isdir(folder):
                return folder
        return None

    def find_spec(self, fullname, path=None, target=None):
        binary = self._modules.get(fullname)
        if binary is not None:
            if not os.path.isfile(binary):
                raise ImportError(
                    f"the framework of the binary module {fullname!r} is missing: {binary} "
                    f"(listed in {self._manifest})",
                    name=fullname, path=binary)
            loader = importlib.machinery.ExtensionFileLoader(fullname, binary)
            # spec_from_file_location, not spec_from_loader: it marks the location as the
            # module's file, so __file__ is set the way it is for any extension module.
            return importlib.util.spec_from_file_location(fullname, binary, loader=loader)
        spec = importlib.machinery.PathFinder.find_spec(fullname, path, target)
        if spec is not None and type(spec.loader) is importlib.machinery.ExtensionFileLoader:
            spec.loader = _ExplainedLoader(spec.loader.name, spec.loader.path)
        return spec

    def __repr__(self):
        return f"<ExtFinder modules={len(self._modules)} manifest={self._manifest!r}>"


def default_manifest():
    """The manifest to read at start-up, or None when there is nothing to serve."""
    explicit = os.environ.get("OCM_PYEXT_MANIFEST")
    if explicit:
        return explicit if os.path.isfile(explicit) else None
    folder = os.environ.get("OCM_PYEXT_ROOT")
    if folder:
        candidate = os.path.join(folder, MANIFEST_NAME)
        return candidate if os.path.isfile(candidate) else None
    # site-packages/lib/pythonX.Y/.. of this file: the Python home of the bundle.
    candidate = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(
        os.path.dirname(os.path.abspath(__file__))))), MANIFEST_NAME)
    return candidate if os.path.isfile(candidate) else None


def _before_path_finder():
    for index, finder in enumerate(sys.meta_path):
        if finder is importlib.machinery.PathFinder:
            return index
    return len(sys.meta_path)


def install(manifest=None):
    """Adds the finder to sys.meta_path (once). Called when this module is imported.

    Returns the finder. A manifest that cannot be read is reported on stderr and
    skipped: it must not keep the interpreter from starting.
    """
    for finder in sys.meta_path:
        if isinstance(finder, ExtFinder):
            return finder
    finder = ExtFinder()
    if manifest is None:
        manifest = default_manifest()
    if manifest:
        try:
            finder.load(manifest)
        except (OSError, ValueError) as error:
            print(f"_ocm_extfinder: {error}; native modules of the wheelhouse are not available",
                  file=sys.stderr)
            finder = ExtFinder()
    sys.meta_path.insert(_before_path_finder(), finder)
    # pip on the device: the prebuilt wheels travel with the app, and the path of the
    # app is only known at run time, so the setting cannot live in a config file.
    wheels = finder.wheels()
    if wheels:
        os.environ.setdefault("PIP_FIND_LINKS", wheels)
    return finder


if not os.environ.get("OCM_PYEXT_OFF"):
    install()
