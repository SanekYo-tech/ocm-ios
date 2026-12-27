#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
capture.py -- record what REAL bash does for every script of the BashCorpus.

For each case of cases/NN-name.json the capture:

  1. creates a fresh temporary directory <tmp>/{work,home}
  2. writes the case's `files` into <tmp>/work (the working directory)
  3. runs
         env -i PATH=/usr/bin:/bin LC_ALL=C LANG=C TZ=UTC HOME=<tmp>/home TERM=dumb \
             <bash> --noprofile --norc [-O shopt ...] -c <script> bashcorpus <params...>
     with fd 0 connected to `stdin` (a regular file; /dev/null when empty),
     cwd = <tmp>/work.  A case may carry a `locale` (only the unicode category
     may): it replaces the value of LC_ALL and LANG.  A case may carry a `shopt`
     list: each name is enabled at startup with bash's -O option (a -c string is
     parsed in full before it runs, so parser-level options such as extglob or
     globstar cannot be enabled from inside the script).
  4. records stdout, stderr, the exit status (0-255; 128+signal when bash dies
     from a signal) and the regular text files left under <tmp>/work
     (`files_after`: files under 64 KB that are valid UTF-8; others are skipped
     with a warning)
  5. runs every case twice in fresh directories and requires identical results
  6. lints every case against the corpus constraints (ASCII outside the unicode
     category, <= 25 lines, no non-deterministic variables, allowed commands
     only -- see README.md), including a dynamic probe that re-runs the case
     with a PATH holding only the allowed external commands
  7. writes expected/NN-name.json

Exit status is non-zero when any case is non-deterministic, fails to run or
violates a constraint; the offending cases are printed.

Runs inside Docker (see Dockerfile) or directly on Linux/macOS with bash 5.2.

    python3 capture.py                 # regenerate everything under expected/
    python3 capture.py --only 05       # one category (file-name prefix)
    python3 capture.py --filter colon  # cases whose name contains "colon"
    python3 capture.py --digest out.txt# also write a human-readable digest
    python3 capture.py --check         # run everything, compare with expected/,
                                       # write nothing; non-zero on any difference
