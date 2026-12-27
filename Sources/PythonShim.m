#import "PythonShim.h"
#import "AppLogShim.h"
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <unistd.h>
#include <stdio.h>
#include <fcntl.h>
#include <limits.h>
#include <errno.h>
#include <string.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <pthread.h>

// Python is loaded dynamically. If the prebuilt framework or one of its
// dependencies is missing on a particular iOS build, dlopen fails and Python
// reports an error instead of taking the whole app down at link/load time.
//
// Thread / GIL protocol
// ---------------------
//  * ONE pthread ("ocm-python") owns CPython for the lifetime of the process. It runs
//    Py_InitializeEx(), releases the GIL with PyEval_SaveThread() and afterwards only sleeps
//    on a condition variable. Nothing Python-related ever runs on the main thread.
//  * OCMPythonRun() packages the command into a job, appends it to a mutex-guarded queue and
//    blocks the calling thread on a per-job semaphore. The interpreter thread executes jobs
//    strictly one at a time, each between PyGILState_Ensure() and PyGILState_Release(); the GIL
//    is released again between jobs. The interpreter thread never needs the main thread, so a
//    caller on the main thread cannot deadlock -- it merely blocks until the job is finished
//    (callers should invoke this from a background thread).
//  * OCMPythonCancel() sets gCancelRequested and dispatches a one-shot helper that takes the GIL
//    just long enough to call PyThreadState_SetAsyncExc() on the running job's thread state. The
//    interpreter thread consumes the flag when the job ends.

static const int kOCMPythonCaptureChars = 1000000;                      // per stream, writer side
static const unsigned long long kOCMPythonHeadBytes = 600ull * 1024ull; // reader side: kept from the start
static const unsigned long long kOCMPythonTailBytes = 8ull * 1024ull;   // reader side: kept from the end
static const double kOCMPythonSocketTimeout = 60.0;                     // seconds of silence, see bootstrap
static NSString *const kOCMPythonTruncated = @"\n…[вывод обрезан]";

static void *gHandle = NULL;
static BOOL gReady = NO;          // written on the interpreter thread before gInitDone is signalled
static NSString *gLoadError = nil;
static int gExit = 1;
static void *gKeyboardInterrupt = NULL;   // strong reference kept for the lifetime of the process

static dispatch_once_t gInterpreterOnce;
static dispatch_semaphore_t gInitDone;
static pthread_mutex_t gJobMutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gJobCond = PTHREAD_COND_INITIALIZER;
@class OCMJob;
static OCMJob *gJobHead = nil;
static OCMJob *gJobTail = nil;

// Cancellation state. gRunning / gJobGeneration / gRunThreadIdent are only changed while the
// interpreter thread holds the GIL; the helper reads them while it holds the GIL itself, so the
// GIL provides all the synchronisation these need.
static atomic_int gRunning = 0;           // 1 while a job is inside its GIL window
static atomic_uint gJobGeneration = 0;    // bumped at every job start
static unsigned long gRunThreadIdent = 0; // PyThread_get_thread_ident() of the running job, valid while gRunning == 1
static atomic_int gCancelRequested = 0;  // set by OCMPythonCancel(), consumed by the interpreter thread
static atomic_int gCancelDelivered = 0;  // the helper planted KeyboardInterrupt into the running job

@interface OCMJob : NSObject
@property (copy) NSString *command;
@property (copy) NSString *cwd;
@property (copy) NSString *input;   // the text of a pipe into the script (nil: no standard input)
@property (copy) NSString *result;
@property (assign) int exitCode;
@property (strong) dispatch_semaphore_t done;
@property (strong) OCMJob *next;
@end

@implementation OCMJob
- (instancetype)init {
    if ((self = [super init])) {
        _command = @"";
        _cwd = @"";
        _result = @"";
        _exitCode = 1;
    }
    return self;
}
@end

typedef enum {
    OCMPyActionRun,
    OCMPyActionMessage   // version / usage / command line error: message + exitCode, no interpreter needed
} OCMPyAction;

@interface OCMPyCommand : NSObject
@property (assign) OCMPyAction action;
@property (copy) NSString *message;
@property (assign) int exitCode;
@property (copy) NSString *code;       // -c
@property (copy) NSString *module;     // -m
@property (copy) NSString *script;     // file
@property (copy) NSArray<NSString *> *scriptArgs;
@property (assign) BOOL unbuffered;
@property (assign) BOOL noBytecode;
@property (assign) BOOL safePath;      // -P / -I: nothing is prepended to sys.path
@property (assign) BOOL skipFirstLine; // -x
@property (assign) BOOL bytesWarning;  // -b
@property (assign) int optimize;       // -O / -OO
@property (copy) NSArray<NSString *> *warnOptions;
@property (copy) NSArray<NSString *> *xOptions;
@end

@implementation OCMPyCommand
- (instancetype)init {
    if ((self = [super init])) {
        _action = OCMPyActionRun;
        _exitCode = 1;
        _scriptArgs = @[];
        _warnOptions = @[];
        _xOptions = @[];
    }
    return self;
}
@end

// ---------------------------------------------------------------------------
// Resolved CPython C API (dlsym, see loadPython). The shim does not link against Python.
// Signatures follow Vendor/Python.xcframework/ios-arm64/Python.framework/Headers.
// ---------------------------------------------------------------------------
typedef void (*PySetHomeFn)(const wchar_t *);                                   // pylifecycle.h
typedef void (*PySetProgramFn)(const wchar_t *);                                // pylifecycle.h
typedef void (*PyInitExFn)(int);                                                 // pylifecycle.h
typedef int (*PyIsInitFn)(void);                                                 // pylifecycle.h
typedef const char *(*PyVersionFn)(void);                                        // pylifecycle.h
typedef int (*PyRunStringFn)(const char *);                                      // cpython/pythonrun.h
typedef void *(*PyErrOccurredFn)(void);                                          // pyerrors.h
typedef void (*PyErrClearFn)(void);                                              // pyerrors.h
typedef wchar_t *(*PyDecodeLocaleFn)(const char *, size_t *);                    // fileutils.h
typedef void *(*PyFileFromFdFn)(int, const char *, const char *, int, const char *, const char *, const char *, int); // fileobject.h
typedef int (*PySysSetObjectFn)(const char *, void *);                           // sysmodule.h
typedef void *(*PySysGetObjectFn)(const char *);                                 // sysmodule.h
typedef void (*PyIncRefFn)(void *);                                              // object.h
typedef void (*PyDecRefFn)(void *);                                              // object.h
typedef int (*PyGILStateEnsureFn)(void);                                         // pystate.h (PyGILState_STATE is an int-sized enum)
typedef void (*PyGILStateReleaseFn)(int);                                        // pystate.h
typedef void *(*PyEvalSaveThreadFn)(void);                                       // ceval.h
typedef unsigned long (*PyThreadGetIdentFn)(void);                                // pythread.h
typedef int (*PyThreadStateSetAsyncExcFn)(unsigned long, void *);                // pystate.h
typedef void *(*PyImportAddModuleFn)(const char *);                              // import.h
typedef void *(*PyObjectGetAttrStringFn)(void *, const char *);                  // object.h
typedef long (*PyLongAsLongFn)(void *);                                          // longobject.h
typedef void *(*PyImportModuleFn)(const char *);                                // import.h
typedef void *(*PyObjectCallMethodFn)(void *, const char *, const char *, ...);  // abstract.h

