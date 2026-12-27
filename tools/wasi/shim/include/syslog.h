/*
 * <syslog.h> for WASI: wasi-libc has none (system logging needs a socket to
 * /dev/log). busybox's logging applets select FEATURE_SYSLOG and call
 * syslog(); the functions are no-ops in libocmwasi.a, so such messages are
 * dropped instead of breaking the build. The priority/facility names follow
 * glibc/musl; busybox carries its own name tables (SYSLOG_NAMES).
 */
#ifndef OCM_WASI_SYSLOG_H
#define OCM_WASI_SYSLOG_H

#include <stdarg.h>

#define LOG_PID    0x01
#define LOG_CONS   0x02
#define LOG_ODELAY 0x04
#define LOG_NDELAY 0x08
#define LOG_NOWAIT 0x10
#define LOG_PERROR 0x20

#define LOG_EMERG   0
#define LOG_ALERT   1
#define LOG_CRIT    2
#define LOG_ERR     3
#define LOG_WARNING 4
#define LOG_NOTICE  5
#define LOG_INFO    6
#define LOG_DEBUG   7

#define LOG_MASK(pri)   (1 << (pri))
#define LOG_UPTO(pri)   ((1 << ((pri) + 1)) - 1)
#define LOG_PRIMASK     0x07
#define LOG_FACMASK     0x7f8
#define LOG_NFACILITIES 24
#define LOG_PRI(p)      ((p) & LOG_PRIMASK)
#define LOG_MAKEPRI(fac, pri) (((fac) << 3) | (pri))
#define INTERNAL_NOPRI  0x10
#define INTERNAL_MARK   LOG_NFACILITIES

#define LOG_KERN    (0 << 3)
#define LOG_USER    (1 << 3)
#define LOG_MAIL    (2 << 3)
#define LOG_DAEMON  (3 << 3)
#define LOG_AUTH    (4 << 3)
#define LOG_SYSLOG  (5 << 3)
#define LOG_LPR     (6 << 3)
#define LOG_NEWS    (7 << 3)
#define LOG_UUCP    (8 << 3)
#define LOG_CRON    (9 << 3)
#define LOG_AUTHPRIV (10 << 3)
#define LOG_FTP     (11 << 3)
#define LOG_LOCAL0  (16 << 3)
#define LOG_LOCAL1  (17 << 3)
#define LOG_LOCAL2  (18 << 3)
#define LOG_LOCAL3  (19 << 3)
#define LOG_LOCAL4  (20 << 3)
#define LOG_LOCAL5  (21 << 3)
#define LOG_LOCAL6  (22 << 3)
#define LOG_LOCAL7  (23 << 3)

/* With SYSLOG_NAMES defined (glibc convention, used by busybox's
 * syslogd_and_logger.c), the header also defines the CODE type and the two
 * name tables instead of only declaring the functions. */
#ifdef SYSLOG_NAMES
typedef struct {
    const char *c_name;
    int c_val;
} CODE;
static const CODE prioritynames[] = {
    { "emerg", LOG_EMERG }, { "alert", LOG_ALERT }, { "crit", LOG_CRIT },
    { "err", LOG_ERR }, { "warning", LOG_WARNING }, { "notice", LOG_NOTICE },
    { "info", LOG_INFO }, { "debug", LOG_DEBUG }, { NULL, -1 }
};
static const CODE facilitynames[] = {
    { "kern", LOG_KERN }, { "user", LOG_USER }, { "mail", LOG_MAIL },
    { "daemon", LOG_DAEMON }, { "auth", LOG_AUTH }, { "syslog", LOG_SYSLOG },
    { "lpr", LOG_LPR }, { "news", LOG_NEWS }, { "uucp", LOG_UUCP },
    { "cron", LOG_CRON }, { "authpriv", LOG_AUTHPRIV }, { "ftp", LOG_FTP },
    { "local0", LOG_LOCAL0 }, { "local1", LOG_LOCAL1 }, { "local2", LOG_LOCAL2 },
    { "local3", LOG_LOCAL3 }, { "local4", LOG_LOCAL4 }, { "local5", LOG_LOCAL5 },
    { "local6", LOG_LOCAL6 }, { "local7", LOG_LOCAL7 }, { NULL, -1 }
};
#endif

void openlog(const char *ident, int logopt, int facility);
void syslog(int priority, const char *format, ...);
void vsyslog(int priority, const char *format, va_list ap);
void closelog(void);
int setlogmask(int maskmask);

#endif /* OCM_WASI_SYSLOG_H */
