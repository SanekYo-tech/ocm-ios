/*
 * Completion of wasi-libc's <sys/resource.h>: the header exists but only for
 * getrusage(); struct rlimit, rlim_t and the RLIMIT_* names are not defined.
 * gnulib (getdtablesize) reads RLIMIT_NOFILE when getrlimit() is available:
 * it is provided by libocmwasi.a with a fixed, generous answer.
 */
#ifndef OCM_WASI_SYS_RESOURCE_H
#define OCM_WASI_SYS_RESOURCE_H

#include_next <sys/resource.h>

#include <sys/time.h>

typedef unsigned long long rlim_t;

struct rlimit {
    rlim_t rlim_cur;
    rlim_t rlim_max;
};

#define RLIM_INFINITY (~(rlim_t)0)
#define RLIM_SAVED_MAX RLIM_INFINITY
#define RLIM_SAVED_CUR RLIM_INFINITY

#define RLIMIT_CPU       0
#define RLIMIT_FSIZE     1
#define RLIMIT_DATA      2
#define RLIMIT_STACK     3
#define RLIMIT_CORE      4
#define RLIMIT_RSS       5
#define RLIMIT_NPROC     6
#define RLIMIT_NOFILE    7
#define RLIMIT_MEMLOCK   8
#define RLIMIT_AS        9
#define RLIMIT_LOCKS     10
#define RLIMIT_SIGPENDING 11
#define RLIMIT_MSGQUEUE  12
#define RLIMIT_NICE      13
#define RLIMIT_RTPRIO    14
#define RLIMIT_RTTIME    15

#define RLIM_NLIMITS     16

int getrlimit(int resource, struct rlimit *rlim);
int setrlimit(int resource, const struct rlimit *rlim);

#endif /* OCM_WASI_SYS_RESOURCE_H */