static PySetHomeFn pSetHome;
static PySetProgramFn pSetProgram;
static PyInitExFn pInitEx;
static PyIsInitFn pIsInit;
static PyVersionFn pVersion;
static PyRunStringFn pRunString;
static PyErrOccurredFn pErrOccurred;
static PyErrClearFn pErrClear;
static PyDecodeLocaleFn pDecode;
static PyFileFromFdFn pFileFromFd;
static PySysSetObjectFn pSysSetObject;
static PySysGetObjectFn pSysGetObject;
static PyIncRefFn pIncRef;
static PyDecRefFn pDecRef;
static PyGILStateEnsureFn pGILEnsure;
static PyGILStateReleaseFn pGILRelease;
static PyEvalSaveThreadFn pSaveThread;
static PyThreadGetIdentFn pGetThreadIdent;
static PyThreadStateSetAsyncExcFn pSetAsyncExc;
static PyImportAddModuleFn pAddModule;
static PyObjectGetAttrStringFn pGetAttrString;
static PyLongAsLongFn pLongAsLong;
static PyImportModuleFn pImportModule;
static PyObjectCallMethodFn pCallMethod;

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------
static NSArray<NSString *> *pySplit(NSString *input) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableString *cur = [NSMutableString string];
    BOOL inSingle = NO, inDouble = NO, has = NO;
    for (NSUInteger i = 0; i < input.length; i++) {
        unichar c = [input characterAtIndex:i];
        if (c == '\\' && !inSingle && i + 1 < input.length) {
            [cur appendFormat:@"%C", [input characterAtIndex:++i]];
            has = YES;
            continue;
        }
        if (c == '\'' && !inDouble) { inSingle = !inSingle; has = YES; continue; }
        if (c == '"' && !inSingle) { inDouble = !inDouble; has = YES; continue; }
        if ((c == ' ' || c == '\t' || c == '\n') && !inSingle && !inDouble) {
            if (has) { [out addObject:[cur copy]]; [cur setString:@""]; has = NO; }
            continue;
        }
        [cur appendFormat:@"%C", c];
        has = YES;
    }
    if (has) [out addObject:[cur copy]];
    return out;
}

// A Python string literal for value. JSON string escapes are a subset of Python's; the manual
// fallback covers input NSJSONSerialization refuses (e.g. lone surrogates).
static NSString *pyLiteral(NSString *value) {
    if (!value) return @"''";
    NSData *data = [NSJSONSerialization dataWithJSONObject:@[value] options:NSJSONWritingWithoutEscapingSlashes error:nil];
    NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (json.length >= 2) {
        return [json substringWithRange:NSMakeRange(1, json.length - 2)] ?: @"''";
    }
    NSMutableString *out = [NSMutableString stringWithString:@"'"];
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c == '\'' || c == '\\') {
            [out appendFormat:@"\\%C", c];
        } else if (c < 0x20) {
            [out appendFormat:@"\\x%02x", c];
        } else {
            [out appendFormat:@"%C", c];
        }
    }
    [out appendString:@"'"];
    return out;
}

static NSString *pyList(NSArray<NSString *> *values) {
    NSMutableArray<NSString *> *literals = [NSMutableArray array];
    for (NSString *value in values) [literals addObject:pyLiteral(value)];
    return [literals componentsJoinedByString:@", "];
}

static void *symbol(const char *name) {
    if (!gHandle) return NULL;
    return dlsym(gHandle, name);
}

static NSString *pythonVersionLine(void) {
    NSString *version = pVersion ? [NSString stringWithUTF8String:pVersion()] : nil;
    NSString *first = [[version componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] firstObject];
    return [NSString stringWithFormat:@"Python %@\n", first ?: @"3.13"];
}

static NSString *const kOCMPythonUsage =
    @"usage: python3 [option] ... [-c cmd | -m mod | file | -] [arg] ...\n"
    @"Options (and corresponding environment variables):\n"
    @"-B           : don't write .pyc files on import (also PYTHONDONTWRITEBYTECODE)\n"
    @"-b           : issue warnings about converting bytes/bytearray to str\n"
    @"-E           : ignore PYTHON* environment variables (such as PYTHONPATH)\n"
    @"-h, -?       : print this help message and exit (also --help)\n"
    @"-I           : run Python in isolated mode (implies -E, -P and -s)\n"
    @"-m mod       : run library module as a script (terminates option list)\n"
    @"-O           : remove assert and __debug__-dependent statements\n"
    @"-OO          : do -O changes and also discard docstrings\n"
    @"-P           : don't prepend a potentially unsafe path to sys.path\n"
    @"-q           : don't print version and copyright messages on interactive startup\n"
    @"-s           : don't add user site directory to sys.path\n"
    @"-u           : force the stdout and stderr streams to be unbuffered\n"
    @"-V, --version : print version and exit (also -version)\n"
    @"-W arg       : warning control; arg is action:message:category:module:lineno\n"
    @"-x           : skip first line of the source, allowing use of non-Unix forms of #!cmd\n"
    @"-X opt       : set implementation-specific option\n";

static NSString *const kOCMPythonNoScript =
    @"python3: интерактивный REPL не поддерживается. Запусти файл или python3 -c \"…\".\n";

// Mirrors CPython's own option set as far as it can be honoured by an already running
// interpreter. -E/-s/-q/-d/-i/-S/-v are accepted for compatibility; they only take effect at
// interpreter start-up, which happened once per process.
static OCMPyCommand *parsePythonCommand(NSString *command) {
    OCMPyCommand *cmd = [[OCMPyCommand alloc] init];
    NSArray<NSString *> *tokens = pySplit(command ?: @"");
    NSMutableArray<NSString *> *rest = [NSMutableArray array];
    if (tokens.count > 1) [rest addObjectsFromArray:[tokens subarrayWithRange:NSMakeRange(1, tokens.count - 1)]];
    NSMutableArray<NSString *> *warnOptions = [NSMutableArray array];
    NSMutableArray<NSString *> *xOptions = [NSMutableArray array];

    NSUInteger i = 0;
    while (i < rest.count) {
        NSString *tok = rest[i];
        if ([tok isEqualToString:@"--"]) { i++; break; }
        if ([tok hasPrefix:@"--"]) {
            if ([tok isEqualToString:@"--version"]) {
                cmd.action = OCMPyActionMessage; cmd.exitCode = 0; cmd.message = pythonVersionLine();
                return cmd;
            }
            if ([tok isEqualToString:@"--help"]) {
                cmd.action = OCMPyActionMessage; cmd.exitCode = 0; cmd.message = kOCMPythonUsage;
                return cmd;
            }
            cmd.action = OCMPyActionMessage; cmd.exitCode = 2;
            cmd.message = [NSString stringWithFormat:@"python3: Unknown option: %@\n", tok];
            return cmd;
        }
        if ([tok isEqualToString:@"-version"]) {
            cmd.action = OCMPyActionMessage; cmd.exitCode = 0; cmd.message = pythonVersionLine();
            return cmd;
        }
        if ([tok hasPrefix:@"-"] && tok.length > 1) {
            NSUInteger k = 1;
            BOOL endOfOptions = NO;
            while (k < tok.length) {
                unichar c = [tok characterAtIndex:k];
                k++;
                switch (c) {
                    case 'V':
                        cmd.action = OCMPyActionMessage; cmd.exitCode = 0; cmd.message = pythonVersionLine();
                        return cmd;
                    case 'h':
                    case '?':
                        cmd.action = OCMPyActionMessage; cmd.exitCode = 0; cmd.message = kOCMPythonUsage;
                        return cmd;
                    case 'B': cmd.noBytecode = YES; break;
                    case 'u': cmd.unbuffered = YES; break;
                    case 'I':
                    case 'P': cmd.safePath = YES; break;
                    case 'x': cmd.skipFirstLine = YES; break;
                    case 'b': cmd.bytesWarning = YES; break;
                    case 'O': if (cmd.optimize < 2) cmd.optimize++; break;
                    case 'E':
                    case 's':
                    case 'q':
                    case 'd':
                    case 'i':
                    case 'S':
                    case 'v': break;
                    case 'W':
                    case 'X':
                    case 'c':
                    case 'm': {
                        NSString *argument = k < tok.length ? [tok substringFromIndex:k] : nil;
                        k = tok.length;
                        if (!argument) {
                            if (i + 1 >= rest.count) {
                                cmd.action = OCMPyActionMessage; cmd.exitCode = 2;
                                cmd.message = [NSString stringWithFormat:@"python3: Argument expected for the -%C option\n", c];
                                return cmd;
                            }
                            argument = rest[++i];
                        }
                        if (c == 'W') {
                            [warnOptions addObject:argument];
                        } else if (c == 'X') {
                            [xOptions addObject:argument];
                        } else if (c == 'c') {
                            cmd.code = argument;
                        } else {
                            cmd.module = argument;
                        }
                        if (c == 'c' || c == 'm') endOfOptions = YES;
                        break;
                    }
                    default:
                        cmd.action = OCMPyActionMessage; cmd.exitCode = 2;
                        cmd.message = [NSString stringWithFormat:@"python3: Unknown option: -%C\n", c];
                        return cmd;
                }
                if (endOfOptions) break;
            }
            i++;
            if (endOfOptions) break;
            continue;
        }
        break;   // first non-option word: the script
    }
    if (!cmd.code && !cmd.module && i < rest.count) {
        cmd.script = rest[i];
        i++;
    }
    cmd.scriptArgs = [rest subarrayWithRange:NSMakeRange(i, rest.count - i)];
    if (!cmd.code && !cmd.module && !cmd.script) {
        cmd.action = OCMPyActionMessage; cmd.exitCode = 1; cmd.message = kOCMPythonNoScript;
    }
    cmd.warnOptions = warnOptions;
    cmd.xOptions = xOptions;
    return cmd;
}

