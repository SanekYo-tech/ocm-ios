/*
 * ocmwasi - resource limits: WASI has none.
 *
 * gnulib's getdtablesize() asks for RLIMIT_NOFILE when getrlimit() exists.
 * There is no such limit here (descriptors are the host's), so report a
 * fixed, generous one; everything else is EINVAL. Nothing can be changed.
 */

#include <errno.h>
#include <sys/resource.h>

int getrlimit(int resource, struct rlimit *rlim)
{
    if (resource == RLIMIT_NOFILE) {
        rlim->rlim_cur = 4096;
        rlim->rlim_max = 4096;
        return 0;
    }
    errno = EINVAL;
    return -1;
}

int setrlimit(int resource, const struct rlimit *rlim)
{
    (void)resource; (void)rlim;
    errno = EPERM;
    return -1;
}
