/*
 * Completion of wasi-libc's <stdio.h>: popen()/pclose() are only declared in
 * the upstream (non-WASI) variant of the header. They are provided by
 * libocmwasi.a and always fail (no processes).
 */
#ifndef OCM_WASI_STDIO_H
#define OCM_WASI_STDIO_H

#include_next <stdio.h>

FILE *popen(const char *command, const char *type);
int pclose(FILE *stream);

#endif /* OCM_WASI_STDIO_H */