// The bootstrap runs through PyRun_SimpleString in the interpreter's own __main__ module. It
// isolates the run, applies the options, exec()s the user's code in a fresh __main__ and leaves
// the exit status in _ocm_exit / _ocm_interrupted on that module for C to pick up.
static NSString *const kOCMPythonBootstrap =
    @"import sys, types, traceback, gc, builtins\n"
    @"_ocm_self = sys.modules['__main__']\n"
    @"_ocm_exit = 1\n"
    @"_ocm_interrupted = 0\n"
    @"_ocm_restorers = []\n"
    @"_ocm_out = None\n"
    @"_ocm_err = None\n"
    @"_ocm_cap_out = None\n"
    @"_ocm_cap_err = None\n"
    @"def _ocm_finish_caps():\n"
    @"    # Append the pending tails before anything is printed for a failure, so that a traceback\n"
    @"    # is always the last thing in the output. Idempotent.\n"
    @"    for _ocm_s in (_ocm_cap_out, _ocm_cap_err):\n"
    @"        try:\n"
    @"            _ocm_s._finish()\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"def _ocm_restore_path(_ocm_obj, _ocm_copy):\n"
    @"    _ocm_obj[:] = _ocm_copy\n"
    @"    sys.path = _ocm_obj\n"
    @"def _ocm_restore_attr(_ocm_obj, _ocm_name, _ocm_value):\n"
    @"    setattr(_ocm_obj, _ocm_name, _ocm_value)\n"
    @"def _ocm_restore_filters(_ocm_module, _ocm_copy):\n"
    @"    _ocm_module.filters[:] = _ocm_copy\n"
    @"def _ocm_restore_items(_ocm_obj, _ocm_copy):\n"
    @"    _ocm_obj[:] = _ocm_copy\n"
    @"def _ocm_disarm_pip_guard():\n"
    @"    # pip's command-line install leaves an import guard behind for the rest of the process:\n"
    @"    # a finder at the front of sys.meta_path (undone by the snapshot taken before the run),\n"
    @"    # a set of active installations, and a permanent audit hook that raises BlockedImportError\n"
    @"    # for every import while that set is non-empty. The interpreter outlives the task, so the\n"
    @"    # set is emptied and the hook's check only defers to pip while pip itself has an\n"
    @"    # installation in progress.\n"
    @"    _ocm_pip = sys.modules.get('pip._internal.commands.install')\n"
    @"    if _ocm_pip is None:\n"
    @"        return\n"
    @"    for _ocm_name in ('_ACTIVE_INSTALLATIONS', '_IMPORT_ERRORS'):\n"
    @"        _ocm_set = getattr(_ocm_pip, _ocm_name, None)\n"
    @"        if _ocm_set is not None:\n"
    @"            try:\n"
    @"                _ocm_set.clear()\n"
    @"            except BaseException:\n"
    @"                pass\n"
    @"    try:\n"
    @"        _ocm_orig = getattr(_ocm_pip, '_ocm_check_import_orig', None)\n"
    @"        if _ocm_orig is None:\n"
    @"            _ocm_orig = _ocm_pip._check_import\n"
    @"            _ocm_pip._ocm_check_import_orig = _ocm_orig\n"
    @"        _ocm_pip._check_import = lambda _ocm_module, _m=_ocm_pip, _o=_ocm_orig: _o(_ocm_module) if getattr(_m, '_ACTIVE_INSTALLATIONS', ()) else None\n"
    @"    except BaseException:\n"
    @"        pass\n"
    @"def _ocm_restore_all():\n"
    @"    sys.settrace(None)\n"
    @"    sys.setprofile(None)\n"
    @"    for _ocm_fn in reversed(_ocm_restorers):\n"
    @"        try:\n"
    @"            _ocm_fn()\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"    _ocm_disarm_pip_guard()\n"
    @"try:\n"
    @"    # Snapshot everything the run is about to touch (undone in the finally below).\n"
    @"    _ocm_restorers.append(lambda _o=sys.path, _c=list(sys.path): _ocm_restore_path(_o, _c))\n"
    @"    _ocm_restorers.append(lambda _c=list(sys.meta_path): _ocm_restore_items(sys.meta_path, _c))\n"
    @"    _ocm_restorers.append(lambda _c=builtins.__import__: _ocm_restore_attr(builtins, '__import__', _c))\n"
    @"    _ocm_restorers.append(lambda _c=sys.argv: _ocm_restore_attr(sys, 'argv', _c))\n"
    @"    _ocm_restorers.append(lambda _c=sys.dont_write_bytecode: _ocm_restore_attr(sys, 'dont_write_bytecode', _c))\n"
    @"    _ocm_restorers.append(lambda _c=dict(getattr(sys, '_xoptions', {})): _ocm_restore_attr(sys, '_xoptions', _c))\n"
    @"    _ocm_restorers.append(lambda _c=sys.excepthook: _ocm_restore_attr(sys, 'excepthook', _c))\n"
    @"    _ocm_restorers.append(lambda _c=sys.unraisablehook: _ocm_restore_attr(sys, 'unraisablehook', _c))\n"
    @"    sys.settrace(None)\n"
    @"    sys.setprofile(None)\n"
    @"    sys.excepthook = sys.__excepthook__\n"
    @"    sys.unraisablehook = sys.__unraisablehook__\n"
    @"    import warnings\n"
    @"    _ocm_restorers.append(lambda _c=warnings.filters[:]: _ocm_restore_filters(warnings, _c))\n"
    @"    try:\n"
    @"        import signal\n"
    @"    except BaseException:\n"
    @"        signal = None\n"
    @"    if signal is not None:\n"
    @"        try:\n"
    @"            _ocm_sigint = signal.getsignal(signal.SIGINT)\n"
    @"        except BaseException:\n"
    @"            _ocm_sigint = None\n"
    @"        if _ocm_sigint is not None:\n"
    @"            _ocm_restorers.append(lambda _c=_ocm_sigint: signal.signal(signal.SIGINT, _c))\n"
    @"            # Timers a previous script may have left armed.\n"
    @"            try:\n"
    @"                signal.alarm(0)\n"
    @"                signal.setitimer(signal.ITIMER_REAL, 0)\n"
    @"            except (AttributeError, OSError, ValueError, RuntimeError):\n"
    @"                pass\n"
    @"            try:\n"
    @"                signal.signal(signal.SIGINT, signal.default_int_handler)\n"
    @"            except (AttributeError, OSError, ValueError, RuntimeError):\n"
    @"                pass\n"
    @"    # Command line options.\n"
    @"    sys.dont_write_bytecode = %@\n"
    @"    sys.argv = [%@]\n"
    @"    _ocm_path0 = %@\n"
    @"    if _ocm_path0 is not None:\n"
    @"        sys.path.insert(0, _ocm_path0)\n"
    @"    for _ocm_w in [%@]:\n"
    @"        try:\n"
    @"            warnings._setoption(_ocm_w)\n"
    @"        except warnings._OptionError as _ocm_e:\n"
    @"            sys.stderr.write('Invalid -W option ignored: ' + str(_ocm_e) + '\\n')\n"
    @"    for _ocm_x in [%@]:\n"
    @"        _ocm_name, _ocm_sep, _ocm_value = _ocm_x.partition('=')\n"
    @"        try:\n"
    @"            sys._xoptions[_ocm_name] = _ocm_value if _ocm_sep else True\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"        try:\n"
    @"            if _ocm_name == 'int_max_str_digits':\n"
    @"                sys.set_int_max_str_digits(int(_ocm_value))\n"
    @"            elif _ocm_name == 'pycache_prefix':\n"
    @"                sys.pycache_prefix = _ocm_value or None\n"
    @"            elif _ocm_name == 'dev':\n"
    @"                warnings.simplefilter('default')\n"
    @"            elif _ocm_name == 'tracemalloc':\n"
    @"                import tracemalloc\n"
    @"                tracemalloc.start(int(_ocm_value) if _ocm_value else 1)\n"
    @"                _ocm_restorers.append(tracemalloc.stop)\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"    # Make blocking waits interruptible. OCMPythonCancel() plants KeyboardInterrupt, which CPython\n"
    @"    # only raises at a bytecode boundary: a script stuck inside a C call (a long native computation,\n"
    @"    # a lock acquire without timeout, a socket read with the timeout cleared) stops only once that\n"
    @"    # call returns. A default socket timeout and a chunked time.sleep bound the two common cases;\n"
    @"    # the script may override both.\n"
    @"    try:\n"
    @"        import socket\n"
    @"        _ocm_restorers.append(lambda _c=socket.getdefaulttimeout(): socket.setdefaulttimeout(_c))\n"
    @"        socket.setdefaulttimeout(%@)\n"
    @"    except BaseException:\n"
    @"        pass\n"
    @"    try:\n"
    @"        import time\n"
    @"        _ocm_sleep = time.sleep\n"
    @"        _ocm_mono = time.monotonic\n"
    @"        def _ocm_sleep_cancellable(_ocm_seconds):\n"
    @"            if _ocm_seconds <= 0:\n"
    @"                return _ocm_sleep(_ocm_seconds)\n"
    @"            _ocm_end = _ocm_mono() + _ocm_seconds\n"
    @"            while True:\n"
    @"                _ocm_remaining = _ocm_end - _ocm_mono()\n"
    @"                if _ocm_remaining <= 0:\n"
    @"                    return\n"
    @"                _ocm_sleep(_ocm_remaining if _ocm_remaining < 0.25 else 0.25)\n"
    @"        _ocm_restorers.append(lambda _c=time.sleep: _ocm_restore_attr(time, 'sleep', _c))\n"
    @"        time.sleep = _ocm_sleep_cancellable\n"
    @"    except BaseException:\n"
    @"        pass\n"
    @"    # Output cap on the writer side: a runaway print loop must not fill the disk. Everything past\n"
    @"    # the cap is dropped except for the most recent characters, which are appended after a marker\n"
    @"    # at the end so that a traceback following a flood is still visible.\n"
    @"    from collections import deque\n"
    @"    _OCM_TAIL = %d\n"
    @"    class _OCMCap(object):\n"
    @"        __slots__ = ('_w', '_left', '_over', '_over_len')\n"
    @"        def __init__(self, _ocm_w):\n"
    @"            self._w = _ocm_w\n"
    @"            self._left = %d\n"
    @"            self._over = deque()\n"
    @"            self._over_len = 0\n"
    @"        def write(self, _ocm_s):\n"
    @"            _ocm_left = self._left\n"
    @"            _ocm_n = len(_ocm_s)\n"
    @"            if _ocm_left <= 0:\n"
    @"                self._keep(_ocm_s)\n"
    @"                return _ocm_n\n"
    @"            if _ocm_n > _ocm_left:\n"
    @"                self._left = 0\n"
    @"                self._w.write(_ocm_s[:_ocm_left])\n"
    @"                self._keep(_ocm_s[_ocm_left:])\n"
    @"                return _ocm_n\n"
    @"            self._left = _ocm_left - _ocm_n\n"
    @"            return self._w.write(_ocm_s)\n"
    @"        def _keep(self, _ocm_s):\n"
    @"            if len(_ocm_s) >= _OCM_TAIL:\n"
    @"                self._over.clear()\n"
    @"                self._over.append(_ocm_s[-_OCM_TAIL:])\n"
    @"                self._over_len = _OCM_TAIL\n"
    @"                return\n"
    @"            self._over.append(_ocm_s)\n"
    @"            self._over_len += len(_ocm_s)\n"
    @"            while self._over_len > _OCM_TAIL and len(self._over) > 1:\n"
    @"                self._over_len -= len(self._over.popleft())\n"
    @"        def _finish(self):\n"
    @"            if self._over_len:\n"
    @"                self._w.write('\\n…[вывод обрезан]\\n')\n"
    @"                self._w.write(''.join(self._over))\n"
    @"                self._over.clear()\n"
    @"                self._over_len = 0\n"
    @"        def flush(self):\n"
    @"            return self._w.flush()\n"
    @"        def isatty(self):\n"
    @"            return False\n"
    @"        def writable(self):\n"
    @"            return True\n"
    @"        def readable(self):\n"
    @"            return False\n"
    @"        def seekable(self):\n"
    @"            return False\n"
    @"        def close(self):\n"
    @"            pass\n"
    @"        def __enter__(self):\n"
    @"            return self\n"
    @"        def __exit__(self, *_ocm_args):\n"
    @"            return False\n"
    @"        def __getattr__(self, _ocm_name):\n"
    @"            if _ocm_name.startswith('_'):\n"
    @"                raise AttributeError(_ocm_name)\n"
    @"            return getattr(self._w, _ocm_name)\n"
    @"    _ocm_out = sys.stdout\n"
    @"    _ocm_err = sys.stderr\n"
    @"    _ocm_restorers.append(lambda: _ocm_restore_attr(sys, 'stdout', _ocm_out))\n"
    @"    _ocm_restorers.append(lambda: _ocm_restore_attr(sys, 'stderr', _ocm_err))\n"
    @"    _ocm_cap_out = _OCMCap(_ocm_out)\n"
    @"    _ocm_cap_err = _OCMCap(_ocm_err)\n"
    @"    sys.stdout = _ocm_cap_out\n"
    @"    sys.stderr = _ocm_cap_err\n"
    @"    # Fresh __main__: nothing from a previous run (nor from this one) leaks into the next.\n"
    @"    _ocm_main = types.ModuleType('__main__')\n"
    @"    _ocm_main.__package__ = None\n"
    @"    _ocm_main.__spec__ = None\n"
    @"    _ocm_main.__loader__ = None\n"
    @"%@"
    @"    _ocm_saved_main = sys.modules.get('__main__')\n"
    @"    _ocm_restorers.append(lambda: sys.modules.__setitem__('__main__', _ocm_saved_main))\n"
    @"    sys.modules['__main__'] = _ocm_main\n"
    @"    try:\n"
    @"        exec(compile(%@, %@, 'exec', optimize=%d, dont_inherit=True), _ocm_main.__dict__)\n"
    @"    except SystemExit as _ocm_e:\n"
    @"        _ocm_finish_caps()\n"
    @"        _ocm_arg = _ocm_e.code\n"
    @"        if _ocm_arg is None:\n"
    @"            _ocm_exit = 0\n"
    @"        elif isinstance(_ocm_arg, int):\n"
    @"            _ocm_exit = _ocm_arg %% 256\n"
    @"        else:\n"
    @"            try:\n"
    @"                _ocm_text = _ocm_arg if isinstance(_ocm_arg, str) else str(_ocm_arg)\n"
    @"                sys.stderr.write(_ocm_text)\n"
    @"                if not _ocm_text.endswith('\\n'):\n"
    @"                    sys.stderr.write('\\n')\n"
    @"            except BaseException:\n"
    @"                pass\n"
    @"            _ocm_exit = 1\n"
    @"    except BaseException as _ocm_e:\n"
    @"        _ocm_finish_caps()\n"
    @"        if isinstance(_ocm_e, KeyboardInterrupt):\n"
    @"            _ocm_interrupted = 1\n"
    @"        _ocm_tb = getattr(_ocm_e, '__traceback__', None)\n"
    @"        try:\n"
    @"            # Drop this frame so the traceback starts at the user's own code; with -m skip runpy's\n"
    @"            # internal frames as well.\n"
    @"            if _ocm_tb is not None:\n"
    @"                _ocm_tb = _ocm_tb.tb_next\n"
    @"            while _ocm_tb is not None and _ocm_tb.tb_frame.f_code.co_filename in ('<runpy>', '<frozen runpy>'):\n"
    @"                _ocm_tb = _ocm_tb.tb_next\n"
    @"            _ocm_e.__traceback__ = _ocm_tb\n"
    @"            traceback.print_exception(_ocm_e)\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"        _ocm_exit = 1\n"
    @"    else:\n"
    @"        _ocm_exit = 0\n"
    @"    finally:\n"
    @"        sys.modules['__main__'] = _ocm_saved_main\n"
    @"except BaseException as _ocm_e:\n"
    @"    # Bootstrap-level failure, or a cancel that landed before the user code started. It must never\n"
    @"    # escape: PyRun_SimpleString would print it, and an escaping SystemExit would end the process.\n"
    @"    _ocm_finish_caps()\n"
    @"    if isinstance(_ocm_e, KeyboardInterrupt):\n"
    @"        _ocm_interrupted = 1\n"
    @"        try:\n"
    @"            sys.stderr.write('KeyboardInterrupt\\n')\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"    else:\n"
    @"        try:\n"
    @"            traceback.print_exception(_ocm_e)\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"    _ocm_exit = 1\n"
    @"finally:\n"
    @"    try:\n"
    @"        _ocm_restore_all()\n"
    @"    except BaseException:\n"
    @"        pass\n"
    @"    try:\n"
    @"        # Even if a restore step above was skipped, the next run must not inherit the user's module.\n"
    @"        if sys.modules.get('__main__') is not _ocm_self:\n"
    @"            sys.modules['__main__'] = _ocm_self\n"
    @"    except BaseException:\n"
    @"        pass\n"
    @"    _ocm_finish_caps()\n"
    @"    # A late cancel still pending on this thread state must surface here, not in the next run.\n"
    @"    try:\n"
    @"        for _ocm_i in range(2):\n"
    @"            pass\n"
    @"    except KeyboardInterrupt:\n"
    @"        _ocm_interrupted = 1\n"
    @"        _ocm_exit = 1\n"
    @"        try:\n"
    @"            sys.stderr.write('KeyboardInterrupt\\n')\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"    for _ocm_s in (_ocm_out, _ocm_err):\n"
    @"        try:\n"
    @"            _ocm_s.flush()\n"
    @"        except BaseException:\n"
    @"            pass\n"
    @"    # Drop the references to this run's capture streams.\n"
    @"    _ocm_out = _ocm_err = _ocm_cap_out = _ocm_cap_err = None\n"
    @"    try:\n"
    @"        gc.collect()\n"
    @"    except BaseException:\n"
    @"        pass\n"
    @"    _ocm_self._ocm_exit = _ocm_exit\n"
    @"    _ocm_self._ocm_interrupted = _ocm_interrupted\n";

