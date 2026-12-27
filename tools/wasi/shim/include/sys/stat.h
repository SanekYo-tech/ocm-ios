/*
 * Completion of wasi-libc's <sys/stat.h>: umask(), mkfifo() and mknod() are
 * no longer declared (umask is implemented by libocmwasi.a, the other two by
 * wasi-libc itself and fail with ENOSYS).
 */
#ifndef OCM_WASI_SYS_STAT_H
#define OCM_WASI_SYS_STAT_H

#include_next <sys/stat.h>

#include <sys/types.h>

mode_t umask(mode_t mask);
int mkfifo(const char *pathname, mode_t mode);
int mknod(const char *pathname, mode_t mode, dev_t dev);

#endif /* OCM_WASI_SYS_STAT_H */
