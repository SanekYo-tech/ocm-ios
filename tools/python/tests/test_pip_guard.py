"""The Python part of the interpreter bootstrap (kOCMPythonBootstrap in Sources/PythonShim.m) against
the bundled pip, after the import guard a pip command-line install leaves behind.

tools/python/test.ps1 runs it in the python:3.13 container with the repository at /repo:

    python -m unittest tests.test_pip_guard

The bootstrap's Python source is read straight out of PythonShim.m (its @"..." literals), its
format placeholders are filled the way bootstrapSource() fills them, and it is exec'd in this
process: first as a task whose code arms the guard the way `pip install` does, then as the next
tasks, which must import freely again. Skipped when the repository is not mounted.
"""

import builtins
import contextlib
import importlib
import io
import os
import re
import sys
import unittest

REPO = os.environ.get("OCM_REPO", "/repo")
SHIM = os.path.join(REPO, "Sources", "PythonShim.m")
SITE = os.path.join(REPO, "Resources", "python", "lib", "python3.13", "site-packages")


def bootstrap_template():
    """The bootstrap as a Python %-format string, `%s` where Objective-C had `%@`."""
    with open(SHIM, encoding="utf-8") as handle:
        text = handle.read()
    block = text[text.index("static NSString *const kOCMPythonBootstrap ="):text.index("static NSString *bootstrapSource(")]

    def unescape(literal):
        out, i = [], 0
        while i < len(literal):
            char = literal[i]
            if char == "\\" and i + 1 < len(literal) and literal[i + 1] in "nt\"\\":
                out.append({"n": "\n", "t": "\t", '"': '"', "\\": "\\"}[literal[i + 1]])
                i += 2
                continue
            out.append(char)
            i += 1
        return "".join(out)

    template = "".join(unescape(part) for part in re.findall(r'@"((?:[^"\\]|\\.)*)"', block))
    assert "%%" in template, "the ObjC format escapes are missing: not the bootstrap string?"
    return template.replace("%@", "%s")


def run_bootstrap(template, user_source, filename="<test>", path0=None, argv=("script.py",)):
    """One task, the way the shim runs it; returns (status, interrupted, stdout, stderr)."""
    # bootstrapSource() fills the file lines only for a script file.
    file_lines = ""
    if filename.startswith("/"):
        file_lines = "    _ocm_main.__file__ = %r\n    _ocm_main.__cached__ = None\n" % filename
    source = template % ("False", ", ".join(repr(a) for a in argv), "None" if path0 is None else repr(path0),
                         "", "", "60.0", 8192, 1000000, file_lines, repr(user_source), repr(filename), 0)
    out, err = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        exec(compile(source, "<bootstrap>", "exec"), {"__name__": "__main__"})
    main = sys.modules["__main__"]
    return main._ocm_exit, main._ocm_interrupted, out.getvalue(), err.getvalue()


@unittest.skipUnless(os.path.isfile(SHIM) and os.path.isdir(os.path.join(SITE, "pip")), "the repository is not mounted")
class PipGuardTests(unittest.TestCase):
    def test_install_leaves_the_interpreter_usable(self):
        template = bootstrap_template()
        real_import = builtins.__import__
        sys.path.insert(0, SITE)
        try:
            import pip
            import pip._internal.commands.install as install_command
            # pip < 26 has no guard; the bootstrap is harmless there.
            if not hasattr(install_command, "_prevent_further_imports"):
                self.skipTest("pip %s has no import guard" % pip.__version__)

            # 1. A task whose code leaves pip's import guard armed the way a command-line
            #    `pip install` does: entered with until_process_exit (the InstallCommand keeps
            #    the token for the life of the process). While it is armed, an import of a module
            #    that is not loaded yet is refused.
            armed = (
                "import pip._internal.commands.install as _pi\n"
                "import sys as _sys\n"
                "_pi._ocm_test_guard = _pi._prevent_further_imports(until_process_exit=True)\n"
                "_pi._ocm_test_guard.__enter__()\n"
                "try:\n"
                "    import %s\n"
                "    print('not blocked')\n"
                "except BaseException as _e:\n"
                "    print('blocked', type(_e).__name__)\n"
                "print('armed', bool(_pi._ACTIVE_INSTALLATIONS), _pi._IMPORT_BLOCKER in _sys.meta_path)\n"
            )
            status, interrupted, out, err = run_bootstrap(template, armed % "ocm_blocked_inside_task")
            self.assertEqual((status, interrupted), (0, 0), err)
            self.assertIn("blocked BlockedImportError", out)
            self.assertIn("armed True True", out)

            # 2. The bootstrap's finally has run: the guard is disarmed, so the next task can
            #    import at all. Before the fix its first line, `import sys, types, traceback,
            #    gc`, raised BlockedImportError, and `pip --version` after an install died with
            #    "Blocked import of 'pip.__main__' after pip install started".
            self.assertFalse(install_command._ACTIVE_INSTALLATIONS)
            self.assertNotIn(install_command._IMPORT_BLOCKER, sys.meta_path)
            self.assertFalse(install_command._IMPORT_ERRORS)
            status, interrupted, out, err = run_bootstrap(
                template, "import json, base64, warnings\nprint('task1', json.dumps([1, 2]))\n")
            self.assertEqual((status, interrupted), (0, 0), err)
            self.assertIn("task1 [1, 2]", out)

            # 3. A later task arms the guard again (a second pip install): it must still block
            #    while pip is running, because the check defers to pip's own while an
            #    installation is in progress. And it is disarmed again afterwards.
            status, interrupted, out, err = run_bootstrap(template, armed % "ocm_blocked_second_time")
            self.assertEqual((status, interrupted), (0, 0), err)
            self.assertIn("blocked BlockedImportError", out)
            self.assertFalse(install_command._ACTIVE_INSTALLATIONS)
            self.assertNotIn(install_command._IMPORT_BLOCKER, sys.meta_path)

            # 4. User code that replaces builtins.__import__ does not keep it replaced.
            status, interrupted, out, err = run_bootstrap(
                template, "import builtins, csv, hashlib\nbuiltins.__import__ = lambda *a, **k: None\n")
            self.assertEqual((status, interrupted), (0, 0), err)
            self.assertIs(builtins.__import__, real_import)
            status, interrupted, out, err = run_bootstrap(template, "import email.parser\nprint('task4 ok')\n")
            self.assertEqual((status, interrupted), (0, 0), err)
            self.assertIn("task4 ok", out)

            # 5. The rest of the bootstrap still works.
            status, _, out, err = run_bootstrap(template, "import sys\nprint(sys.argv, sys.path[0], __file__)\n",
                                                filename="/x/script.py", path0="/first", argv=("script.py", "a", "b"))
            self.assertEqual(status, 0, err)
            self.assertIn("['script.py', 'a', 'b'] /first /x/script.py", out)
            status, _, out, err = run_bootstrap(template, "raise ValueError('boom')\n")
            self.assertEqual(status, 1)
            self.assertEqual((out + err).count("ValueError: boom"), 1)
            status, _, _, _ = run_bootstrap(template, "import sys\nsys.exit(7)\n")
            self.assertEqual(status, 7)
        finally:
            sys.path.remove(SITE)
            sys.modules.pop("pip", None)


if __name__ == "__main__":
    unittest.main()