static NSString *bootstrapSource(OCMPyCommand *cmd, NSString *source, NSString *filename, NSString *path0,
                                  NSString *input) {
    // For -m CPython leaves the module name out of sys.argv; runpy replaces argv[0] with the module file.
    NSString *argv0 = cmd.script ?: (cmd.code ? @"-c" : @"-m");
    NSMutableArray<NSString *> *argv = [NSMutableArray arrayWithObject:argv0];
    [argv addObjectsFromArray:cmd.scriptArgs];
    NSMutableArray<NSString *> *warnOptions = [cmd.warnOptions mutableCopy];
    if (cmd.bytesWarning) [warnOptions addObject:@"default::BytesWarning"];

    NSString *fileLines = @"";
    if (cmd.script) {
        fileLines = [NSString stringWithFormat:@"    _ocm_main.__file__ = %@\n    _ocm_main.__cached__ = None\n", pyLiteral(filename)];
    }
    if (input) {
        // What a pipe into the script carries: its standard input until it reads past the text.
        fileLines = [fileLines stringByAppendingFormat:
                     @"    import io\n"
                     @"    _ocm_restorers.append(lambda _c=sys.stdin: _ocm_restore_attr(sys, 'stdin', _c))\n"
                     @"    sys.stdin = io.StringIO(%@)\n", pyLiteral(input)];
    }
    return [NSString stringWithFormat:kOCMPythonBootstrap,
            cmd.noBytecode ? @"True" : @"False",
            pyList(argv),
            path0 ? pyLiteral(path0) : @"None",
            pyList(warnOptions),
            pyList(cmd.xOptions),
            @(kOCMPythonSocketTimeout),
            (int)kOCMPythonTailBytes,
            kOCMPythonCaptureChars,
            fileLines,
            pyLiteral(source),
            pyLiteral(filename),
            cmd.optimize];
}

