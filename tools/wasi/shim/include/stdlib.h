/*
 * Completion of wasi-libc's <stdlib.h>:
 *  - mkstemp()/mkdtemp() were removed from wasi-libc 34 (GNU code ships
 *    gnulib's; Info-ZIP does not). Implemented by libocmwasi.a.
 *  - mktemp(): the obsolete, insecure variant that busybox's mktemp uses.
 *  - qsort_r() exists (GNU signature, verified by gnulib's configure probe)
 *    but is not declared.
 *  - pseudo-terminals: none in WASI. Declared so that code compiles;
 *    posix_openpt() fails, grantpt()/unlockpt() are no-ops, ptsname() is NULL.
 */
#ifndef OCM_WASI_STDLIB_H
#define OCM_WASI_STDLIB_H

#include_next <stdlib.h>

int mkstemp(char *template);
char *mkdtemp(char *template);
char *mktemp(char *template);

void qsort_r(void *base, size_t nmemb, size_t size,
             int (*compar)(const void *, const void *, void *), void *arg);

#define PTM_PATH "/dev/ptmx"
int posix_openpt(int flags);
int grantpt(int fd);
int unlockpt(int fd);
char *ptsname(int fd);
int ptsname_r(int fd, char *buf, size_t buflen);

#endif /* OCM_WASI_STDLIB_H */
