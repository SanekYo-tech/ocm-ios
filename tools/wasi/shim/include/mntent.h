/*
 * <mntent.h> for WASI (not in wasi-libc 34): the mount-table interface that
 * busybox's mount/df code includes. There is no mount table; setmntent()
 * always fails. Implementations in shim/ocmwasi_mntent.c.
 */
#ifndef OCM_WASI_MNTENT_H
#define OCM_WASI_MNTENT_H

#include <stdio.h>

#define MNTTAB "/etc/fstab"
#define MOUNTED "/etc/mtab"

#define MNTTYPE_IGNORE "ignore"

struct mntent {
    char *mnt_fsname;
    char *mnt_dir;
    char *mnt_type;
    char *mnt_opts;
    int mnt_freq;
    int mnt_passno;
};

FILE *setmntent(const char *file, const char *mode);
struct mntent *getmntent(FILE *fp);
struct mntent *getmntent_r(FILE *fp, struct mntent *mntbuf, char *buf, int buflen);
int addmntent(FILE *fp, const struct mntent *mnt);
int endmntent(FILE *fp);
char *hasmntopt(const struct mntent *mnt, const char *opt);

#endif /* OCM_WASI_MNTENT_H */