// ---------------------------------------------------------------------------
// Capture file
// ---------------------------------------------------------------------------
// Decodes a chunk that may have been cut in the middle of a UTF-8 sequence: for a tail chunk drop
// leading bytes, for a head chunk drop trailing bytes. Latin-1 is the lossless last resort.
static NSString *decodeChunk(NSData *data, BOOL fromEnd) {
    if (data.length == 0) return @"";
    const char *bytes = data.bytes;
    for (NSUInteger drop = 0; drop <= 3 && data.length > drop; drop++) {
        NSUInteger offset = fromEnd ? drop : 0;
        NSString *text = [[NSString alloc] initWithBytes:bytes + offset length:(data.length - drop) encoding:NSUTF8StringEncoding];
        if (text) return text;
    }
    return [[NSString alloc] initWithBytes:bytes length:data.length encoding:NSISOLatin1StringEncoding] ?: @"";
}

static NSString *readCapture(NSString *path) {
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
    if (size <= kOCMPythonHeadBytes + kOCMPythonTailBytes) {
        return decodeChunk([NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil], NO);
    }
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return @"";
    NSData *head = [handle readDataOfLength:(NSUInteger)kOCMPythonHeadBytes];
    [handle seekToFileOffset:size - kOCMPythonTailBytes];
    NSData *tail = [handle readDataToEndOfFile];
    [handle closeFile];
    return [[decodeChunk(head, NO) stringByAppendingString:kOCMPythonTruncated]
            stringByAppendingString:[@"\n" stringByAppendingString:decodeChunk(tail, YES)]];
}

// ---------------------------------------------------------------------------
// Loading and initialising CPython (interpreter thread only)
// ---------------------------------------------------------------------------
// Names of the C API entries that dlsym did not find, for the log.
static NSString *pythonMissingSymbols(void) {
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    void *entries[][2] = {
        {(void *)&pSetHome, (void *)"Py_SetPythonHome"},
        {(void *)&pSetProgram, (void *)"Py_SetProgramName"},
        {(void *)&pInitEx, (void *)"Py_InitializeEx"},
        {(void *)&pIsInit, (void *)"Py_IsInitialized"},
        {(void *)&pVersion, (void *)"Py_GetVersion"},
        {(void *)&pRunString, (void *)"PyRun_SimpleString"},
        {(void *)&pErrOccurred, (void *)"PyErr_Occurred"},
        {(void *)&pErrClear, (void *)"PyErr_Clear"},
        {(void *)&pDecode, (void *)"Py_DecodeLocale"},
        {(void *)&pFileFromFd, (void *)"PyFile_FromFd"},
        {(void *)&pSysSetObject, (void *)"PySys_SetObject"},
        {(void *)&pSysGetObject, (void *)"PySys_GetObject"},
        {(void *)&pIncRef, (void *)"Py_IncRef"},
        {(void *)&pDecRef, (void *)"Py_DecRef"},
        {(void *)&pGILEnsure, (void *)"PyGILState_Ensure"},
        {(void *)&pGILRelease, (void *)"PyGILState_Release"},
        {(void *)&pSaveThread, (void *)"PyEval_SaveThread"},
        {(void *)&pGetThreadIdent, (void *)"PyThread_get_thread_ident"},
        {(void *)&pSetAsyncExc, (void *)"PyThreadState_SetAsyncExc"},
        {(void *)&pAddModule, (void *)"PyImport_AddModule"},
        {(void *)&pGetAttrString, (void *)"PyObject_GetAttrString"},
        {(void *)&pLongAsLong, (void *)"PyLong_AsLong"},
        {(void *)&pImportModule, (void *)"PyImport_ImportModule"},
        {(void *)&pCallMethod, (void *)"PyObject_CallMethod"},
    };
    for (NSUInteger i = 0; i < sizeof(entries) / sizeof(entries[0]); i++) {
        if (*(void **)entries[i][0] == NULL) [missing addObject:@((const char *)entries[i][1])];
    }
    return missing.count ? [missing componentsJoinedByString:@", "] : @"none";
}

