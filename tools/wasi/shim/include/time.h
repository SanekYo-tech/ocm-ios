/*
 * Completion of wasi-libc's <time.h>:
 *  - tzset() was removed (only UTC exists); no-op in libocmwasi.a.
 *  - the SVID `timezone` variable (seconds west of UTC) that old code such as
 *    Info-ZIP unzip reads; always 0 here.
 *  - clock_settime(): there is no clock to set; fails with EPERM.
 */
#ifndef OCM_WASI_TIME_H
#define OCM_WASI_TIME_H

#include_next <time.h>

void tzset(void);

#ifndef OCM_WASI_TIMEZONE_DECLARED
#define OCM_WASI_TIMEZONE_DECLARED
extern long timezone;
#endif

int clock_settime(clockid_t clock_id, const struct timespec *tp);
int settimeofday(const struct timeval *tv, const void *tz);
int adjtime(const struct timeval *delta, struct timeval *olddelta);

#endif /* OCM_WASI_TIME_H */
