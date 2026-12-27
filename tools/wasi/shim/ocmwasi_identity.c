/*
 * ocmwasi - identity: users and groups do not exist in WASI.
 *
 * There is no /etc/passwd and no uids on iOS either (every file belongs to
 * "mobile", uid 501). Reporting a fixed non-root identity keeps tools on the
 * non-root code paths (e.g. tar does not try to restore ownership), and user
 * and group lookups fail so that names stay numeric.
 *
 * wasi-libc 34 has no <pwd.h>/<grp.h> and no user/group database functions at
 * all; shim/include/ provides the two headers, the functions live here.
 */

#include <errno.h>
#include <grp.h>
#include <pwd.h>
#include <stddef.h>
#include <unistd.h>

#define OCM_MOBILE_ID 501

uid_t getuid(void) { return OCM_MOBILE_ID; }
uid_t geteuid(void) { return OCM_MOBILE_ID; }
gid_t getgid(void) { return OCM_MOBILE_ID; }
gid_t getegid(void) { return OCM_MOBILE_ID; }
pid_t getppid(void) { return 1; }

int setuid(uid_t uid) { (void)uid; errno = EPERM; return -1; }
int seteuid(uid_t uid) { (void)uid; errno = EPERM; return -1; }
int setgid(gid_t gid) { (void)gid; errno = EPERM; return -1; }
int setegid(gid_t gid) { (void)gid; errno = EPERM; return -1; }
int setpgid(pid_t pid, pid_t pgid) { (void)pid; (void)pgid; errno = EPERM; return -1; }
pid_t getpgrp(void) { return 1; }
int initgroups(const char *user, gid_t group) { (void)user; (void)group; errno = EPERM; return -1; }
int getgroups(int size, gid_t list[]) { (void)size; (void)list; return 0; }

char *getlogin(void) { errno = ENOENT; return NULL; }

/* No controlling terminal: stdio is whatever ios_system wired up. */
char *ttyname(int fd) { (void)fd; errno = ENOTTY; return NULL; }
int ttyname_r(int fd, char *buf, size_t buflen) { (void)fd; (void)buf; (void)buflen; return ENOTTY; }

/* No user/group database: every lookup fails, names stay numeric. */
struct passwd *getpwuid(uid_t uid) { (void)uid; errno = ENOENT; return NULL; }
struct passwd *getpwnam(const char *name) { (void)name; errno = ENOENT; return NULL; }
struct passwd *getpwent(void) { errno = ENOENT; return NULL; }
void setpwent(void) {}
void endpwent(void) {}

int getpwuid_r(uid_t uid, struct passwd *pwd, char *buf, size_t buflen, struct passwd **result)
{
    (void)uid; (void)pwd; (void)buf; (void)buflen;
    if (result) *result = NULL;
    return ENOENT;
}

int getlogin_r(char *name, size_t size) { (void)name; (void)size; errno = ENXIO; return ENXIO; }

int getpwnam_r(const char *name, struct passwd *pwd, char *buf, size_t buflen, struct passwd **result)
{
    (void)name; (void)pwd; (void)buf; (void)buflen;
    if (result) *result = NULL;
    return ENOENT;
}

struct group *getgrgid(gid_t gid) { (void)gid; errno = ENOENT; return NULL; }
struct group *getgrnam(const char *name) { (void)name; errno = ENOENT; return NULL; }
struct group *getgrent(void) { errno = ENOENT; return NULL; }
void setgrent(void) {}
void endgrent(void) {}

int getgrnam_r(const char *name, struct group *grp, char *buf, size_t buflen, struct group **result)
{
    (void)name; (void)grp; (void)buf; (void)buflen;
    if (result) *result = NULL;
    return ENOENT;
}

int getgrgid_r(gid_t gid, struct group *grp, char *buf, size_t buflen, struct group **result)
{
    (void)gid; (void)grp; (void)buf; (void)buflen;
    if (result) *result = NULL;
    return ENOENT;
}
