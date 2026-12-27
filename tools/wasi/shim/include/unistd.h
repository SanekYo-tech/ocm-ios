/*
 * Completion of wasi-libc's <unistd.h> (in front of the system headers).
 *
 * wasi-libc 34 dropped the *declarations* of the process/user identity
 * functions; GNU code and xz, sed, bzip2 still call them. They are provided
 * by libocmwasi.a (fixed values: WASI has no users, see
 * shim/ocmwasi_identity.c). Prototypes are the POSIX ones, so that a header
 * that does declare one of them (under some feature-test macro) can repeat it.
 */
#ifndef OCM_WASI_UNISTD_H
#define OCM_WASI_UNISTD_H

#include_next <unistd.h>

#include <stddef.h>
#include <sys/types.h>

uid_t getuid(void);
uid_t geteuid(void);
gid_t getgid(void);
gid_t getegid(void);
pid_t getppid(void);
pid_t getpgrp(void);
char *getlogin(void);
char *ttyname(int fd);
int ttyname_r(int fd, char *buf, size_t buflen);
int getlogin_r(char *name, size_t size);
int fchdir(int fd);
int chown(const char *path, uid_t owner, gid_t group);
int lchown(const char *path, uid_t owner, gid_t group);
int fchown(int fd, uid_t owner, gid_t group);
unsigned int alarm(unsigned int seconds);

/* isatty(): exists in wasi-libc (always 0 here) but is not declared */
int isatty(int fd);

/* processes: declared so that code compiles; fork/exec always fail (ENOSYS),
 * see shim/ocmwasi_process.c */
pid_t fork(void);
pid_t vfork(void);
int execve(const char *path, char *const argv[], char *const envp[]);
int execv(const char *path, char *const argv[]);
int execvp(const char *file, char *const argv[]);
int execl(const char *path, const char *arg, ...);
int execlp(const char *file, const char *arg, ...);
int system(const char *command);

/* groups and descriptor limits: not declared by wasi-libc; libocmwasi.a
 * answers "no supplementary groups" and a fixed table size */
int getgroups(int size, gid_t list[]);
int getdtablesize(void);
int initgroups(const char *user, gid_t group);

/* privilege changes: always fail (EPERM) */
int setuid(uid_t uid);
int seteuid(uid_t uid);
int setgid(gid_t gid);
int setegid(gid_t gid);
int setpgid(pid_t pid, pid_t pgid);
pid_t getpgrp(void);
int setresuid(uid_t ruid, uid_t euid, uid_t suid);
int setresgid(gid_t rgid, gid_t egid, gid_t sgid);
int setgroups(int size, const gid_t *list);
pid_t setsid(void);
int sethostname(const char *name, size_t len);
int setdomainname(const char *name, size_t len);

/* sync(): no file cache to flush, nothing to do */
void sync(void);
int syncfs(int fd);

/* more process/session plumbing: a single unprivileged process */
int chroot(const char *path);
pid_t setsid(void);
int setpgrp(void);
pid_t getsid(pid_t pid);
int getgrouplist(const char *user, gid_t group, gid_t *groups, int *ngroups);

#endif /* OCM_WASI_UNISTD_H */
