/*
 * Completion headers for the POSIX pieces that wasi-libc 34 leaves out and
 * that busybox's libbb.h (compiled for every applet) includes unconditionally.
 * The functions are stubs in shim/ocmwasi_unix_stubs.c: WASI has no mount
 * table, no utmp accounting, no shadow passwords, no prctl/sendfile.
 */
#ifndef OCM_WASI_UNIX_H
#define OCM_WASI_UNIX_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
#include <time.h>

/* <sys/statfs.h> */
typedef struct { int val[2]; } fsid_t;
struct statfs {
    unsigned long f_type, f_bsize, f_blocks, f_bfree, f_bavail, f_files, f_ffree;
    fsid_t f_fsid;
    unsigned long f_namelen, f_frsize, f_flags;
    unsigned long f_spare[4];
};
int statfs(const char *path, struct statfs *buf);
int fstatfs(int fd, struct statfs *buf);

/* <utmp.h> / <utmpx.h> */
#define UT_LINESIZE 32
#define UT_NAMESIZE 32
#define UT_HOSTSIZE 256
#define UT_UNKNOWN 0
#define RUN_LVL 1
#define BOOT_TIME 2
#define NEW_TIME 3
#define OLD_TIME 4
#define INIT_PROCESS 5
#define LOGIN_PROCESS 6
#define USER_PROCESS 7
#define DEAD_PROCESS 8
#define ACCOUNTING 9

struct exit_status { short int e_termination; short int e_exit; };

struct utmp {
    short ut_type;
    pid_t ut_pid;
    char ut_line[UT_LINESIZE];
    char ut_id[4];
    char ut_user[UT_NAMESIZE];
    char ut_host[UT_HOSTSIZE];
    struct exit_status ut_exit;
    long ut_session;
    struct timeval ut_tv;
    int32_t ut_addr_v6[4];
    char __unused[20];
};
struct utmpx {
    short ut_type;
    pid_t ut_pid;
    char ut_line[UT_LINESIZE];
    char ut_id[4];
    char ut_user[UT_NAMESIZE];
    char ut_host[UT_HOSTSIZE];
    struct exit_status ut_exit;
    long ut_session;
    struct timeval ut_tv;
    int32_t ut_addr_v6[4];
    char __unused[20];
};

void utmpname(const char *file);
void utmpxname(const char *file);
struct utmp *getutent(void);
struct utmp *getutid(const struct utmp *ut);
struct utmp *getutline(const struct utmp *ut);
struct utmp *pututline(const struct utmp *ut);
void setutent(void);
void endutent(void);
int getutent_r(struct utmp *ut, struct utmp **utbuf);
struct utmpx *getutxent(void);
struct utmpx *getutxid(const struct utmpx *ut);
struct utmpx *getutxline(const struct utmpx *ut);
struct utmpx *pututxline(const struct utmpx *ut);
void setutxent(void);
void endutxent(void);
void updwtmp(const char *file, const struct utmp *ut);
void updwtmpx(const char *file, const struct utmpx *ut);
void logwtmp(const char *line, const char *name, const char *host);

/* <sys/prctl.h> */
#define PR_SET_PDEATHSIG 1
#define PR_GET_PDEATHSIG 2
#define PR_GET_DUMPABLE 3
#define PR_SET_DUMPABLE 4
#define PR_SET_NAME 15
#define PR_GET_NAME 16
#define PR_SET_SECCOMP 22
#define PR_SET_NO_NEW_PRIVS 38
#define PR_SET_CHILD_SUBREAPER 36
#define PR_GET_CHILD_SUBREAPER 37
int prctl(int option, ...);

/* <sys/sendfile.h> */
ssize_t sendfile(int out_fd, int in_fd, off_t *offset, size_t count);

#endif /* OCM_WASI_UNIX_H */