static NSString *loadPython(void) {
    if (gHandle) return nil;
    NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"Python.framework/Python"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/Python.framework/Python"];
    }
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        return @"python3: framework не найден в бандле";
    }

    OCMLog(@"python", [NSString stringWithFormat:@"loading runtime: %@", path]);
    gHandle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (gHandle) OCMLog(@"python", @"runtime loaded");
    if (!gHandle) {
        const char *err = dlerror();
        OCMLog(@"python", [NSString stringWithFormat:@"runtime failed to load from %@: %s",
                           path, err ? err : "unknown"]);
        return [NSString stringWithFormat:@"python3: не удалось загрузить рантайм: %s", err ? err : "unknown"];
    }

    pSetHome = (PySetHomeFn)symbol("Py_SetPythonHome");
    pSetProgram = (PySetProgramFn)symbol("Py_SetProgramName");
    pInitEx = (PyInitExFn)symbol("Py_InitializeEx");
    pIsInit = (PyIsInitFn)symbol("Py_IsInitialized");
    pVersion = (PyVersionFn)symbol("Py_GetVersion");
    pRunString = (PyRunStringFn)symbol("PyRun_SimpleString");
    pErrOccurred = (PyErrOccurredFn)symbol("PyErr_Occurred");
    pErrClear = (PyErrClearFn)symbol("PyErr_Clear");
    pDecode = (PyDecodeLocaleFn)symbol("Py_DecodeLocale");
    pFileFromFd = (PyFileFromFdFn)symbol("PyFile_FromFd");
    pSysSetObject = (PySysSetObjectFn)symbol("PySys_SetObject");
    pSysGetObject = (PySysGetObjectFn)symbol("PySys_GetObject");
    pIncRef = (PyIncRefFn)symbol("Py_IncRef");
    pDecRef = (PyDecRefFn)symbol("Py_DecRef");
    pGILEnsure = (PyGILStateEnsureFn)symbol("PyGILState_Ensure");
    pGILRelease = (PyGILStateReleaseFn)symbol("PyGILState_Release");
    pSaveThread = (PyEvalSaveThreadFn)symbol("PyEval_SaveThread");
    pGetThreadIdent = (PyThreadGetIdentFn)symbol("PyThread_get_thread_ident");
    pSetAsyncExc = (PyThreadStateSetAsyncExcFn)symbol("PyThreadState_SetAsyncExc");
    pAddModule = (PyImportAddModuleFn)symbol("PyImport_AddModule");
    pGetAttrString = (PyObjectGetAttrStringFn)symbol("PyObject_GetAttrString");
    pLongAsLong = (PyLongAsLongFn)symbol("PyLong_AsLong");
    pImportModule = (PyImportModuleFn)symbol("PyImport_ImportModule");
    pCallMethod = (PyObjectCallMethodFn)symbol("PyObject_CallMethod");

    if (!pSetHome || !pInitEx || !pIsInit || !pVersion || !pRunString || !pErrOccurred || !pErrClear ||
        !pDecode || !pFileFromFd || !pSysSetObject || !pSysGetObject || !pIncRef || !pDecRef ||
        !pGILEnsure || !pGILRelease || !pSaveThread || !pGetThreadIdent || !pSetAsyncExc ||
        !pAddModule || !pGetAttrString || !pLongAsLong || !pImportModule || !pCallMethod) {
        OCMLog(@"python", [NSString stringWithFormat:@"runtime loaded, but C API symbols are missing: %@",
                           pythonMissingSymbols()]);
        dlclose(gHandle);
        gHandle = NULL;
        return @"python3: в рантайме нет нужных C API";
    }
    return nil;
}

// Path of the bundled Mozilla CA bundle (Resources/cacert.pem). The bundled _ssl module is built
// with OPENSSLDIR=/etc/ssl, which does not exist on iOS, and iOS has no public API that lists the
// system roots, so without this file every HTTPS request from Python would fail with
// CERTIFICATE_VERIFY_FAILED. Returns nil when the resource is missing from the bundle.
static NSString *bundledTrustBundle(void) {
    return [NSBundle.mainBundle pathForResource:@"cacert" ofType:@"pem"];
}

// Runs once, on the interpreter thread. On success the calling thread holds the GIL and gReady is
// set; the caller releases the GIL right afterwards.
static NSString *initializePython(void) {
    if (gReady) return nil;
    if (gLoadError) return gLoadError;

    NSString *home = [NSBundle.mainBundle.resourceURL.path stringByAppendingPathComponent:@"python"];
    NSString *lib = [home stringByAppendingPathComponent:@"lib/python3.13"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:[lib stringByAppendingPathComponent:@"os.py"]]) {
        gLoadError = @"python3: стандартная библиотека не встроена";
        OCMLog(@"python", [NSString stringWithFormat:@"interpreter not started: %@ (looked in %@)", gLoadError, lib]);
        return gLoadError;
    }

    NSString *loadError = loadPython();
    if (loadError) { gLoadError = loadError; return gLoadError; }

    setenv("PYTHONHOME", home.fileSystemRepresentation, 1);
    setenv("PYTHONPATH", lib.fileSystemRepresentation, 1);
    setenv("PYTHONIOENCODING", "utf-8", 1);
    // The bundle is read-only: without a cache prefix every launch parses and compiles the
    // stdlib again. The cache lives in Caches, so iOS may purge it and it is simply rebuilt.
    NSString *pycache = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES)
                            .firstObject stringByAppendingPathComponent:@"ocm-pycache"];
    setenv("PYTHONPYCACHEPREFIX", pycache.fileSystemRepresentation, 1);
    // The bundle's site-packages is read-only on a device and iOS disables user-site by
    // default (`site.ENABLE_USER_SITE == False`), so pip installs into a writable folder
    // in Application Support via PIP_TARGET.
    NSString *appSupport = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    NSString *userSite = [appSupport stringByAppendingPathComponent:@"OpenCodeAgent/python-site"];
    [[NSFileManager defaultManager] createDirectoryAtPath:userSite withIntermediateDirectories:YES attributes:nil error:nil];
    setenv("PIP_TARGET", userSite.fileSystemRepresentation, 1);
    unsetenv("PIP_USER");

    wchar_t *whome = pDecode(home.fileSystemRepresentation, NULL);
    wchar_t *wprog = pDecode("python3", NULL);
    if (!whome || !wprog) {
        gLoadError = @"python3: не удалось закодировать путь";
        OCMLog(@"python", [NSString stringWithFormat:@"interpreter not started: %@ (home %@)", gLoadError, home]);
        return gLoadError;
    }
    // Py_SetPythonHome / Py_SetProgramName keep these pointers: they are deliberately never freed.
    // Both setters are deprecated since 3.11 in favour of PyConfig but still supported in 3.13.
    pSetHome(whome);
    if (pSetProgram) pSetProgram(wprog);

    OCMLog(@"python", [NSString stringWithFormat:@"initialising CPython (home %@, path %@)", home, lib]);
    pInitEx(0);
    OCMLog(@"python", @"CPython initialised");
    if (!pIsInit()) {
        gLoadError = @"python3: Py_InitializeEx завершился неудачно";
        OCMLog(@"python", [NSString stringWithFormat:@"interpreter not started: %@", gLoadError]);
        return gLoadError;
    }

    // Must happen before any script imports ssl: _ssl reads SSL_CERT_FILE when a context is created.
    NSString *pem = bundledTrustBundle();
    if (pem) setenv("SSL_CERT_FILE", pem.fileSystemRepresentation, 1);

    // Kept for the lifetime of the process; the helper passes it to PyThreadState_SetAsyncExc().
    // PyImport_ImportModule() returns a new reference, as does PyObject_GetAttrString().
    void *builtinsModule = pImportModule("builtins");
    if (builtinsModule) {
        gKeyboardInterrupt = pGetAttrString(builtinsModule, "KeyboardInterrupt");
        pDecRef(builtinsModule);
    }
    pErrClear();

    // Static CPython compiles stdlib extension modules into Python.framework.
    // The writable PIP_TARGET directory is on sys.path from the start, so a package
    // pip installs is importable in this interpreter at once, without a restart.
    NSString *bootstrap = [NSString stringWithFormat:
        @"import site, sys\nfor _p in [%@, %@]:\n    if _p not in sys.path:\n        sys.path.insert(0, _p)\n"
        "_us = %@\nif _us not in sys.path:\n    sys.path.append(_us)\nsys.argv = ['python3']\n",
        pyLiteral(lib), pyLiteral([lib stringByAppendingPathComponent:@"site-packages"]), pyLiteral(userSite)];
    if (pRunString(bootstrap.UTF8String) != 0) {
        pErrClear();
        gLoadError = @"python3: не удалось подготовить sys.path";
        OCMLog(@"python", [NSString stringWithFormat:@"interpreter not started: %@ (lib %@)", gLoadError, lib]);
        return gLoadError;
    }
    pErrClear();
    long builtinCount = 0;
    void *sysModule = pImportModule("sys");
    if (sysModule) {
        void *builtinNames = pGetAttrString(sysModule, "builtin_module_names");
        if (builtinNames) {
            void *lenVal = pCallMethod(builtinNames, "__len__", NULL);
            if (lenVal) {
                builtinCount = pLongAsLong(lenVal);
                pDecRef(lenVal);
            }
            pDecRef(builtinNames);
        }
        pDecRef(sysModule);
    }
    pErrClear();
    gReady = YES;
    OCMLog(@"python", [NSString stringWithFormat:@"bootstrap done, interpreter ready (builtin_module_names=%ld)", builtinCount]);
    return nil;
}