"""
from __future__ import print_function

import argparse
import hashlib
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from collections import OrderedDict

HERE = os.path.dirname(os.path.abspath(__file__))
CORPUS_ROOT = os.path.normpath(os.path.join(
    HERE, os.pardir, os.pardir, "Packages", "BashCore", "Tests", "Fixtures", "BashCorpus"))
CASES_DIR = os.path.join(CORPUS_ROOT, "cases")
EXPECTED_DIR = os.path.join(CORPUS_ROOT, "expected")

SHELL_NAME = "bashcorpus"
DEFAULT_PATH = "/usr/bin:/bin"
BASE_ENV = [("LC_ALL", "C"), ("LANG", "C"), ("TZ", "UTC"), ("TERM", "dumb")]
BASH_OPTIONS = ["--noprofile", "--norc", "-c"]

# External commands a script may use (POSIX behaviour only).
ALLOWED_EXTERNALS = [
    # the list of the corpus specification
    "cat", "sed", "awk", "sort", "uniq", "head", "tail", "wc", "grep", "tr", "cut",
    "printf", "seq", "tee", "env", "true", "false", "readlink", "basename", "dirname",
    "xargs", "join", "comm", "paste", "diff",
    # POSIX file utilities the specification itself relies on (touch, chmod, ln -s, ...)
    "touch", "mkdir", "rmdir", "rm", "mv", "cp", "ln", "chmod", "mkfifo",
    # allowed in restricted form only (the lint enforces `sleep 0`); `yes` for `yes | head`
    "sleep", "yes",
]

FILE_LIMIT = 64 * 1024          # bytes; larger files are not recorded
RUN_TIMEOUT = 20.0              # seconds per run
SETTLE_TIMEOUT = 5.0            # seconds to let redirected background writers finish

MAX_SCRIPT_LINES = 25
UNICODE_CATEGORY_PREFIX = "12-"


class CaseError(Exception):
    def __init__(self, kind, detail):
        Exception.__init__(self, "%s: %s" % (kind, detail))
        self.kind = kind
        self.detail = detail


# --------------------------------------------------------------------------
# loading, validation, static lint
# --------------------------------------------------------------------------

# word characters that may not precede a command name (so that "update" is not "date")
_NOT_CMD = r"(?<![\w\"$\-/{])"
FORBIDDEN = [
    (r"\$RANDOM\b|\$\{RANDOM\b|(?<![\w$])RANDOM\s*=", "uses RANDOM"),
    (r"\bSRANDOM\b", "uses SRANDOM"),
    (r"\$SECONDS\b|\$\{SECONDS\b", "uses SECONDS"),
    (r"\$LINENO\b|\$\{LINENO\b|\bBASH_LINENO\b", "uses LINENO"),
    (r"\bHISTCMD\b", "uses HISTCMD"),
    (r"\bBASHPID\b", "uses BASHPID"),
    (_NOT_CMD + r"date\s", "runs date"),
    (r"\bulimit\b", "uses ulimit"),
    (r"%\(", "uses printf %(...) time formats"),
    (r"(?<![\w\"$\-/{])ls(\s|$)", "runs ls"),
    (r"(?<![\w\"$\-/{])od(\s|$)", "runs od"),
    (r"(?<![\w\"$\-/{])stat(\s|$)", "runs stat"),
    (r"(?<![\w\"$\-/{])ps(\s|$)", "runs ps"),
    (r"(?<![\w\"$\-/{])times(\s|$)", "runs times"),
    (r"(?<![\w\"$\-/{])sleep\s+(0(?![\w.])|[^\s;&|)]*)", "uses sleep (only `sleep 0` is allowed)"),
    (r"\bread\b(?:(?![\n;|&]).)*?(?<!\w)-[a-zA-Z]*t[a-zA-Z]*(?=\s|$)", "uses read -t"),
    (r"\bcd\s+[/~]", "cd outside the working directory"),
    (r"\bcd\s+\"?\$HOME", "cd outside the working directory"),
]


def lint_script(script):
    """Return a list of constraint violations (strings) for a script text."""
    problems = []
    for pattern, why in FORBIDDEN:
        if why.startswith("uses sleep"):
            for m in re.finditer(pattern, script):
                if m.group(1) != "0":
                    problems.append(why)
                    break
            continue
        if re.search(pattern, script):
            problems.append(why)
    for m in re.finditer(r"\$\$", script):
        before = script[max(0, m.start() - 24):m.start()]
        if not re.search(r"(kill\s+(-\w+\s+)?|-n\s+|-z\s+|\[\[\s*)$", before):
            problems.append("prints or compares $$")
            break
    for m in re.finditer(r"\$!", script):
        before = script[max(0, m.start() - 12):m.start()]
        if not re.search(r"(wait|kill)\s+$", before):
            problems.append("prints or compares $!")
            break
    return problems


def _check_ascii(label, text, problems):
    try:
        text.encode("ascii")
    except UnicodeEncodeError:
        problems.append("%s is not ASCII (only the unicode category may be)" % label)


def _validate_rel_path(label, rel, problems):
    if not rel or rel.startswith("/") or "\\" in rel or ":" in rel:
        problems.append("%s: bad path %r" % (label, rel))
        return
    for part in rel.split("/"):
        if part in ("", ".", ".."):
            problems.append("%s: bad path %r" % (label, rel))
            return


def normalize_case(raw, index, ascii_only):
    """Validate one case object and fill the defaults; raise ValueError."""
    label = "case #%d" % (index + 1)
    if not isinstance(raw, dict):
        raise ValueError("%s: not an object" % label)
    allowed = {"name", "script", "stdin", "files", "env", "params", "locale", "shopt"}
    unknown = sorted(set(raw) - allowed)
    if unknown:
        raise ValueError("%s: unknown key(s) %s" % (label, ", ".join(unknown)))
    name = raw.get("name")
    if not isinstance(name, str) or not re.match(r"^[A-Za-z0-9_]+$", name):
        raise ValueError("%s: bad name %r" % (label, name))
    label = name
    problems = []

    def text(key, default):
        value = raw.get(key, default)
        if not isinstance(value, str):
            problems.append("%s must be a string" % key)
            return default
        if "\x00" in value:
            problems.append("%s contains a NUL byte" % key)
        if ascii_only:
            _check_ascii(key, value, problems)
        return value

    script = text("script", "")
    stdin = text("stdin", "")
    locale = raw.get("locale")
    if locale is not None:
        if not isinstance(locale, str) or not re.match(r"^[A-Za-z0-9_.@-]+$", locale):
            problems.append("bad locale %r" % (locale,))
            locale = None
    if not script:
        problems.append("empty script")
    if script.count("\n") + (0 if script.endswith("\n") else 1) > MAX_SCRIPT_LINES:
        problems.append("script longer than %d lines" % MAX_SCRIPT_LINES)
    problems.extend(lint_script(script))

    files = OrderedDict()
    for key, value in sorted((raw.get("files") or {}).items()):
        if not isinstance(key, str) or not isinstance(value, str):
            problems.append("files must map strings to strings")
            continue
        _validate_rel_path("files", key, problems)
        if ascii_only:
            _check_ascii("files[%s]" % key, value, problems)
            if not all(ord(c) < 128 for c in key):
                problems.append("files[%s]: name is not ASCII" % key)
        if "\x00" in value:
            problems.append("files[%s] contains a NUL byte" % key)
        files[key] = value
    env = OrderedDict()
    for key, value in sorted((raw.get("env") or {}).items()):
        if not isinstance(key, str) or not isinstance(value, str) or "=" in key:
            problems.append("env must map names to strings")
            continue
        if key in ("PATH", "HOME", "LC_ALL", "LANG", "TZ", "TERM"):
            problems.append("env must not override the fixed variable %s" % key)
        if ascii_only:
            _check_ascii("env[%s]" % key, key, problems)
            _check_ascii("env[%s]" % key, value, problems)
        env[key] = value
    params = []
    for value in (raw.get("params") or []):
        if not isinstance(value, str):
            problems.append("params must be strings")
            continue
        if ascii_only:
            _check_ascii("params", value, problems)
        if "\x00" in value:
            problems.append("params contains a NUL byte")
        params.append(value)
    shopt = []
    for value in (raw.get("shopt") or []):
        # shell options enabled at startup (bash -O name): a `-c` string is parsed in
        # full before it runs, so `shopt -s extglob` inside the script comes too late
        # for parser-level patterns (case, pathname expansion).
        if not isinstance(value, str) or not re.match(r"^[a-z]+$", value):
            problems.append("shopt must be a list of shell option names")
            continue
        if value in shopt:
            continue
        shopt.append(value)
    if problems:
        raise ValueError("%s: %s" % (label, "; ".join(problems)))

    case = OrderedDict([("name", name), ("script", script), ("stdin", stdin),
                        ("files", files), ("env", env), ("params", params)])
    if locale is not None:
        case["locale"] = locale
    if shopt:
        case["shopt"] = shopt
    return case


def load_category(path):
    """Load and validate one cases/NN-name.json; return (file name, category, cases)."""
    fn = os.path.basename(path)
    m = re.match(r"^(\d\d)-([a-z0-9-]+)\.json$", fn)
    if not m:
        raise ValueError("%s: file name must be NN-name.json" % fn)
    with open(path, "rb") as fh:
        raw = fh.read()
    data = json.loads(raw.decode("utf-8"))
    if not isinstance(data, dict) or set(data) != {"category", "cases"}:
        raise ValueError("%s: must be {\"category\": ..., \"cases\": [...]}" % fn)
    if data["category"] != m.group(2):
        raise ValueError("%s: category %r does not match the file name" % (fn, data["category"]))
    if not isinstance(data["cases"], list) or not data["cases"]:
        raise ValueError("%s: cases must be a non-empty list" % fn)
    ascii_only = not fn.startswith(UNICODE_CATEGORY_PREFIX)
    cases, errors, seen = [], [], set()
    for index, raw_case in enumerate(data["cases"]):
        try:
            case = normalize_case(raw_case, index, ascii_only)
            if "locale" in case and ascii_only:
                raise ValueError("locale is only allowed in the unicode category")
        except ValueError as exc:
            errors.append("%s: %s" % (fn[:-5], exc))
            continue
        if case["name"] in seen:
            errors.append("%s: duplicate case name %s" % (fn[:-5], case["name"]))
            continue
        seen.add(case["name"])
        cases.append(case)
    return fn, data["category"], cases, hashlib.sha256(raw).hexdigest(), errors


# --------------------------------------------------------------------------
# running a case
# --------------------------------------------------------------------------

def _remove_readonly(func, path, exc_info):
    try:
        os.chmod(os.path.dirname(path), 0o700)
        if os.path.isdir(path) and not os.path.islink(path):
            os.rmdir(path)
        else:
            os.chmod(path, 0o700)
            os.unlink(path)
    except OSError:
        pass


def _write_file(path, data):
    parent = os.path.dirname(path)
    if parent and not os.path.isdir(parent):
        os.makedirs(parent)
    with open(path, "wb") as fh:
        fh.write(data)


def prepare_tree(root, case):
    tmp = tempfile.mkdtemp(prefix="bashcorpus-", dir=root)
    work = os.path.join(tmp, "work")
    home = os.path.join(tmp, "home")
    os.mkdir(work)
    os.mkdir(home)
    for rel, content in case["files"].items():
        _write_file(os.path.join(work, *rel.split("/")), content.encode("utf-8"))
    stdin_path = os.devnull
    if case["stdin"]:
        stdin_path = os.path.join(tmp, "stdin")
        _write_file(stdin_path, case["stdin"].encode("utf-8"))
    return tmp, work, home, stdin_path


def _group_is_empty(pgid, limit):
    """Wait (Linux) until no live process is left in process group `pgid`."""
    if not os.path.isdir("/proc") or not hasattr(os, "killpg"):
        return True
    deadline = time.time() + limit
    while True:
        alive = 0
        for entry in os.listdir("/proc"):
            if not entry.isdigit():
                continue
            try:
                with open("/proc/%s/stat" % entry, "rb") as fh:
                    content = fh.read()
            except OSError:
                continue
            fields = content[content.rfind(b")") + 2:].split() if b")" in content else []
            if len(fields) > 1 and fields[0] != b"Z" and int(fields[1]) == pgid:
                alive += 1
        if alive == 0 or time.time() > deadline:
            return alive == 0
        time.sleep(0.01)


def _decode(data, what):
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise CaseError("invalid-utf8", "%s is not valid UTF-8 (do not emit raw high bytes)" % what)


def collect_files(work):
    """Regular, textual files under `work`: {relative path: content}, plus warnings."""
    result, warnings = OrderedDict(), []
    for dirpath, dirnames, filenames in os.walk(work):
        dirnames[:] = sorted(d for d in dirnames if not os.path.islink(os.path.join(dirpath, d)))
        for fn in sorted(filenames):
            path = os.path.join(dirpath, fn)
            try:
                st = os.lstat(path)
            except OSError:
                continue
            if not stat.S_ISREG(st.st_mode):
                continue
            rel = os.path.relpath(path, work).replace(os.sep, "/")
            if st.st_size >= FILE_LIMIT:
                warnings.append("files_after: %s is skipped (%d bytes >= %d)" % (rel, st.st_size, FILE_LIMIT))
                continue
            with open(path, "rb") as fh:
                data = fh.read()
            if b"\x00" in data:
                warnings.append("files_after: %s is skipped (NUL byte: binary)" % rel)
                continue
            try:
                result[rel] = data.decode("utf-8")
            except UnicodeDecodeError:
                warnings.append("files_after: %s is skipped (not UTF-8: binary)" % rel)
    return result, warnings


def run_once(case, bash, root, path_value):
    """Run the case once; return {stdout, stderr, exit_status, files_after}."""
    tmp, work, home, stdin_path = prepare_tree(root, case)
    try:
        locale = case.get("locale", "C")
        env = [("PATH", path_value)] + [(k, locale if k in ("LC_ALL", "LANG") else v) for k, v in BASE_ENV]
        env.append(("HOME", home))
        env.extend(case["env"].items())
        argv = ["/usr/bin/env", "-i"] + ["%s=%s" % kv for kv in env]
        # bash 5.2 wants its long options first, then -O <shopt>, then -c
        argv += [bash] + BASH_OPTIONS[:-1]
        for option in case.get("shopt", []):
            argv += ["-O", option]
        argv += [BASH_OPTIONS[-1], case["script"], SHELL_NAME] + case["params"]
        with open(stdin_path, "rb") as stdin_fh:
            proc = subprocess.Popen(argv, cwd=work, stdin=stdin_fh, stdout=subprocess.PIPE,
                                    stderr=subprocess.PIPE, env={}, start_new_session=True)
            try:
                out, err = proc.communicate(timeout=RUN_TIMEOUT)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(proc.pid, 9)
                except OSError:
                    proc.kill()
                proc.communicate()
                raise CaseError("timeout", "did not finish within %gs "
                                          "(process left running or holding stdout/stderr open)" % RUN_TIMEOUT)
        pgid = proc.pid
        status = proc.returncode
        if not _group_is_empty(pgid, SETTLE_TIMEOUT):
            raise CaseError("processes left running", "a process of the script outlived it by more than %gs" % SETTLE_TIMEOUT)
        files_after, warnings = collect_files(work)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
        if os.path.exists(tmp):
            shutil.rmtree(tmp, onerror=_remove_readonly)
    if status < 0:
        status = 128 - status          # bash reports a death by signal N as 128+N
    return OrderedDict([("stdout", _decode(out, "stdout")),
                        ("stderr", _decode(err, "stderr")),
                        ("exit_status", status),
                        ("files_after", files_after)]), warnings


def make_allowed_dir(root, path_value):
    """A directory holding only the allowed external commands (symlinks or copies)."""
    allowed = os.path.join(root, "allowed")
    os.mkdir(allowed)
    for name in ALLOWED_EXTERNALS:
        found = shutil.which(name, path=path_value)
        if not found:
            continue
        try:
            os.symlink(found, os.path.join(allowed, name))
        except (OSError, AttributeError, NotImplementedError):
            shutil.copy2(found, os.path.join(allowed, name))
    return allowed


def bash_info(bash):
    banner = subprocess.check_output([bash, "--version"]).decode("utf-8", "replace").splitlines()[0].strip()
    version = subprocess.check_output([bash, "-c", 'printf %s "$BASH_VERSION"']).decode("utf-8", "replace").strip()
    return OrderedDict([("path", bash), ("version", version), ("banner", banner)])


# --------------------------------------------------------------------------
# main
# --------------------------------------------------------------------------

RESULT_KEYS = ("stdout", "stderr", "exit_status", "files_after")


def run_case(case, bash, root, allowed_dir, repeat, probe):
    """Run a case `repeat` times (+ the restricted-PATH probe); return the result."""
    results, warnings = [], []
    for i in range(repeat):
        result, w = run_once(case, bash, root, DEFAULT_PATH)
        results.append(result)
        warnings.extend(w)
        if i:
            for key in RESULT_KEYS:
                if result[key] != results[0][key]:
                    raise CaseError("non-deterministic", "%s differs between run 1 and run %d:\n    run 1: %s\n    run %d: %s"
                                    % (key, i + 1, json.dumps(results[0][key]), i + 1, json.dumps(result[key])))
    if probe:
        probed, w = run_once(case, bash, root, allowed_dir)
        warnings.extend(w)
        normal = (results[0]["stdout"] + results[0]["stderr"]).count("command not found")
        restricted = (probed["stdout"] + probed["stderr"]).count("command not found")
        if restricted > normal:
            raise CaseError("disallowed-external", "uses an external command outside the allowed list "
                                                  "(command not found with the restricted PATH)")
    for w in warnings:
        print("warning: %s: %s" % (case["name"], w), file=sys.stderr)
    return results[0]


def json_text(obj):
    return json.dumps(obj, ensure_ascii=False, indent=2) + "\n"


def write_json(path, obj):
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(json_text(obj))


def environment_doc():
    return OrderedDict([
        ("PATH", DEFAULT_PATH),
        ("LC_ALL", "C"),
        ("LANG", "C"),
        ("TZ", "UTC"),
        ("TERM", "dumb"),
        ("HOME", "<tmp>/home (the working directory is <tmp>/work; a fresh <tmp> per run)"),
        ("stdin", "the case's `stdin` as a regular file; /dev/null when empty"),
        ("argv0", SHELL_NAME),
        ("bash_options", "--noprofile --norc   (then `-O <name>` for every entry of a case's `shopt` list)   -c"),
    ])


def main(argv=None):
    parser = argparse.ArgumentParser(description="Capture real bash results for the BashCorpus cases.")
    parser.add_argument("--cases", default=CASES_DIR, help="directory of NN-name.json case files")
    parser.add_argument("--out", default=EXPECTED_DIR, help="directory for expected/NN-name.json")
    parser.add_argument("--bash", default=os.environ.get("BASHCORPUS_BASH", "/bin/bash"), help="bash to run (default /bin/bash)")
    parser.add_argument("--only", default=None, help="restrict to case files whose name starts with this prefix")
    parser.add_argument("--filter", default=None, help="restrict to cases whose name contains this text")
    parser.add_argument("--repeat", type=int, default=2, help="runs per case (default 2, the minimum)")
    parser.add_argument("--no-probe", action="store_true", help="skip the restricted-PATH allowed-commands probe")
    parser.add_argument("--digest", default=None, help="also write a human-readable digest to this file")
    parser.add_argument("--check", action="store_true", help="compare with the existing expected/ files instead of writing")
    parser.add_argument("--list", action="store_true", help="only list the case names")
    parser.add_argument("--allow-any-bash", action="store_true", help="do not require a bash 5.2")
    args = parser.parse_args(argv)

    if args.repeat < 2:
        parser.error("--repeat must be at least 2 (determinism check)")
    if not os.path.isdir(args.cases):
        parser.error("cases directory not found: %s" % args.cases)

    root = tempfile.mkdtemp(prefix="bashcorpus-root-")
    digest = None
    failed = []
    total = 0
    try:
        info = bash_info(args.bash)
        match = re.search(r"(\d+)\.(\d+)", info["banner"])
        major_minor = (int(match.group(1)), int(match.group(2))) if match else None
        print("bash: %s (%s)" % (info["banner"], info["path"]))
        if major_minor != (5, 2) and not args.allow_any_bash:
            print("error: the corpus is captured with bash 5.2 (Ubuntu 24.04 has 5.2.21); "
                  "use --allow-any-bash to override", file=sys.stderr)
            return 2
        if args.digest:
            digest = open(args.digest, "w", encoding="utf-8", newline="\n")
        allowed_dir = make_allowed_dir(root, DEFAULT_PATH)

        files = sorted(f for f in os.listdir(args.cases) if f.endswith(".json"))
        if args.only:
            files = [f for f in files if f.startswith(args.only)]
        if not files:
            print("error: no case files selected in %s" % args.cases, file=sys.stderr)
            return 2

        for fn in files:
            path = os.path.join(args.cases, fn)
            try:
                fn, category, cases, sha, load_errors = load_category(path)
            except (ValueError, UnicodeDecodeError) as exc:
                print("error: %s: %s" % (fn, exc), file=sys.stderr)
                failed.append("%s (whole file)" % fn)
                continue
            for load_error in load_errors:
                print("error: %s: violates the corpus constraints" % load_error, file=sys.stderr)
            cases = [c for c in cases if not args.filter or args.filter in c["name"]]
            if args.list:
                for case in cases:
                    print("%s/%s" % (fn[:-5], case["name"]))
                continue
            expected_cases, errors = [], list(load_errors)
            for case in cases:
                total += 1
                tag = "%s/%s" % (fn[:-5], case["name"])
                try:
                    result = run_case(case, args.bash, root, allowed_dir, args.repeat, not args.no_probe)
                except CaseError as exc:
                    print("error: %s: %s" % (tag, exc), file=sys.stderr)
                    errors.append("%s (%s)" % (tag, exc.kind))
                    continue
                record = OrderedDict(case)
                record.update(result)
                expected_cases.append(record)
                if digest:
                    digest.write("## %s  [status %d]\n" % (tag, result["exit_status"]))
                    digest.write("stdout: %s\n" % json.dumps(result["stdout"], ensure_ascii=False))
                    digest.write("stderr: %s\n" % json.dumps(result["stderr"], ensure_ascii=False))
                    if result["files_after"]:
                        digest.write("files_after: %s\n" % json.dumps(result["files_after"], ensure_ascii=False))
            doc = OrderedDict([("bash", info), ("category", category), ("source_sha256", sha),
                               ("environment", environment_doc()), ("cases", expected_cases)])
            text = json_text(doc)
            out_path = os.path.join(args.out, fn)
            if errors:
                if not args.check and os.path.exists(out_path):
                    os.unlink(out_path)        # a stale expectation is worse than none
                failed.extend(errors)
                print("%s: %d case(s) FAILED, expected file withheld" % (fn, len(errors)))
                continue
            if args.check:
                if not os.path.exists(out_path):
                    print("%s: MISSING in expected/" % fn)
                    failed.append("%s (missing expected file)" % fn)
                elif open(out_path, "rb").read().decode("utf-8") != text:
                    print("%s: DIFFERS from expected/" % fn)
                    failed.append("%s (expected file differs)" % fn)
                else:
                    print("%s: %d case(s) identical to expected/" % (fn, len(expected_cases)))
                continue
            if not os.path.isdir(args.out):
                os.makedirs(args.out)
            write_json(out_path, doc)
            print("%s: %d case(s) -> %s" % (fn, len(expected_cases), os.path.relpath(out_path, os.getcwd())))
    finally:
        if digest:
            digest.close()
        shutil.rmtree(root, ignore_errors=True)

    print("%d case(s) processed, %d failure(s)" % (total, len(failed)))
    if failed:
        print("FAILED cases:")
        for item in failed:
            print("  " + item)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
