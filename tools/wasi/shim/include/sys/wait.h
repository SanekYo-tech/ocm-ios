/*
 * <sys/wait.h> for WASI: wasi-libc has none (no processes). Provides the
 * status macros and the wait() prototypes; waitpid() itself comes from
 * libocmwasi.a and always fails with ECHILD.
 */
#ifndef OCM_WASI_SYS_WAIT_H
#define OCM_WASI_SYS_WAIT_H

#include <sys/types.h>

#define WNOHANG   1
#define WUNTRACED 2
#define WCONTINUED 8

#define WEXITSTATUS(status) (((status) & 0xff00) >> 8)
#define WTERMSIG(status)    ((status) & 0x7f)
#define WSTOPSIG(status)    WEXITSTATUS(status)
#define WIFEXITED(status)   (WTERMSIG(status) == 0)
#define WIFSTOPPED(status)  ((status) & 0xff) == 0x7f
#define WIFSIGNALED(status) (((status) & 0x7f) + 1 > 1 && ((status) & 0x7f) != 0x7f)
#define WIFCONTINUED(status) ((status) == 0xffff)
#define WCOREDUMP(status)   ((status) & 0x80)

pid_t wait(int *status);
pid_t waitpid(pid_t pid, int *status, int options);

#endif /* OCM_WASI_SYS_WAIT_H */