// ---------------------------------------------------------------------------
// Interpreter thread
// ---------------------------------------------------------------------------
static long readLongAttribute(void *object, const char *name, long fallback) {
    if (!object) return fallback;
    void *value = pGetAttrString(object, name);
    if (!value) { pErrClear(); return fallback; }
    long result = pLongAsLong(value);
    pDecRef(value);
    if (result == -1 && pErrOccurred && pErrOccurred()) { pErrClear(); return fallback; }
    return result;
}

// Interpreter thread only. Every exit path funnels through the single cleanup block.
static NSString *runJob(NSString *command, NSString *cwd, NSString *input, int *exitOut) {
    OCMPyCommand *cmd = nil;
    NSString *result = @"";
    NSString *workDir = nil;
    NSString *source = nil;
    NSString *filename = nil;
    NSString *path0 = nil;
    NSString *resolved = nil;
    NSString *readMessage = nil;
    NSString *bootstrap = nil;
    NSString *capturePath = nil;
    NSError *readError = nil;
    void *stream = NULL;
    void *oldOut = NULL;
    void *oldErr = NULL;
    void *flushed = NULL;
    void *mainModule = NULL;
    int code = 1;
    int captureFd = -1;
    int rc = 0;
    int gilState = 0;
    long exitCode = 1;
    long interrupted = 0;
    BOOL haveGil = NO;
    BOOL restoreCwd = NO;
    BOOL isDirectory = NO;
    BOOL isDir = NO;
    BOOL interruptedByCancel = NO;
    char previousCwd[PATH_MAX];

    *exitOut = 1;
    cmd = parsePythonCommand(command ?: @"");
    if (cmd.action != OCMPyActionRun) {
        *exitOut = cmd.exitCode;
        return cmd.message ?: @"";
    }
    if (!gReady) {
        OCMLog(@"python", [NSString stringWithFormat:@"run refused, runtime unavailable: %@", gLoadError ?: @"python3: рантайм недоступен"]);
        return [(gLoadError ?: @"python3: рантайм недоступен") stringByAppendingString:@"\n"];
    }

    // ---- preparation: plain Foundation / POSIX, no GIL needed ----
    workDir = cwd.length ? cwd : @"/";
    if (![[NSFileManager defaultManager] fileExistsAtPath:workDir isDirectory:&isDirectory] || !isDirectory) {
        result = [NSString stringWithFormat:@"python3: no such directory: %@\n", workDir];
        goto cleanup;
    }
    if (!getcwd(previousCwd, sizeof(previousCwd))) {
        result = [NSString stringWithFormat:@"python3: cannot determine the current directory: %s\n", strerror(errno)];
        goto cleanup;
    }
    // The caller's cwd is the process cwd for the duration of the run and is restored below.
    if (chdir(workDir.fileSystemRepresentation) != 0) {
        result = [NSString stringWithFormat:@"python3: can't change working directory to '%@': %s\n", workDir, strerror(errno)];
        goto cleanup;
    }
    restoreCwd = YES;

    if (cmd.code) {
        source = cmd.code;
        filename = @"<string>";
        path0 = @"";
    } else if (cmd.module) {
        // runpy re-raises "module not found" as a bare ImportError, so locate the module first to
        // report it the way CPython does (one line, no traceback) instead of from inside run_module().
        source = [NSString stringWithFormat:
            @"import sys, runpy\n"
            @"_ocm_name = %@\n"
            @"if hasattr(runpy, '_get_module_details'):\n"
            @"    try:\n"
            @"        runpy._get_module_details(_ocm_name)\n"
            @"    except BaseException as _ocm_e:\n"
            @"        sys.stderr.write('python3: ' + str(_ocm_e) + '\\n')\n"
            @"        raise SystemExit(1) from None\n"
            @"runpy.run_module(_ocm_name, run_name='__main__', alter_sys=True)\n",
            pyLiteral(cmd.module)];
        filename = @"<runpy>";
        path0 = workDir;
    } else if (cmd.script) {
        if ([cmd.script isEqualToString:@"-"]) {
            result = kOCMPythonNoScript;
            code = 1;
            goto cleanup;
        }
        resolved = cmd.script.isAbsolutePath ? cmd.script : [workDir stringByAppendingPathComponent:cmd.script];
        if (cmd.script.length == 0 ||
            ![[NSFileManager defaultManager] fileExistsAtPath:resolved isDirectory:&isDir]) {
            result = [NSString stringWithFormat:@"python3: can't open file '%@': No such file or directory\n", cmd.script];
            code = 2;
            goto cleanup;
        }
        if (isDir) {
            result = [NSString stringWithFormat:@"python3: can't open file '%@': Is a directory\n", cmd.script];
            code = 2;
            goto cleanup;
        }
        source = [NSString stringWithContentsOfFile:resolved encoding:NSUTF8StringEncoding error:&readError];
        if (!source) {
            readMessage = readError.localizedDescription.length ? readError.localizedDescription : @"decode error";
            result = [NSString stringWithFormat:@"python3: can't open file '%@': %@\n", cmd.script, readMessage];
            code = 2;
            goto cleanup;
        }
        if (cmd.skipFirstLine) {
            NSRange newline = [source rangeOfString:@"\n"];
            source = newline.location == NSNotFound ? @"" : [source substringFromIndex:newline.location + 1];
        }
        // compile() rejects a byte-order mark inside a str; CPython's tokenizer strips it from files.
        unichar byteOrderMark = 0xFEFF;
        if ([source hasPrefix:[NSString stringWithCharacters:&byteOrderMark length:1]]) {
            source = [source substringFromIndex:1];
        }
        filename = resolved;
        path0 = [resolved stringByDeletingLastPathComponent];
    } else {
        result = kOCMPythonNoScript;
        goto cleanup;
    }
    if (cmd.safePath) path0 = nil;   // -P / -I

    capturePath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                   [NSString stringWithFormat:@"ocm-py-%@.txt", NSUUID.UUID.UUIDString]];
    captureFd = open(capturePath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
    NSLog(@"[fd] python captureFd=%d", captureFd);
    if (captureFd < 0) {
        capturePath = nil;
        result = [NSString stringWithFormat:@"python3: cannot create output file: %s\n", strerror(errno)];
        goto cleanup;
    }

    // ---- CPython: from here on the GIL is held on the interpreter thread ----
    gilState = pGILEnsure();
    haveGil = YES;
    pErrClear();

    // Announce the job to the cancellation helper. A cancel requested before this point belonged
    // to an earlier job (or to nothing) and is consumed here.
    gRunThreadIdent = pGetThreadIdent();
    atomic_store(&gJobGeneration, atomic_load(&gJobGeneration) + 1u);
    atomic_store(&gCancelRequested, 0);
    atomic_store(&gCancelDelivered, 0);
    atomic_store(&gRunning, 1);

    stream = pFileFromFd(captureFd, "ocm-python", "w", cmd.unbuffered ? 1 : -1, "utf-8", "strict", NULL, 0);
    if (!stream) {
        pErrClear();
        result = @"python3: cannot create Python stream\n";
        goto cleanup;
    }
    oldOut = pSysGetObject("stdout");
    oldErr = pSysGetObject("stderr");
    if (oldOut) pIncRef(oldOut);
    if (oldErr) pIncRef(oldErr);
    pSysSetObject("stdout", stream);
    pSysSetObject("stderr", stream);

    bootstrap = bootstrapSource(cmd, source, filename, path0, input);
    rc = pRunString(bootstrap.UTF8String);

    // Last moment at which the helper may inject: from here to PyGILState_Release() this thread
    // holds the GIL without interruption, so nothing can be planted into the next job.
    atomic_store(&gRunning, 0);
    gRunThreadIdent = 0;
    interruptedByCancel = atomic_load(&gCancelDelivered) != 0;

    if (rc == 0) {
        mainModule = pAddModule("__main__");
        exitCode = readLongAttribute(mainModule, "_ocm_exit", 1);
        interrupted = readLongAttribute(mainModule, "_ocm_interrupted", 0);
    }
    code = (exitCode >= 0 && exitCode <= 255) ? (int)exitCode : 1;
    if (interruptedByCancel && (rc != 0 || interrupted != 0)) code = 130;

    // Flush the capture stream itself: the bootstrap does too, but a dying script may not get there.
    flushed = pCallMethod(stream, "flush", NULL);
    if (flushed) pDecRef(flushed);
    pErrClear();

cleanup:
    if (haveGil) {
        if (stream || oldOut || oldErr) {
            pSysSetObject("stdout", oldOut);
            pSysSetObject("stderr", oldErr);
            if (oldOut) pDecRef(oldOut);
            if (oldErr) pDecRef(oldErr);
            if (stream) pDecRef(stream);
        }
        // A pending cancel must never leak into the next job, and no exception may survive the run.
        atomic_store(&gRunning, 0);
        gRunThreadIdent = 0;
        atomic_store(&gCancelRequested, 0);
        atomic_store(&gCancelDelivered, 0);
        pErrClear();
        pGILRelease(gilState);
        haveGil = NO;
    }
    if (captureFd >= 0) { NSLog(@"[fd] python closing captureFd=%d", captureFd); close(captureFd); }
    if (capturePath) {
        if (result.length == 0) result = readCapture(capturePath);
        [[NSFileManager defaultManager] removeItemAtPath:capturePath error:nil];
    }
    if (restoreCwd) chdir(previousCwd);
    *exitOut = code;
    // Everything above that bailed out before the interpreter ran leaves stream NULL: those are
    // the runs that never started, as opposed to scripts that merely failed.
    if (stream == NULL && gReady && cmd.action == OCMPyActionRun) {
        OCMLog(@"python", [NSString stringWithFormat:@"run did not start (exit %d): %@ | %@",
                           code, result, OCMLogClip(command, 200)]);
    }
    return result;
}

