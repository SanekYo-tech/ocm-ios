/*
 * ocmwasi - mount table: none. setmntent() fails (ENOENT), see
 * shim/include/mntent.h.
 */

#include <errno.h>
#include <mntent.h>

FILE *setmntent(const char *file, const char *mode) { (void)file; (void)mode; errno = ENOENT; return NULL; }
struct mntent *getmntent(FILE *fp) { (void)fp; return NULL; }
struct mntent *getmntent_r(FILE *fp, struct mntent *mntbuf, char *buf, int buflen) { (void)fp; (void)mntbuf; (void)buf; (void)buflen; return NULL; }
int addmntent(FILE *fp, const struct mntent *mnt) { (void)fp; (void)mnt; errno = EPERM; return 1; }
int endmntent(FILE *fp) { (void)fp; return 1; }
char *hasmntopt(const struct mntent *mnt, const char *opt) { (void)mnt; (void)opt; return NULL; }
