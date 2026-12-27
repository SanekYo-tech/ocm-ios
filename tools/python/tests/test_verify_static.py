"""Tests of the otool parsers of verify-static.py (the rest of the script needs macOS).

    docker run --rm -v tools/python:/tp:ro python:3.13 python -m unittest discover -s /tp/tests -v
"""

import importlib.util
import os
import unittest

# The script is `verify-static.py`: a module name of its own, loaded by path.
HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("verify_static", os.path.join(os.path.dirname(HERE), "verify-static.py"))
verify_static = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(verify_static)

# `otool -L` on the device framework: the binary, its own install name, then what it links.
FRAMEWORK_L = """/tmp/slice/iphoneos/Python.framework/Python:
@rpath/Python.framework/Python (compatibility version 3.13.0, current version 3.13.0)
\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1351.0.0)
\t/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation (compatibility version 150.0.0, current version 1758.0.0)
"""

# `otool -L` on the simulator framework: a fat file, one block per architecture.
FAT_L = """/tmp/slice/iphonesimulator/Python.framework/Python (architecture x86_64):
@rpath/Python.framework/Python (compatibility version 3.13.0, current version 3.13.0)
\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1351.0.0)
/tmp/slice/iphonesimulator/Python.framework/Python (architecture arm64):
@rpath/Python.framework/Python (compatibility version 3.13.0, current version 3.13.0)
\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1351.0.0)
\t/usr/lib/libz.1.dylib (compatibility version 1.0.0, current version 1.2.11)
"""

# `otool -L` on the launcher of a framework build: an executable, no install name of its own.
EXECUTABLE_L = """bin/python3.13:
\t@rpath/Python.framework/Python (compatibility version 3.13.0, current version 3.13.0)
\t/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1351.0.0)
"""

LOAD_COMMANDS = """Load command 0
          cmd LC_ID_DYLIB
      cmdsize 56
         name @rpath/Python.framework/Python (offset 24)
   time stamp 0 Thu Jan  1 01:00:00 1970
      current version 3.13.0
compatibility version 3.13.0

Load command 1
          cmd LC_BUILD_VERSION
      cmdsize 24
     platform 2
        minos 13.0
        sdk 26.0
   ntools 0

Load command 2
          cmd LC_LOAD_DYLIB
      cmdsize 88
         name /usr/lib/libSystem.B.dylib (offset 24)
   time stamp 0 Thu Jan  1 01:00:00 1970
      current version 1351.0.0
"""

OLD_LOAD_COMMANDS = """Load command 3
          cmd LC_VERSION_MIN_IPHONEOS
      cmdsize 16
      version 13.0
      sdk 12.4
"""

EXECUTABLE_LOAD_COMMANDS = """Load command 0
          cmd LC_BUILD_VERSION
      cmdsize 24
     platform 7
        minos 13.0
        sdk 26.0
"""


class OtoolParsingTests(unittest.TestCase):
    def test_framework_install_name_is_not_a_library(self):
        own = verify_static.parse_install_names(LOAD_COMMANDS)
        self.assertEqual(own, {"@rpath/Python.framework/Python"})
        libs = verify_static.parse_otool_l(FRAMEWORK_L, own)
        self.assertEqual(libs, [
            "/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation",
            "/usr/lib/libSystem.B.dylib",
        ])

    def test_fat_file_headers_and_install_names_are_dropped(self):
        own = verify_static.parse_install_names(LOAD_COMMANDS)
        self.assertEqual(verify_static.parse_otool_l(FAT_L, own),
                         ["/usr/lib/libSystem.B.dylib", "/usr/lib/libz.1.dylib"])

    def test_launcher_keeps_the_framework_as_a_dependency(self):
        # An executable has no LC_ID_DYLIB: the framework it loads is a real dependency, and
        # the verifier reports it (the launcher is not what the app embeds).
        own = verify_static.parse_install_names(EXECUTABLE_LOAD_COMMANDS)
        self.assertEqual(own, set())
        self.assertEqual(verify_static.parse_otool_l(EXECUTABLE_L, own),
                         ["/usr/lib/libSystem.B.dylib", "@rpath/Python.framework/Python"])

    def test_platforms_are_named(self):
        self.assertEqual(verify_static.parse_platforms(LOAD_COMMANDS), [("ios", "13.0")])
        self.assertEqual(verify_static.parse_platforms(EXECUTABLE_LOAD_COMMANDS),
                         [("ios-simulator", "13.0")])
        self.assertEqual(verify_static.parse_platforms(OLD_LOAD_COMMANDS), [("versionmin", "13.0")])
        self.assertEqual(verify_static.parse_platforms("Load command 0\n          cmd LC_UUID\n"), [])


if __name__ == "__main__":
    unittest.main()
