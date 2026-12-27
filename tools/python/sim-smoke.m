// Smoke test of the all-static CPython on the iOS simulator.
//
// build-static-cpython.sh compiles it against the simulator slice of the framework and
// runs it through `xcrun simctl spawn`:
//
//     sim-smoke <python-home> <module> [<module> ...]
//
// The home is the folder whose lib/pythonX.Y holds the stdlib. Every module named on
// the command line is imported in a fresh interpreter; the exit status is the number of
// failures (capped at 125), 126 when the interpreter itself did not start. The standard
// library is expected to work with its binary modules compiled into libpython, so the
// import of ssl, sqlite3, zlib, hashlib, ctypes and the rest proves that the static
// build is complete. The simulator does not enforce library validation, which is the
// point: a failure here is a build problem, not a signing one.
#import <Foundation/Foundation.h>
#include <Python.h>
#include <stdio.h>
#include <string.h>

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: sim-smoke <python-home> <module> [<module> ...]\n");
        return 126;
    }
    // UTF-8 mode: iOS file names are UTF-8 and the output is read as text.
    PyPreConfig preconfig;
    PyPreConfig_InitPythonConfig(&preconfig);
    preconfig.utf8_mode = 1;
    PyStatus pre = Py_PreInitialize(&preconfig);
    if (PyStatus_Exception(pre)) {
        fprintf(stderr, "interpreter did not pre-initialize: %s\n", pre.err_msg ? pre.err_msg : "unknown");
        return 126;
    }
    PyConfig config;
    PyConfig_InitPythonConfig(&config);
    wchar_t *home = Py_DecodeLocale(argv[1], NULL);
    if (home == NULL) {
        fprintf(stderr, "cannot decode the home path\n");
        return 126;
    }
    config.home = home;          // Py_InitializeFromConfig takes ownership of the string
    config.write_bytecode = 0;
    PyStatus status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) {
        fprintf(stderr, "interpreter did not start: %s\n", status.err_msg ? status.err_msg : "unknown");
        return 126;
    }

    int failures = 0;
    PyObject *modules = PyImport_ImportModule("sys");
    PyObject *builtin = PyObject_GetAttrString(modules, "builtin_module_names");
    Py_ssize_t n = PySequence_Size(builtin);
    printf("builtin_module_names (%d):", (int)n);
    for (Py_ssize_t i = 0; i < n; i++) {
        PyObject *item = PySequence_GetItem(builtin, i);
        const char *name = PyUnicode_AsUTF8(item);
        if (name != NULL) printf(" %s", name);
        Py_DECREF(item);
    }
    printf("\n");
    Py_DECREF(builtin);
    Py_DECREF(modules);

    for (int i = 2; i < argc; i++) {
        PyObject *module = PyImport_ImportModule(argv[i]);
        if (module == NULL) {
            failures++;
            printf("FAIL %s: ", argv[i]);
            PyErr_Print();
            continue;
        }
        PyObject *file = PyObject_GetAttrString(module, "__file__");
        const char *origin;
        if (file != NULL && PyUnicode_Check(file)) {
            origin = PyUnicode_AsUTF8(file);          // a pure-Python wrapper: its .py
        } else {
            PyErr_Clear();                            // builtin modules have no __file__
            origin = "(builtin)";
        }
        printf("ok %s (%s)\n", argv[i], origin);
        Py_XDECREF(file);
        Py_DECREF(module);
    }
    // Each of these calls into a C module, so a module that is only half linked shows.
    const char *checks[] = {
        "import ssl; assert ssl.OPENSSL_VERSION.startswith('OpenSSL')",
        "import sqlite3; c = sqlite3.connect(':memory:'); assert c.execute('select 1 + 1').fetchone()[0] == 2",
        "import zlib; assert len(zlib.compress(b'x' * 100)) < 100 and zlib.decompress(zlib.compress(b'abc')) == b'abc'",
        "import hashlib; assert hashlib.sha256(b'x').hexdigest().startswith('2d711642')",
        "import ctypes; assert ctypes.sizeof(ctypes.c_void_p) == 8",
        "import decimal; assert str(decimal.Decimal('2') ** 64) == '18446744073709551616'",
        "import lzma, bz2; assert lzma.decompress(lzma.compress(b'abc')) == b'abc' and bz2.decompress(bz2.compress(b'abc')) == b'abc'",
        "import xml.etree.ElementTree as ET; assert ET.fromstring('<a><b/></a>').find('b') is not None",
        "import select, socket; a, b = socket.socketpair(); a.send(b'x'); assert b.recv(1) == b'x' and select.select([a], [], [], 0) == ([], [], []); a.close(); b.close()",
        "import mmap, tempfile; f = tempfile.TemporaryFile(); f.write(b'12345'); f.flush(); m = mmap.mmap(f.fileno(), 5); assert m[0] == 49; m.close()",
        "import json, csv, io, pickle, struct, array, math, cmath, statistics; "
        "assert json.loads(json.dumps({'a': [1]})) == {'a': [1]} and struct.unpack('i', struct.pack('i', 7))[0] == 7 "
        "and array.array('i', [1, 2])[1] == 2 and math.isclose(math.sqrt(16), 4)",
        "import asyncio, queue, contextvars",
        "import unicodedata; assert unicodedata.name('a') == 'LATIN SMALL LETTER A'",
        "import datetime, zoneinfo; assert datetime.datetime(2026, 1, 1).year == 2026",
    };
    for (size_t i = 0; i < sizeof(checks) / sizeof(checks[0]); i++) {
        if (PyRun_SimpleString(checks[i]) != 0) {
            failures++;
            printf("FAIL check %zu: %s\n", i, checks[i]);
        }
    }
    if (Py_FinalizeEx() < 0) {
        failures++;
        printf("FAIL Py_FinalizeEx\n");
    }
    printf("sim-smoke: %d failure(s)\n", failures);
    return failures > 125 ? 125 : failures;
}
