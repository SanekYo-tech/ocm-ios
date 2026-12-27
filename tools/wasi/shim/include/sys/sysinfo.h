/*
 * wasi-libc's <sys/sysinfo.h> declares sysinfo() and defines struct sysinfo,
 * but nothing in libc.a defines sysinfo(). It is implemented in
 * libocmwasi.a (shim/ocmwasi_unix_stubs.c): zeros, except what sysconf()
 * knows. This wrapper only makes the gap explicit.
 */
#ifndef OCM_WASI_SYS_SYSINFO_H
#define OCM_WASI_SYS_SYSINFO_H

#include_next <sys/sysinfo.h>

#endif /* OCM_WASI_SYS_SYSINFO_H */
