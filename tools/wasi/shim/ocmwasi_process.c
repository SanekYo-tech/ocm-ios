/*
 * ocmwasi - compatibility layer for WASI preview 1 / wasi-libc 34.
 *
 * wasi-libc deliberately leaves out the parts of POSIX that WASI cannot
 * implement: processes, users, signals, ttys, sockets... and wasi-libc 34 no
 * longer even defines the symbols (fork, execve, waitpid, sigaction, getuid,
 * getpwuid, ...). GNU code expects them to link. Each stub fails with a
 * realistic errno or returns a harmless constant, so that tools degrade the
 * same way they would on a constrained Unix instead of failing to build.
 *
 * One object file per group, archived as libocmwasi.a: the linker only pulls
 * the groups a program actually references, so this can never clash with a
 * replacement the program ships itself (e.g. gnulib's).
 *
 * Nothing here can make fork() work: on iOS, commands run as threads inside
 * the app (ios_system) and a WebAssembly module cannot spawn anything.
 * posix_spawn* is deliberately NOT provided: gnulib ships a complete
 * replacement built on fork/exec (which then fails at run time), and a
 * system <spawn.h> would only confuse gnulib's header wrapper.
 */

#include <errno.h>
#include <stddef.h>
#include <sys/types.h>

/* ---- processes ---------------------------------------------------------- */

pid_t fork(void) { errno = ENOSYS; return -1; }
pid_t vfork(void) { errno = ENOSYS; return -1; }

int execve(const char *path, char *const argv[], char *const envp[])
{
    (void)argv; (void)envp;
    (void)path;
    errno = ENOSYS;
    return -1;
}

int execv(const char *path, char *const argv[]) { (void)argv; (void)path; errno = ENOSYS; return -1; }
int execvp(const char *file, char *const argv[]) { (void)argv; (void)file; errno = ENOSYS; return -1; }
int execvpe(const char *file, char *const argv[], char *const envp[]) { (void)argv; (void)envp; (void)file; errno = ENOSYS; return -1; }

int execl(const char *path, const char *arg, ...)
{
    (void)arg; (void)path;
    errno = ENOSYS;
    return -1;
}

int execlp(const char *file, const char *arg, ...)
{
    (void)arg; (void)file;
    errno = ENOSYS;
    return -1;
}

int execle(const char *path, const char *arg, ...)
{
    (void)arg; (void)path;
    errno = ENOSYS;
    return -1;
}

pid_t waitpid(pid_t pid, int *status, int options)
{
    (void)pid; (void)options;
    if (status) *status = 0;
    errno = ECHILD;
    return -1;
}

pid_t wait(int *status) { return waitpid(-1, status, 0); }

int system(const char *command) { (void)command; errno = ENOSYS; return -1; }

/* popen()/pclose(): declared by wasi-libc but not defined. */
struct _IO_FILE;
struct _IO_FILE *popen(const char *command, const char *type)
{
    (void)command; (void)type;
    errno = ENOSYS;
    return NULL;
}
int pclose(struct _IO_FILE *stream) { (void)stream; errno = ENOSYS; return -1; }