static void *interpreterMain(void *argument) {
    (void)argument;
    @autoreleasepool {
        pthread_setname_np("ocm-python");
        initializePython();   // leaves the GIL held on success
        if (gReady) {
            // Hand the GIL back: CPython is only touched again inside jobs.
            pSaveThread();
        }
        dispatch_semaphore_signal(gInitDone);
    }
    for (;;) {
        pthread_mutex_lock(&gJobMutex);
        while (gJobHead == nil) pthread_cond_wait(&gJobCond, &gJobMutex);
        OCMJob *job = gJobHead;
        gJobHead = job.next;
        if (gJobHead == nil) gJobTail = nil;
        pthread_mutex_unlock(&gJobMutex);
        @autoreleasepool {
            int code = 1;
            OCMLog(@"python", [NSString stringWithFormat:@"job started: %@", OCMLogClip(job.command, 200)]);
            NSString *result = runJob(job.command, job.cwd, job.input, &code);
            job.result = result ?: @"";
            job.exitCode = code;
            gExit = code;
            OCMLog(@"python", [NSString stringWithFormat:@"job finished with code %d", code]);
        }
        dispatch_semaphore_signal(job.done);
    }
    return NULL;
}

// Blocks until the interpreter thread made its one-time start-up attempt. Every caller goes
// through the same `dispatch_once`: the one that starts the thread waits for the outcome inside
// the block, a caller that arrives meanwhile waits for the block itself, and later callers find
// it finished. The semaphore is signalled once, by the interpreter thread, so it can only be
// waited for there: waited for on every call, it hung the second call for good.
static NSString *ensureInterpreter(void) {
    dispatch_once(&gInterpreterOnce, ^{
        gInitDone = dispatch_semaphore_create(0);
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        // CPython's C recursion limit assumes a desktop-sized stack.
        pthread_attr_setstacksize(&attributes, 8 * 1024 * 1024);
        pthread_t thread;
        int error = pthread_create(&thread, &attributes, interpreterMain, NULL);
        pthread_attr_destroy(&attributes);
        if (error != 0) {
            gLoadError = [NSString stringWithFormat:@"python3: не удалось запустить поток интерпретатора: %s", strerror(error)];
            OCMLog(@"python", [NSString stringWithFormat:@"interpreter thread not started: %@", gLoadError]);
            dispatch_semaphore_signal(gInitDone);
        } else {
            pthread_detach(thread);
        }
        dispatch_semaphore_wait(gInitDone, DISPATCH_TIME_FOREVER);
    });
    return gReady ? nil : (gLoadError ?: @"python3: рантайм недоступен");
}

// Runs on a GCD thread created by OCMPythonCancel(). Holding the GIL, it can safely inspect the
// job marks: they are only changed while the interpreter thread holds the GIL, so if the same
// generation is still running, gRunThreadIdent is exactly the thread executing the cancelled job.
static void injectInterrupt(unsigned generation) {
    if (!gReady) return;
    int gilState = pGILEnsure();
    unsigned long ident = gRunThreadIdent;
    if (atomic_load(&gRunning) && atomic_load(&gJobGeneration) == generation &&
        ident && gKeyboardInterrupt && !atomic_load(&gCancelDelivered)) {
        // PyThreadState_SetAsyncExc() matches tstate->thread_id, i.e. PyThread_get_thread_ident()
        // of the target thread. It does NOT accept PyThreadState_GetID(), which is the thread
        // state's synthetic unique id: passing that silently matches nothing.
        // Pure-Python code sees the exception at its next bytecode boundary.
        if (pSetAsyncExc(ident, gKeyboardInterrupt) == 1) {
            atomic_store(&gCancelDelivered, 1);
            OCMLog(@"python", @"cancel delivered: KeyboardInterrupt planted in the running script");
        }
    }
    pErrClear();
    pGILRelease(gilState);
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------
BOOL OCMPythonIsCommand(NSString *command) {
    NSArray<NSString *> *args = pySplit(command ?: @"");
    if (args.count == 0) return NO;
    NSString *first = args[0];
    if ([first isEqualToString:@"python"] || [first isEqualToString:@"python3"]) return YES;
    // python3.N -- any patch-level name of the interpreter that is actually embedded
    if ([first hasPrefix:@"python3."] && first.length > 8) {
        NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
        return [[first substringFromIndex:8] stringByTrimmingCharactersInSet:digits].length == 0;
    }
    return NO;
}

BOOL OCMPythonAvailable(void) {
    return ensureInterpreter() == nil;
}

int OCMPythonLastExit(void) { return gExit; }

void OCMPythonCancel(void) {
    // Thread-safe, any thread. The flag deduplicates helpers; the interpreter thread consumes it
    // when the job ends (or when the next job starts, if nothing was running).
    if (atomic_exchange(&gCancelRequested, 1)) return;
    unsigned generation = atomic_load(&gJobGeneration);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        injectInterrupt(generation);
    });
}

static NSString *runPythonJob(NSString *command, NSString *cwd, NSString *input) {
    // The work always happens on the interpreter thread, never on the caller's. A caller on the
    // main thread cannot deadlock (the main thread touches no CPython state), but it does block
    // until the script finishes, is cancelled or fails -- run this from a background thread.
    NSString *initError = ensureInterpreter();
    if (initError) {
        gExit = 1;
        OCMLog(@"python", [NSString stringWithFormat:@"run did not start, interpreter unavailable: %@ | %@",
                           initError, OCMLogClip(command, 200)]);
        return [initError stringByAppendingString:@"\n"];
    }
    OCMJob *job = [[OCMJob alloc] init];
    job.command = command ?: @"";
    job.cwd = cwd ?: @"";
    job.input = input;
    job.done = dispatch_semaphore_create(0);
    pthread_mutex_lock(&gJobMutex);
    if (gJobTail) gJobTail.next = job; else gJobHead = job;
    gJobTail = job;
    pthread_cond_signal(&gJobCond);
    pthread_mutex_unlock(&gJobMutex);
    dispatch_semaphore_wait(job.done, DISPATCH_TIME_FOREVER);
    return job.result ?: @"";
}

NSString *OCMPythonRun(NSString *command, NSString *cwd) {
    return runPythonJob(command, cwd, nil);
}

NSString *OCMPythonRunWithInput(NSString *command, NSString *cwd, NSString *input) {
    return runPythonJob(command, cwd, input);
}
