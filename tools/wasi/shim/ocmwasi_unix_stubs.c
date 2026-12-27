/*
 * ocmwasi - the Unix pieces WASI does not have, as stubs. Declarations live in
 * shim/include/ (the completion headers): no shadow passwords, no mount
 * table, no utmp accounting, no process control, no sendfile, no sockets, no
 * pseudo-terminals, no scheduler. Every function fails with the errno a
 * program would expect, or is a harmless no-op.
 */

#include <errno.h>
#include <fcntl.h>
#include <net/if.h>
#include <netdb.h>
#include <ocmwasi_unix.h>
#include <sched.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/sysinfo.h>
#include <sys/timex.h>
#include <unistd.h>

/* <sys/stat.h>: mknod()/mkfifo() are declared by wasi-libc but not defined */
int mknod(const char *pathname, mode_t mode, dev_t dev) { (void)pathname; (void)mode; (void)dev; errno = ENOSYS; return -1; }
int mkfifo(const char *pathname, mode_t mode) { (void)pathname; (void)mode; errno = ENOSYS; return -1; }

/* <sys/statfs.h>: filesystem statistics cannot be obtained */
int statfs(const char *path, struct statfs *buf) { (void)path; (void)buf; errno = ENOSYS; return -1; }
int fstatfs(int fd, struct statfs *buf) { (void)fd; (void)buf; errno = ENOSYS; return -1; }

/* <utmp.h> / <utmpx.h>: no login records */
void utmpname(const char *file) { (void)file; }
void utmpxname(const char *file) { (void)file; }
struct utmp *getutent(void) { return NULL; }
struct utmp *getutid(const struct utmp *ut) { (void)ut; return NULL; }
struct utmp *getutline(const struct utmp *ut) { (void)ut; return NULL; }
struct utmp *pututline(const struct utmp *ut) { (void)ut; return NULL; }
void setutent(void) {}
void endutent(void) {}
int getutent_r(struct utmp *ut, struct utmp **utbuf) { (void)ut; if (utbuf) *utbuf = NULL; return -1; }
struct utmpx *getutxent(void) { return NULL; }
struct utmpx *getutxid(const struct utmpx *ut) { (void)ut; return NULL; }
struct utmpx *getutxline(const struct utmpx *ut) { (void)ut; return NULL; }
struct utmpx *pututxline(const struct utmpx *ut) { (void)ut; return NULL; }
void setutxent(void) {}
void endutxent(void) {}
void updwtmp(const char *file, const struct utmp *ut) { (void)file; (void)ut; }
void updwtmpx(const char *file, const struct utmpx *ut) { (void)file; (void)ut; }
void logwtmp(const char *line, const char *name, const char *host) { (void)line; (void)name; (void)host; }

/* <sys/prctl.h> */
int prctl(int option, ...) { (void)option; errno = ENOSYS; return -1; }

/* <sys/sendfile.h> */
ssize_t sendfile(int out_fd, int in_fd, off_t *offset, size_t count)
{
    (void)out_fd; (void)in_fd; (void)offset; (void)count;
    errno = ENOSYS;
    return -1;
}

/* process identity and groups: a single unprivileged process */
int setresuid(uid_t ruid, uid_t euid, uid_t suid) { (void)ruid; (void)euid; (void)suid; errno = EPERM; return -1; }
int setresgid(gid_t rgid, gid_t egid, gid_t sgid) { (void)rgid; (void)egid; (void)sgid; errno = EPERM; return -1; }
int setgroups(int size, const gid_t *list) { (void)size; (void)list; errno = EPERM; return -1; }
pid_t setsid(void) { errno = EPERM; return -1; }
int sethostname(const char *name, size_t len) { (void)name; (void)len; errno = EPERM; return -1; }
int setdomainname(const char *name, size_t len) { (void)name; (void)len; errno = EPERM; return -1; }

/* nothing is cached, nothing to flush */
void sync(void) {}
int syncfs(int fd) { (void)fd; return 0; }
int chroot(const char *path) { (void)path; errno = EPERM; return -1; }
int setpgrp(void) { return getpgrp(); }
pid_t getsid(pid_t pid) { (void)pid; errno = ESRCH; return -1; }
int getgrouplist(const char *user, gid_t group, gid_t *groups, int *ngroups)
{
    (void)user;
    if (ngroups) {
        if (groups && *ngroups < 1) { errno = EINVAL; return -1; }
        if (groups) groups[0] = group;
        *ngroups = 1;
    }
    return 1;
}

/* <time.h>: no clock to set */
int clock_settime(clockid_t clock_id, const struct timespec *tp) { (void)clock_id; (void)tp; errno = EPERM; return -1; }
int settimeofday(const struct timeval *tv, const void *tz) { (void)tv; (void)tz; errno = EPERM; return -1; }
int adjtime(const struct timeval *delta, struct timeval *olddelta) { (void)delta; (void)olddelta; errno = EPERM; return -1; }

/* <stdlib.h>: the obsolete mktemp() and pseudo-terminals */
char *mktemp(char *template)
{
    int fd = mkstemp(template);
    if (fd < 0)
        return NULL;
    close(fd);
    unlink(template);
    return template;
}

int posix_openpt(int flags) { (void)flags; errno = ENOENT; return -1; }
int grantpt(int fd) { (void)fd; errno = EINVAL; return -1; }
int unlockpt(int fd) { (void)fd; errno = EINVAL; return -1; }
char *ptsname(int fd) { (void)fd; errno = EINVAL; return NULL; }
int ptsname_r(int fd, char *buf, size_t buflen) { (void)fd; (void)buf; (void)buflen; return EINVAL; }

