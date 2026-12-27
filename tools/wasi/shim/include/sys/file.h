/*
 * <sys/file.h> for WASI (not in wasi-libc 34): advisory locking flags and
 * flock(). There are no fcntl() locks in WASI; flock() is a stub in
 * libocmwasi.a returning ENOSYS.
 */
#ifndef OCM_WASI_SYS_FILE_H
#define OCM_WASI_SYS_FILE_H

#include <sys/types.h>

#define LOCK_SH 1
#define LOCK_EX 2
#define LOCK_NB 4
#define LOCK_UN 8

int flock(int fd, int operation);

#endif /* OCM_WASI_SYS_FILE_H */
