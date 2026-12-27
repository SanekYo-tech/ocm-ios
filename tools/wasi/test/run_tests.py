#!/usr/bin/env python3
"""Smoke tests for the .wasm3 modules, under three interpreters.

Runs inside the ocm-wasi container (test/run_tests.py). Every test is a bash
snippet executed in a fresh sandbox directory; `W <module> [args]` invokes a
module and `B [args]` invokes busybox, through the engine under test:

  wasm3-ios  the interpreter embedded in ios_system (holzschu/wasm3 @0e791b3
             + ios_system's wasm3.c driver), invoked exactly like the app:
             `wasm3-ios /out/<name>.wasm3 args...`, working directory = the
             sandbox (on iOS the app's cwd is "/" and the guest "/" maps to it).
  wasm3      upstream master (v0.9.2, stock CLI), 1 MiB stack like the app.
  wasmtime   binary release, sandbox preopened as "/".

The environment given to the modules is what a shell in the app hands to a
command: HOME, PATH, PWD, LC_ALL=C, TZ=UTC. The sandbox plays the iOS process
directory "/" and the module is started with PWD="/" (bash resets the PWD of
the harness environment to the sandbox path, which means nothing inside the
module: on the device too the process directory is "/" and PWD is a path
below it). A test models a `cd` with `PWD=/sub W ls`. The sandbox contains
two helper directories made by the harness itself: tmp/ (the guest /tmp) and
home/u (HOME).

    python3 test/run_tests.py [--engines wasm3-ios,wasmtime] [--filter s]
                              [--out /out] [--results /logs/results.json]
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import time

WASM3_IOS = shutil.which("wasm3-ios") or "/usr/local/bin/wasm3-ios"
WASM3 = shutil.which("wasm3") or "/usr/local/bin/wasm3"
WASMTIME = shutil.which("wasmtime") or "/opt/wasmtime/bin/wasmtime"

# --- tests ------------------------------------------------------------------
# t(id, modules, cmd, expect=regex on stdout (re.search, DOTALL), rc=expected,
#   expect_err=regex on stderr, severity="core"|"info")
T = []


def t(tid, modules, cmd, expect=None, rc=0, expect_err=None, severity="core"):
    T.append(dict(id=tid, modules=modules if isinstance(modules, list) else [modules],
                  cmd=cmd, expect=expect, rc=rc, expect_err=expect_err, severity=severity))


# coreutils
t("ls-la-root", "ls", "W ls -la /", r"(?s)^total \d+.*\.\..*\n$")
t("ls-missing-rc", "ls", "W ls /nope; echo rc=$?", r"rc=2$", expect_err=r"No such file")
t("ls-pwd-cwd", "ls", "mkdir sub; echo hi > sub/f; PWD=/sub W ls", r"^f\n$")
t("sort-basic", "sort", "printf 'b\\na\\n' | W sort", r"\Aa\nb\n\Z")
t("sort-uniq-pipe", ["sort", "uniq"], "printf 'b\\na\\nb\\n' | W sort | W uniq -c", r"\A\s+1 a\n\s+2 b\n\Z")
t("sort-reverse-file", "sort", "printf '2\\n1\\n' > n; W sort -r n", r"\A2\n1\n\Z")
t("seq", "seq", "W seq 1 5", r"\A1\n2\n3\n4\n5\n\Z")
# -s, -f and -w format a long double: without -lc-printscan-long-double in the
# link every one of these traps ("Support for formatting long double values is
# currently disabled")
t("seq-sep", "seq", "W seq -s , 2 2 10; W seq -w 8 10; W seq -f '%g' 1 0.5 2", r"\A2,4,6,8,10\n08\n09\n10\n1\n1.5\n2\n\Z")
t("printf-float", "printf", "W printf '%5.2f|%e|%g|%G|%s\\n' 1.5 1500 0.0001 1e20 hi", r"\A 1.50\|1.500000e\+03\|0.0001\|1E\+20\|hi\n\Z")
# -g parses with strtold(); the order of the non-numeric line is GNU sort's own
t("sort-g", "sort", "printf 'b\\n10\\n2\\n-1\\n' > g; [ \"$(W sort -g g)\" = \"$(sort -g g)\" ] && echo same", r"\Asame\n\Z")
t("od-fL", "od", "head -c 16 /dev/zero | W od -t fL -A n", r"\A\s+0\s*\Z")
t("true", "true", "W true")
t("false-rc", "false", "W false; echo rc=$?", r"rc=1$")
t("cat-stdin", "cat", "printf 'x\\ny\\n' | W cat", r"\Ax\ny\n\Z")
t("echo-printf", ["echo", "printf"], "W echo 'a  b'; W printf '%05d|%s\\n' 42 hi", r"\Aa  b\n00042|hi\n\Z")
t("head-tail", ["head", "tail"], "W seq 1 100 | W head -n 2; W seq 1 100 | W tail -n 2", r"\A1\n2\n99\n100\n\Z")
t("wc", "wc", "printf 'a\\nbb\\n' | W wc -l -w -c", r"\A\s+2\s+2\s+6\n\Z")
t("cut-tr", ["cut", "tr"], "printf 'a:b\\n' | W cut -d: -f1; printf 'ab\\n' | W tr a-z A-Z", r"\Aa\nAB\n\Z")
t("md5sum-vs-native", "md5sum", "printf 'hello\\n' > f; [ \"$(W md5sum < f | cut -d' ' -f1)\" = \"$(md5sum < f | cut -d' ' -f1)\" ] && echo same", r"\Asame\n\Z")
t("sha256sum-vs-native", "sha256sum", "printf 'hello\\n' > f; [ \"$(W sha256sum < f | cut -d' ' -f1)\" = \"$(sha256sum < f | cut -d' ' -f1)\" ] && echo same", r"\Asame\n\Z")
t("base64", "base64", "printf 'hello' | W base64; printf 'aGVsbG8=' | W base64 -d; echo", r"\AaGVsbG8=\nhello\n\Z")
t("stat", "stat", "printf 'abc' > f; W stat -c '%s %F' f", r"\A3 regular file\n\Z")
t("expr", "expr", "W expr 2 + 3 \\* 4", r"\A14\n\Z")
t("test", "test", "W test 1 -lt 2 && W test a = b; echo rc=$?", r"rc=1$")
t("env", "env", "FOO=bar W env | W sort | W grep -E '^(FOO|HOME|PWD)='", r"FOO=bar\nHOME=/home/u\nPWD=/\n")
t("env-unset", "env", "FOO=bar W env -u FOO | W grep -c '^FOO='; echo rc=$?", r"\A0\nrc=1\n\Z")
t("id", "id", "W id", r"uid=501(\S+) gid=501(\S+)")
t("whoami", "whoami", "W whoami; echo rc=$?", r"rc=\d+\n$", severity="info")
t("uname", "uname", "W uname -a", r"\A\S+ \S+ \S+ ")
t("date", "date", "W date -u -d @0; W date -u -d @0 +%Y-%m-%d", r"\AThu Jan +1 00:00:00 UTC 1970\n1970-01-01\n\Z")
t("date-now", "date", "W date -u +%Y", r"\A20\d\d\n\Z")
t("date-tz", "date", "TZ=Asia/Tokyo W date -d @0 +%Z; echo rc=$?", r"rc=0\n$", severity="info")
t("mktemp", "mktemp", "f=$(W mktemp -p /tmp tstXXXXXX) && [ -f \"tmp/${f#/tmp/}\" ] && echo made", r"\Amade\n\Z")
t("mkdir-cp-mv-rm", ["mkdir", "cp", "mv", "rm"], "W mkdir -p a/b && echo x > a/b/f && W cp a/b/f a/g && W mv a/g a/h && cmp a/b/f a/h && W rm a/h && [ ! -e a/h ] && echo ok", r"\Aok\n\Z")
t("ln-readlink", ["ln", "readlink"], "echo x > a; W ln -s a b && W readlink b", r"\Aa\n\Z")
t("touch-stat", ["touch", "stat"], "W touch -d '2001-02-03 04:05:06 UTC' f && W stat -c %y f", r"\A2001-02-03 04:05:06")
t("chmod-enosys", "chmod", "touch f; W chmod +x f; echo rc=$?", r"rc=1\n$", expect_err=r"(?i)(not implemented|not supported|Function not implemented)", severity="info")
t("chown-enosys", "chown", "touch f; W chown 1 f; echo rc=$?", r"rc=1\n$", expect_err=r"(?i)(not permitted|not implemented|Operation not permitted)", severity="info")
t("df", "df", "W df /; echo rc=$?", r"rc=\d+\n$", severity="info")
t("dd", "dd", "printf 'abcdef' > f; W dd if=f bs=1 count=2 2>/dev/null; echo", r"\Aab\n\Z")
t("du", "du", "printf 'abc' > f; W du -b f | cut -f1", r"\A3\n\Z", severity="info")
t("basename-dirname", ["basename", "dirname"], "W basename /a/b/c; W dirname /a/b/c", r"\Ac\n/a/b\n\Z")
# `yes` ends with SIGPIPE (141 under pipefail) when head closes the pipe: the
# native pair behaves the same, and wasmtime reports the EPIPE as an I/O error
# instead. What matters is the three lines and a `yes` that terminates.
t("wc-yes-head", ["yes", "head"], "W yes | W head -n 3; echo done", r"\Ay\ny\ny\ndone\n\Z", rc=None)
t("sleep-1s", "sleep", "s=$(date +%s%N); W sleep 1; e=$(date +%s%N); ms=$(( (e-s)/1000000 )); [ $ms -ge 900 ] && [ $ms -le 2500 ] && echo slept", r"\Aslept\n\Z", severity="info")
t("nproc", "nproc", "W nproc", r"\A\d+\n\Z", severity="info")
t("shuf-seed", "shuf", "W shuf -n 2 --random-source=<(W yes)", r"\A\d+\n\d+\n\Z", severity="info")
t("tee-stderr", "tee", "printf 'a\\n' | W tee out > /dev/null; cat out", r"\Aa\n\Z", severity="info")
# the other embedded modules with real work, not only --version (the versions of
# these tests compare with the native tool of the container where there is one)
t("b2sum-vs-native", "b2sum", "printf 'hello\\n' > f; [ \"$(W b2sum < f)\" = \"$(b2sum < f)\" ] && echo same", r"\Asame\n\Z")
t("cksum-vs-native", "cksum", "printf 'hello\\n' > f; [ \"$(W cksum < f)\" = \"$(cksum < f)\" ] && echo same", r"\Asame\n\Z")
t("base32", "base32", "printf 'hi' | W base32; printf 'NBUQ====' | W base32 -d; echo", r"\ANBUQ====\nhi\n\Z")
t("basenc", "basenc", "printf 'hi' | W basenc --base64; printf 'aGk=' | W basenc --base64 -d; echo; printf 'abcd' | W basenc --z85 | W basenc --z85 -d; echo", r"\AaGk=\nhi\nabcd\n\Z")
t("comm", "comm", "printf 'a\\nb\\n' > p; printf 'b\\nc\\n' > q; W comm -12 p q; W comm -13 p q; W comm -23 p q", r"\Ab\nc\na\n\Z")
t("cut-fields", "cut", "printf 'a:b:c\\n' | W cut -d: -f2; printf 'a:b:c\\n' | W cut -c1-2", r"\Ab\na:\n\Z")
t("dircolors-print", "dircolors", "W dircolors -p > dc.out; head -n 1 dc.out", r"\A# Configuration file for dircolors")
t("expand-unexpand", ["expand", "unexpand"], "printf 'a\\tb\\n' | W expand -t 4 | W unexpand -t 4 -a", r"\Aa\tb\n\Z")
t("expr-strings", "expr", "W expr length abcdef; W expr substr abcdef 2 3; W expr abc : 'a\\(b\\)c'", r"\A6\nbcd\nb\n\Z")
t("factor", "factor", "W factor 60", r"\A60: 2 2 3 5\n\Z")
# coreutils 9.13 breaks lines differently from the 9.4 of the container
t("fmt", "fmt", "printf 'aaa bbb\\nccc ddd eee\\n' > f; W fmt -w 7 f", r"\Aaaa\nbbb ccc\nddd eee\n\Z")
t("fold", "fold", "printf 'abcdef\\n' | W fold -w 3", r"\Aabc\ndef\n\Z")
t("join", "join", "printf '1 a\\n2 b\\n' > j1; printf '1 x\\n2 y\\n' > j2; W join j1 j2", r"\A1 a x\n2 b y\n\Z")
t("nl-ba", "nl", "printf 'a\\nb\\n' | W nl -ba", r"\A\s+1\ta\n\s+2\tb\n\Z")
t("numfmt", "numfmt", "for n in 1500000 123456789012 42; do [ \"$(W numfmt --to=iec $n)\" = \"$(numfmt --to=iec $n)\" ] || exit 1; done; W numfmt --from=iec 1M; echo ok", r"\A1048576\nok\n\Z")
t("od-formats", "od", "printf 'ab\\n' | W od -An -c; printf 'ab\\n' | W od -An -tx1", r"\A   a   b  \\n\n 61 62 0a\n\Z")
t("paste", "paste", "printf 'a\\nb\\n' > p1; printf '1\\n2\\n' > p2; W paste p1 p2", r"\Aa\t1\nb\t2\n\Z")
t("pathchk", "pathchk", "W pathchk -p a/b && echo ok; for p in '' '-x/y' 'a b/c' 'a?b'; do [ \"$(W pathchk -p -- \"$p\" 2>&1 | sed 's/\\.wasm3:/:/'; echo rc=$?)\" = \"$(pathchk -p -- \"$p\" 2>&1; echo rc=$?)\" ] || exit 1; done; echo same", r"\Aok\nsame\n\Z", severity="info")
t("pr-vs-native", "pr", "printf 'a\\nb\\n' > p; [ \"$(COLUMNS=80 W pr -h T p)\" = \"$(COLUMNS=80 pr -h T p)\" ] && echo same", r"\Asame\n\Z", severity="info")
t("ptx-vs-native", "ptx", "printf 'b\\na\\n' > p; [ \"$(COLUMNS=80 W ptx -G p)\" = \"$(COLUMNS=80 ptx -G p)\" ] && echo same", r"\Asame\n\Z", severity="info")
t("realpath", "realpath", "mkdir d; W realpath d; W realpath ./d/../d; W realpath .", r"\A/d\n/d\n/\n\Z")
t("shred", "shred", "printf 'abc' > s; W shred -n 1 -u s && [ ! -e s ] && echo ok", r"\Aok\n\Z")
t("tac-file", "tac", "printf 'a\\nb\\n' > p; W tac p", r"\Ab\na\n\Z")
t("truncate", "truncate", "printf 'abcdef' > t; W truncate -s 3 t && [ \"$(wc -c < t)\" = 3 ] && echo ok", r"\Aok\n\Z")
# a file operand must not rebind stdin (freopen() needs fd_renumber, fd_reopen()
# needs dup2: neither exists with the app's interpreter), see patches/coreutils
t("uniq-file", "uniq", "printf 'b\\nb\\nc\\n' > u; W uniq -c u", r"\A\s+2 b\n\s+1 c\n\Z")
t("tsort-file", "tsort", "printf 'b c\\na b\\n' > r; W tsort r | W sort", r"\Aa\nb\nc\n\Z")
t("shuf-file", "shuf", "printf '1\\n2\\n3\\n4\\n' > s; W shuf -n 2 --random-source=s s | W sort -n | tr '\\n' ' '; echo", r"\A[1-4] [1-4] \n\Z")
t("split-file", "split", "printf 'a\\nb\\nc\\n' > p; W split -l 1 -d p part- && cat part-00 part-01 part-02", r"\Aa\nb\nc\n\Z")
t("csplit-file", "csplit", "printf 'a\\nb\\nc\\n' > p; W csplit -s -f out- p 2 && cat out-00 out-01", r"\Aa\nb\nc\n\Z")
t("dircolors-file", "dircolors", "printf '.txt 01;31\\n' > dc; W dircolors -b dc", r"LS_COLORS='\*\.txt=01;31:'", severity="info")

# grep / sed / gawk / diffutils / patch / findutils
t("grep-o", "grep", "echo hi | W grep -o hi", r"\Ahi\n\Z")
t("grep-native-pipe", "grep", "printf 'x\\ny\\nx\\n' > f; cat f | W grep x | wc -l", r"\A2\n\Z")
t("grep-E-file", "grep", "printf 'ab12\\nxx\\n' > f; W grep -E 'b[0-9]+' f; W grep -c x f; W grep -L x f; echo rc=$?", r"\Aab12\n1\nrc=0\n\Z")
# GNU grep's exit status with -L is 0 when a line was selected, listed or not
t("grep-L-native", "grep", "printf 'ab12\\nxx\\n' > f; printf 'zz\\n' > g; [ \"$(W grep -L x f g; echo rc=$?)\" = \"$(grep -L x f g; echo rc=$?)\" ] && echo same", r"\Asame\n\Z", severity="info")
t("grep-rc1", "grep", "echo a | W grep z; echo rc=$?", r"rc=1$")
t("grep-c-files", "grep", "printf 'k\\n' > a; printf 'j\\n' > b; W grep -c k a b", r"\Aa:1\nb:0\n\Z")
# -r walks the tree with openat() on directory descriptors: wasi-libc hands the
# descriptor to path_open() and ios_system's wasm3 ignores it. Known limit of
# the module (not shipped); the native BSD grep of ios_system has -r/--include.
t("grep-r", "grep", "mkdir -p d/e; printf 'foo\\n' > d/a.c; printf 'foo\\n' > d/e/b.txt; printf 'bar\\n' > d/c; W grep -r foo . | W sort", r"\A\./d/a\.c\n\./d/e/b\.txt\n\Z")
t("sed-sub", "sed", "printf 'aaa\\n' | W sed 's/a/b/'", r"\Abaa\n\Z")
t("sed-inplace", "sed", "echo aaa > f; W sed -i 's/a/b/g' f && cat f", r"\Abbb\n\Z")
t("sed-script-file", "sed", "printf 's/a/b/\\n' > s.sed; echo aaa | W sed -f s.sed; printf '1\\n2\\n3\\n' | W sed -n '2p'", r"\Abaa\n2\n\Z")
t("sed-hold-space", "sed", "printf '1\\n2\\n' | W sed -n '1h;2{x;G;p}'", r"\A2\n1\n\Z", severity="info")
t("awk-begin", "gawk", "W gawk 'BEGIN{print 1+1}'", r"\A2\n\Z")
t("awk-field", "gawk", "printf 'a 1\\nb 2\\n' | W gawk '{s+=$2} END{print s, NF}'", r"\A3 2\n\Z")
t("awk-func-regex", "gawk", "printf 'x12\\ny\\n' | W gawk 'function d(s){return s+0} /x[0-9]+/{print d(substr($0,2))*2}'", r"\A24\n\Z")
t("awk-pipe-cmd", "gawk", "echo x | W gawk '{print | \"cat\"}'; echo rc=$?", r"rc=[0-9]+\n$", severity="info")
t("diff", "diff", "printf 'a\\nb\\n' > f1; printf 'a\\nc\\n' > f2; W diff f1 f2; echo rc=$?", r"[0-9]+c[0-9]+\n< b\n---\n> c\nrc=1\n\Z")
t("diff-u", "diff", "printf 'a\\n' > f1; printf 'b\\n' > f2; W diff -u f1 f2; true", r"(?s)^--- f1\n\+\+\+ f2\n@@ -1 \+1 @@\n-a\n\+b\n$")
# GNU cmp says "char" (like diffutils 3.10 on the host), not "byte"
t("cmp", "cmp", "printf 'ab' > a; printf 'ab' > b; W cmp a b && echo same; printf 'ac' > b; W cmp a b; echo rc=$?; W cmp -s a b; echo rc=$?; W cmp -l a b; echo rc=$?", r"\Asame\na b differ: char 2, line 1\nrc=1\nrc=1\n2 142 143\nrc=1\n\Z")
t("cmp-eof", "cmp", "printf 'ab' > a; printf 'abc' > b; W cmp a b; echo rc=$?", r"rc=1$", expect_err=r"EOF on .a. after byte 2, in line 1", severity="info")
t("diff3", "diff3", "printf 'a\\n' > o; printf 'b\\n' > m1; printf 'a\\n' > m2; W diff3 -m o m1 m2; true", r"\Ab\n\Z", severity="info")
t("patch-dry-run", "patch", "printf 'a\\nb\\nc\\n' > f; printf -- '--- f\\n+++ f\\n@@ -1,3 +1,3 @@\\n a\\n-b\\n+B\\n c\\n' > p.diff; W patch --dry-run -p0 < p.diff; echo rc=$?", r"(?s)checking file f.*rc=0\n\Z")
t("patch-apply", "patch", "printf 'a\\nb\\nc\\n' > f; printf -- '--- f\\n+++ f\\n@@ -1,3 +1,3 @@\\n a\\n-b\\n+B\\n c\\n' > p.diff; W patch -p0 < p.diff > /dev/null && cat f", r"\Aa\nB\nc\n\Z")
t("patch-reverse", "patch", "printf 'a\\nB\\nc\\n' > f; printf -- '--- f\\n+++ f\\n@@ -1,3 +1,3 @@\\n a\\n-b\\n+B\\n c\\n' > p.diff; W patch -R -p0 < p.diff > /dev/null && cat f", r"\Aa\nb\nc\n\Z")
t("find-name", "find", "mkdir -p d/e; touch d/x.c d/e/y.c d/z; W find . -name '*.c' | W sort", r"\A./d/e/y.c\n./d/x.c\n\Z")
t("find-printf", "find", "echo ab > f; W find f -printf '%s %p\\n'", r"\A3 f\n\Z")
t("find-exec-enosys", "find", "touch f; W find f -exec echo {} \\;; echo rc=$?", r"rc=[1-9]\d*\n$", severity="info")
t("find-delete", "find", "touch a b; W find . -maxdepth 1 -name a -delete; [ ! -e a ] && [ -e b ] && echo ok", r"\Aok\n\Z")
t("xargs-echo-fails", "xargs", "printf 'a\\nb\\n' | W xargs echo; echo rc=$?", r"rc=[1-9]\d*\n$", severity="info")
# the job of these three is a child process: they cannot do it, so they are
# "broken" (and not bundled) whatever --version says
t("xargs-runs-command", "xargs", "printf 'a\\n' | W xargs echo", r"\Aa\n\Z")
t("timeout-runs-command", "timeout", "W timeout 10 true", None)
t("sdiff-side-by-side", "sdiff", "printf 'a\\nb\\n' > f1; printf 'a\\nc\\n' > f2; [ \"$(W sdiff f1 f2)\" = \"$(sdiff f1 f2)\" ] && echo same", r"\Asame\n\Z")

# archives and compression
t("tar-roundtrip", "tar", "echo hello > f; W tar cf - f | W tar tf -", r"\Af\n\Z")
t("tar-extract", "tar", "mkdir src out; echo hello > src/f; W tar cf a.tar -C src f && W tar xf a.tar -C out && cat out/f", r"\Ahello\n\Z")
t("tar-plain-extract", "tar", "mkdir src out; echo hello > src/f; PWD=/src W tar cf /a.tar f && PWD=/out W tar xf /a.tar && cat out/f", r"\Ahello\n\Z")
# tar -z forks a gzip process: impossible in one module (the recipe is the pipe)
t("tar-z-needs-fork", "tar", "echo hello > f; W tar czf a.tgz f; echo rc=$?", r"rc=[1-9]\n$", severity="info")
t("tar-zxf-refuses", "tar", "echo hello > f; W tar cf - f | W gzip -c > a.tgz; W tar zxf a.tgz; echo rc=$?; rm -f f; W gzip -dc a.tgz | W tar xf - && cat f", r"(?s)rc=[1-9]\nhello\n\Z", severity="info")
t("tar-gzip-pipe", ["tar", "gzip"], "echo hello > f; W tar cf - f | W gzip -c > a.tgz && W gzip -dc a.tgz | W tar tf -", r"\Af\n\Z")
t("gzip-roundtrip", "gzip", "echo hello | W gzip -c | W gzip -dc", r"\Ahello\n\Z")
t("gzip-file-test", "gzip", "printf 'abc\\n' > f; W gzip -k f && W gzip -l f.gz | tail -n 1 | awk '{print $2}' && W gzip -t f.gz && echo ok", r"(?s)ok\n\Z")
t("gzip-decompress-file", "gzip", "printf 'abc\\n' > f; W gzip -k f && rm f && W gzip -d f.gz && cat f && [ ! -e f.gz ] && echo ok", r"(?s)abc\nok\n\Z")
t("gzip-vs-native", "gzip", "printf 'hello\\n' | W gzip -c | gzip -dc", r"\Ahello\n\Z")
t("native-gzip-vs-gzip", "gzip", "printf 'hello\\n' | gzip -c | W gzip -dc", r"\Ahello\n\Z", severity="info")
t("bzip2-roundtrip", "bzip2", "echo hello | W bzip2 -c | W bzip2 -dc", r"\Ahello\n\Z")
t("bzip2-vs-native", "bzip2", "printf 'hello\\n' | W bzip2 -c | bzip2 -dc", r"\Ahello\n\Z")
# in place: bzip2 copies the mode and timestamps of the input onto the output,
# which used to be an I/O error on WASI (patches/bzip2)
t("bzip2-file", "bzip2", "printf 'abc\\n' > f; W bzip2 -k f && W bzip2 -t f.bz2 && W bzip2 -dc f.bz2 && cp f g && W bzip2 g && [ ! -e g ] && W bzip2 -d g.bz2 && cmp f g && echo ok", r"(?s)abc\nok\n\Z")
t("xz-roundtrip", "xz", "echo hello | W xz -c | W xz -dc", r"\Ahello\n\Z")
t("xz-vs-native", "xz", "printf 'hello\\n' | W xz -c | xz -dc", r"\Ahello\n\Z")
t("xzdec", "xzdec", "echo hi | W xz -c > a.xz; W xzdec -c a.xz", r"\Ahi\n\Z")
t("lzmainfo", "lzmainfo", "printf 'hello\\n' | W xz --format=lzma -c > a.lzma; [ \"$(W lzmainfo a.lzma)\" = \"$(lzmainfo a.lzma)\" ] && echo same", r"\Asame\n\Z", severity="info")
t("xz-list", "xz", "echo hi | W xz -c > a.xz; W xz -l a.xz | tail -n 1 | awk '{print $NF}'", r"\Aa\.xz\n\Z", severity="info")
t("zip-unzip-roundtrip", ["zip", "unzip"], "echo hello > f.txt; W zip -q a.zip f.txt && rm f.txt && W unzip -o -q a.zip && cat f.txt", r"\Ahello\n\Z")
t("zip-list", "zip", "echo hello > f.txt; W zip -q a.zip f.txt; W unzip -l a.zip | grep -c f.txt", r"\A1\n\Z", severity="info")
t("zip-vs-native-unzip", "zip", "echo hello > f.txt; W zip -q a.zip f.txt; unzip -p a.zip f.txt", r"\Ahello\n\Z", severity="info")
t("native-zip-vs-unzip", "unzip", "echo hello > f.txt; zip -q a.zip f.txt; W unzip -p a.zip f.txt", r"\Ahello\n\Z", severity="info")
t("zip-dir", ["zip", "unzip"], "mkdir -p zd/sub; echo hi > zd/sub/f.txt; W zip -q -r d.zip zd && W unzip -l d.zip | grep -c 'zd/sub/f.txt'", r"\A1\n\Z", severity="info")

# openssl
t("openssl-version", "openssl", "W openssl version", r"\AOpenSSL 3\.\d+\.\d+")
t("openssl-sha256", "openssl", "printf 'hello\\n' > f; W openssl sha256 f | awk '{print $NF}' | tr -d '\\n'; echo; sha256sum f | cut -d' ' -f1", r"\A([0-9a-f]{64})\n\1\n\Z")
t("openssl-x509-text", "openssl", "openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out cert.pem -subj '/CN=t' -days 2 >/dev/null 2>&1 && W openssl x509 -in cert.pem -text -noout", r"(?s)Certificate:.*Issuer:.*CN = t.*Subject:.*CN = t.*Public-Key: \(2048 bit\)")
t("openssl-x509-modulus", "openssl", "openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out cert.pem -subj '/CN=t' -days 2 >/dev/null 2>&1 && [ \"$(W openssl x509 -in cert.pem -noout -modulus)\" = \"$(openssl x509 -in cert.pem -noout -modulus)\" ] && echo same", r"\Asame\n\Z")
t("openssl-enc", "openssl", "printf 'secret\\n' | W openssl enc -aes-256-cbc -pbkdf2 -k pw -a | W openssl enc -d -aes-256-cbc -pbkdf2 -k pw -a", r"\Asecret\n\Z")
t("openssl-req", "openssl", "W openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out cert.pem -subj '/CN=wasm' -days 2 2>&1 | tail -n 1; openssl x509 -in cert.pem -noout -subject", r"CN ?= ?wasm", severity="info")
t("openssl-rand", "openssl", "W openssl rand -hex 16", r"\A[0-9a-f]{32}\n\Z")
t("openssl-ciphers", "openssl", "W openssl ciphers -v | head -n 1", r"\A\S+\s+TLSv1\.3")
t("openssl-verify", "openssl", "openssl req -x509 -newkey rsa:2048 -nodes -keyout k.pem -out cert.pem -subj '/CN=t' -days 2 >/dev/null 2>&1; W openssl verify -CAfile cert.pem cert.pem; echo rc=$?", r"rc=0\n\Z", severity="info")

# busybox
t("bb-version", "busybox", "B | head -n 1", r"\ABusyBox v1\.\d+\.\d+ \(")
t("bb-ls", "busybox", "echo hi > f; B ls -l /", r"(?s)^total \d+.*f\n?$")
t("bb-dispatch-ls", "busybox", "cp \"$OUT/busybox.wasm3\" ./ls.wasm3; $BB_DISPATCH ./ls.wasm3 -1 | grep -cx ls.wasm3", r"\A1\n\Z")
t("bb-cat-sort", "busybox", "printf 'b\\na\\n' | B sort", r"\Aa\nb\n\Z")
t("bb-awk-sed-grep", "busybox", "B awk 'BEGIN{print 7*6}'; echo aaa | B sed s/a/b/g; echo hi | B grep -o hi", r"\A42\nbbb\nhi\n\Z")
t("bb-tar-gzip-needs-fork", "busybox", "echo hello > f; B tar czf - f > /dev/null 2>&1; echo rc=$?", r"rc=[1-9]\d*\n$", severity="info")
t("bb-tar-pipe", "busybox", "echo hello > f; B tar cf - f | B tar tf -", r"\Af\n\Z")
t("bb-xz-bzip2", "busybox", "echo a | B xz -c | B xz -dc; echo b | B bzip2 -c | B bzcat", r"\Aa\nb\n\Z")
t("bb-diff", "busybox", "printf 'a\\nb\\n' > f1; printf 'a\\nc\\n' > f2; B diff f1 f2; true", r"\A[0-9]+c[0-9]+\n< b\n---\n> c\n\Z")
t("bb-find", "busybox", "mkdir -p d; touch d/x.c d/y; B find . -name '*.c'", r"\A./d/x\.c\n\Z")
t("bb-xargs-fails", "busybox", "printf 'a\\n' | B xargs echo; echo rc=$?", r"rc=[1-9]\n$", severity="info")
t("bb-checksums", "busybox", "printf 'abc' > f; B md5sum f | cut -d' ' -f1; B sha256sum f | cut -d' ' -f1", r"\A900150983cd24fb0d6963f7d28e17f72\nba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\n\Z")
t("bb-base64-xxd-hexdump", "busybox", "printf 'hi' | B base64; printf 'hi' | B xxd -p; printf 'hi' | B hexdump -C | head -n 1", r"\AaGk=\n6869\n00000000  68 69")
t("bb-seq-test-expr", "busybox", "B seq -s ' ' 3 3 9; echo; B test 1 -eq 1 && echo t; B expr 7 % 3", r"\A3 6 9 \nt\n1\n\Z")
t("bb-stat-env-id", "busybox", "printf 'ab' > f; B stat -c %s f; FOO=1 B env | B grep '^FOO='; B id", r"\A2\nFOO=1\nuid=501")
t("bb-bc", "busybox", "echo '2^10; 7/2' | B bc", r"\A1024\n3\n\Z")
t("bb-date", "busybox", "B date -u -d @0", r"\AThu Jan +1 00:00:00 UTC 1970\n\Z")
t("bb-unzip", "busybox", "echo hello > f.txt; zip -q a.zip f.txt; B unzip -p a.zip f.txt", r"\Ahello\n\Z")
t("bb-wc-head-tail", "busybox", "printf 'a\\nb\\n' | B wc -l; B printf 'x\\ny\\n' | B head -n 1; B printf 'x\\ny\\n' | B tail -n 1", r"\A2\nx\ny\n\Z")
t("bb-ash-echo", "busybox", "B ash -c 'echo hi $((1+2))'; echo rc=$?", r"\Ahi 3\nrc=0\n\Z")
t("bb-ash-loop", "busybox", "B ash -c 'for i in 1 2 3; do printf \"%s \" $i; done; echo; x=a; while [ \"$x\" != \"aaa\" ]; do x=x$x; done; echo $x'", r"\A1 2 3 \nxaaa\n\Z", severity="info")
t("bb-ash-exit", "busybox", "B ash -c 'exit 3'; echo rc=$?", r"\Arc=(3|2)\n\Z", severity="info")
t("bb-ash-standalone-applet", "busybox", "echo hi > f; B ash -c 'ls -1' | grep -cx f", r"\A1\n\Z", severity="info")
t("bb-ash-pipe-fails", "busybox", "B ash -c 'echo a | cat'; echo rc=$?", r"rc=[1-9]\n$", severity="info")
t("bb-ash-redirect", "busybox", "B ash -c 'echo out > o.txt'; cat o.txt", r"\Aout\n\Z", severity="info")
t("bb-vi-ex", "busybox", "printf 'aaa\\n' > f; printf 's/a/b/g\\nw\\nq\\n' | B vi -es f 2>/dev/null; cat f", r"\Abbb\n\Z", severity="info")
t("bb-sleep", "busybox", "s=$(date +%s%N); B sleep 1; e=$(date +%s%N); ms=$(( (e-s)/1000000 )); [ $ms -ge 900 ] && echo slept", r"\Aslept\n\Z", severity="info")

BAD = re.compile(r"(missing imported function|\[trap\]|out of bounds memory|stack overflow|wasm3 does not handle|Aborted\(core dumped\)|could not parse WebAssembly)", re.I)


def engine_prefix(engine, out_dir):
    # Every module is started with PWD="/" unless the test sets its own PWD
    # (`PWD=/sub W ls`): the sandbox plays the app's process directory, and
    # bash's own PWD (the sandbox path) is meaningless inside the module.
    # Without this, wasi-libc's chdir(PWD) succeeded only through the
    # "/"-prefixed retry of ios_system's wasm3, and every later path call
    # without that retry (rename, utime, ...) looked under sandbox/<sandbox>.
    head = ('OCM_SANDBOX="$PWD"\n'
            'ocm_pwd() { local p="$PWD"; [ "$p" = "$OCM_SANDBOX" ] && p=/; printf %s "$p"; }\n')
    if engine == "wasm3-ios":
        return (head + 'W() { PWD="$(ocm_pwd)" "%s" "%s/$1.wasm3" "${@:2}"; }\nB() { PWD="$(ocm_pwd)" "%s" "%s/busybox.wasm3" "$@"; }\n' % (WASM3_IOS, out_dir, WASM3_IOS, out_dir),
                WASM3_IOS)
    if engine == "wasm3":
        return (head + 'W() { PWD="$(ocm_pwd)" "%s" --stack-size 1048576 "%s/$1.wasm3" "${@:2}"; }\nB() { PWD="$(ocm_pwd)" "%s" --stack-size 1048576 "%s/busybox.wasm3" "$@"; }\n' % (WASM3, out_dir, WASM3, out_dir),
                "%s --stack-size 1048576" % WASM3)
    if engine == "wasmtime":
        return (head + 'W() { PWD="$(ocm_pwd)" "%s" --dir "$OCM_SANDBOX"::/ "%s/$1.wasm3" "${@:2}"; }\nB() { PWD="$(ocm_pwd)" "%s" --dir "$OCM_SANDBOX"::/ "%s/busybox.wasm3" "$@"; }\n' % (WASMTIME, out_dir, WASMTIME, out_dir),
                '%s --dir "$PWD"::/' % WASMTIME)
    raise SystemExit("unknown engine " + engine)


def run_snippet(engine, out_dir, prefix, bb_dispatch, cmd, env_extra=None, timeout=120):
    sb = "/tmp/rtests/%s/%d" % (engine, int(time.time() * 1000000) % 10**9)
    os.makedirs(sb)
    env = dict(os.environ)
    env.update(HOME="/home/u", PATH="/usr/local/bin:/usr/bin:/bin", LC_ALL="C", TZ="UTC", PWD="/",
               OUT=out_dir, BB_DISPATCH=bb_dispatch, COLUMNS="80")
    env.pop("SHELL", None)
    if env_extra:
        env.update(env_extra)
    script = "set -o pipefail\nmkdir -p tmp home/u\n" + prefix + "\n" + cmd + "\n"
    t0 = time.time()
    try:
        p = subprocess.run(["bash", "-c", script], cwd=sb, env=env, capture_output=True, timeout=timeout)
        rc, out, err, to = p.returncode, p.stdout, p.stderr, False
    except subprocess.TimeoutExpired as e:
        rc, out, err, to = None, e.stdout or b"", e.stderr or b"", True
    ms = int((time.time() - t0) * 1000)
    shutil.rmtree(sb, ignore_errors=True)
    return dict(rc=rc, out=out.decode("utf-8", "replace"), err=err.decode("utf-8", "replace"), ms=ms, timeout=to)


def judge(test, r):
    problems = []
    if r["timeout"]:
        problems.append("timeout")
    elif test["rc"] is not None and r["rc"] != test["rc"]:
        problems.append("rc=%s" % r["rc"])
    if test["expect"] and not re.search(test["expect"], r["out"], re.S):
        problems.append("stdout")
    if test["expect_err"] and not re.search(test["expect_err"], r["err"], re.S):
        problems.append("stderr")
    crash = BAD.search(r["err"]) or BAD.search(r["out"])
    if crash:
        problems.append("crash:" + crash.group(0))
    return problems


def version_tests(out_dir):
    mods = sorted(f[:-6] for f in os.listdir(out_dir) if f.endswith(".wasm3"))
    covered = set(m for tt in T for m in tt["modules"])
    for m in mods:
        if m in covered or m == "busybox":
            continue
        T.append(dict(id="version-" + m, modules=[m], cmd="W %s --version" % m,
                      expect=r"\b%s\b" % re.escape(m), rc=0, expect_err=None, severity="info"))


def busybox_applets(engine, out_dir, prefix, bb_dispatch):
    r = run_snippet(engine, out_dir, prefix, bb_dispatch, "B --list")
    return [l.strip() for l in r["out"].split("\n") if l.strip()]


def busybox_smoke(engine, out_dir, prefix, bb_dispatch, applets):
    """every applet: `busybox <applet> --help` must not crash the interpreter"""
    res = {}
    for a in applets:
        r = run_snippet(engine, out_dir, prefix, bb_dispatch, "B %s --help </dev/null" % a, timeout=30)
        bad = BAD.search(r["err"]) or BAD.search(r["out"]) or r["timeout"]
        if bad:
            res[a] = bad.group(0) if hasattr(bad, "group") else "timeout"
    return res


def latency(engine, out_dir, prefix, bb_dispatch, cmd, n=20):
    r0 = run_snippet(engine, out_dir, prefix, bb_dispatch, cmd)
    if r0["rc"] != 0:
        return None
    t0 = time.time()
    for _ in range(n):
        run_snippet(engine, out_dir, prefix, bb_dispatch, cmd)
    return round((time.time() - t0) * 1000.0 / n, 1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--engines", default="wasm3-ios,wasm3,wasmtime")
    ap.add_argument("--filter", default=None)
    ap.add_argument("--out", default="/out")
    ap.add_argument("--results", default="/logs/results.json")
    ap.add_argument("--skip-slow", action="store_true")
    ap.add_argument("--version-only", action="store_true")
    a = ap.parse_args()
    out_dir = os.path.abspath(a.out)
    if not a.version_only:
        version_tests(out_dir)
    tests = [tt for tt in T if not a.filter or re.search(a.filter, tt["id"]) or any(m == a.filter for m in tt["modules"])]
    results = dict(engines={}, tests={tt["id"]: tt for tt in tests})
    os.makedirs("/tmp/rtests", exist_ok=True)
    for engine in a.engines.split(","):
        prefix, bb_dispatch = engine_prefix(engine, out_dir)
        E = dict(results={})
        print("== %s ==" % engine, flush=True)
        for tt in tests:
            if a.skip_slow and tt["id"] in ("sleep-1s", "bb-sleep"):
                continue
            r = run_snippet(engine, out_dir, prefix, bb_dispatch, tt["cmd"],
                            timeout=600 if tt["id"].startswith("openssl-req") else 120)
            problems = judge(tt, r)
            E["results"][tt["id"]] = dict(pass_=not problems, problems=problems, rc=r["rc"], ms=r["ms"],
                                          out=r["out"][:600], err=r["err"][:600])
            print("%-4s %-28s %s" % ("ok" if not problems else "FAIL", tt["id"], ",".join(problems)), flush=True)
        if "busybox" in os.listdir(out_dir) and not a.version_only:
            E["busybox_applets"] = busybox_applets(engine, out_dir, prefix, bb_dispatch)
            E["busybox_smoke_failures"] = busybox_smoke(engine, out_dir, prefix, bb_dispatch, E["busybox_applets"])
        if not a.skip_slow and not a.version_only:
            E["latency_ms"] = {
                "true": latency(engine, out_dir, prefix, bb_dispatch, "W true"),
                "seq": latency(engine, out_dir, prefix, bb_dispatch, "W seq 1 5"),
                "openssl-version": latency(engine, out_dir, prefix, bb_dispatch, "W openssl version"),
                "busybox-true": latency(engine, out_dir, prefix, bb_dispatch, "B true"),
            }
        results["engines"][engine] = E
    results["native_latency_ms"] = {}
    t0 = time.time()
    for _ in range(20):
        subprocess.run(["true"])
    results["native_latency_ms"]["true"] = round((time.time() - t0) * 1000 / 20, 1)
    t0 = time.time()
    for _ in range(20):
        subprocess.run(["seq", "1", "5"], capture_output=True)
    results["native_latency_ms"]["seq"] = round((time.time() - t0) * 1000 / 20, 1)
    os.makedirs(os.path.dirname(a.results), exist_ok=True)
    with open(a.results, "w") as f:
        json.dump(results, f, indent=1)
    npass = sum(1 for e in results["engines"].values() for r in e["results"].values() if r["pass_"])
    print("passed %d/%d test runs; results in %s" % (npass, sum(len(e["results"]) for e in results["engines"].values()), a.results))


if __name__ == "__main__":
    main()