/* <sched.h>: one thread, no affinity, no priorities */
int sched_setscheduler(pid_t pid, int policy, const struct sched_param *param) { (void)pid; (void)policy; (void)param; errno = ENOSYS; return -1; }
int sched_getscheduler(pid_t pid) { (void)pid; errno = ENOSYS; return -1; }
int sched_setparam(pid_t pid, const struct sched_param *param) { (void)pid; (void)param; errno = ENOSYS; return -1; }
int sched_getparam(pid_t pid, struct sched_param *param) { (void)pid; (void)param; errno = ENOSYS; return -1; }
int sched_get_priority_max(int policy) { (void)policy; errno = ENOSYS; return -1; }
int sched_get_priority_min(int policy) { (void)policy; errno = ENOSYS; return -1; }
int sched_rr_get_interval(pid_t pid, struct timespec *tv) { (void)pid; (void)tv; errno = ENOSYS; return -1; }
int sched_setaffinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask) { (void)pid; (void)cpusetsize; (void)mask; errno = ENOSYS; return -1; }
int sched_getaffinity(pid_t pid, size_t cpusetsize, cpu_set_t *mask)
{
    (void)pid;
    if (cpusetsize < sizeof(cpu_set_t)) { errno = EINVAL; return -1; }
    CPU_ZERO(mask);
    CPU_SET(0, mask);
    return 0;
}

/* <sys/sysinfo.h>: zeros, except what sysconf() knows */
int sysinfo(struct sysinfo *info)
{
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    __builtin_memset(info, 0, sizeof *info);
    info->procs = (unsigned short)(n > 0 ? n : 1);
    info->mem_unit = 1;
    return 0;
}

/* <sys/socket.h>: no sockets */
int socket(int domain, int type, int protocol) { (void)domain; (void)type; (void)protocol; errno = EAFNOSUPPORT; return -1; }
int bind(int fd, const struct sockaddr *addr, socklen_t len) { (void)fd; (void)addr; (void)len; errno = EBADF; return -1; }
int connect(int fd, const struct sockaddr *addr, socklen_t len) { (void)fd; (void)addr; (void)len; errno = EBADF; return -1; }
int listen(int fd, int backlog) { (void)fd; (void)backlog; errno = EBADF; return -1; }
int accept(int fd, struct sockaddr *addr, socklen_t *len) { (void)fd; (void)addr; (void)len; errno = EBADF; return -1; }
int accept4(int fd, struct sockaddr *addr, socklen_t *len, int flags) { (void)fd; (void)addr; (void)len; (void)flags; errno = EBADF; return -1; }
ssize_t send(int fd, const void *buf, size_t len, int flags) { (void)fd; (void)buf; (void)len; (void)flags; errno = EBADF; return -1; }
ssize_t recv(int fd, void *buf, size_t len, int flags) { (void)fd; (void)buf; (void)len; (void)flags; errno = EBADF; return -1; }
ssize_t sendto(int fd, const void *buf, size_t len, int flags, const struct sockaddr *addr, socklen_t alen) { (void)fd; (void)buf; (void)len; (void)flags; (void)addr; (void)alen; errno = EBADF; return -1; }
ssize_t recvfrom(int fd, void *buf, size_t len, int flags, struct sockaddr *addr, socklen_t *alen) { (void)fd; (void)buf; (void)len; (void)flags; (void)addr; (void)alen; errno = EBADF; return -1; }
ssize_t sendmsg(int fd, const struct msghdr *msg, int flags) { (void)fd; (void)msg; (void)flags; errno = EBADF; return -1; }
ssize_t recvmsg(int fd, struct msghdr *msg, int flags) { (void)fd; (void)msg; (void)flags; errno = EBADF; return -1; }
int shutdown(int fd, int how) { (void)fd; (void)how; errno = ENOTSOCK; return -1; }
int getsockname(int fd, struct sockaddr *addr, socklen_t *len) { (void)fd; (void)addr; (void)len; errno = ENOTSOCK; return -1; }
int getpeername(int fd, struct sockaddr *addr, socklen_t *len) { (void)fd; (void)addr; (void)len; errno = ENOTSOCK; return -1; }
int setsockopt(int fd, int level, int optname, const void *optval, socklen_t optlen) { (void)fd; (void)level; (void)optname; (void)optval; (void)optlen; errno = ENOTSOCK; return -1; }
int getsockopt(int fd, int level, int optname, void *optval, socklen_t *optlen) { (void)fd; (void)level; (void)optname; (void)optval; (void)optlen; errno = ENOTSOCK; return -1; }
int socketpair(int domain, int type, int protocol, int sv[2]) { (void)domain; (void)type; (void)protocol; (void)sv; errno = EAFNOSUPPORT; return -1; }

/* <netdb.h> */
const char *hstrerror(int err) { (void)err; return "Unknown error"; }

/* <sys/file.h>: advisory file locking needs fcntl() commands WASI lacks */
int flock(int fd, int operation) { (void)fd; (void)operation; errno = ENOSYS; return -1; }

/* <sys/timex.h>: no kernel clock to adjust */
int adjtimex(struct timex *buf) { (void)buf; errno = EPERM; return -1; }
int clock_adjtime(clockid_t clk_id, struct timex *buf) { (void)clk_id; (void)buf; errno = EPERM; return -1; }
int ntp_gettime(struct ntptimeval *ntv) { (void)ntv; errno = ENOSYS; return -1; }

/* <net/if.h>: no interfaces */
unsigned int if_nametoindex(const char *ifname) { (void)ifname; return 0; }
char *if_indextoname(unsigned int ifindex, char *ifname) { (void)ifindex; (void)ifname; return NULL; }
struct if_nameindex *if_nameindex(void) { return NULL; }
void if_freenameindex(struct if_nameindex *ptr) { (void)ptr; }
