/*
 * ocmwasi - system logging: no-ops. WASI has no sockets, hence no /dev/log.
 * Messages that tools would send to syslog are dropped (declared in
 * shim/include/syslog.h).
 */

#include <stdarg.h>
#include <stddef.h>
#include <syslog.h>

void openlog(const char *ident, int logopt, int facility) { (void)ident; (void)logopt; (void)facility; }

void vsyslog(int priority, const char *format, va_list ap)
{
    (void)priority; (void)format; (void)ap;
}

void syslog(int priority, const char *format, ...)
{
    (void)priority; (void)format;
}

void closelog(void) {}

int setlogmask(int maskmask)
{
    (void)maskmask;
    return 0xff;
}
