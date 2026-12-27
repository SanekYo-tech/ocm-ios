/*
 * <pwd.h> for WASI: wasi-libc 34 has none (no users). GNU code such as
 * gnulib's idcache.c includes it unconditionally; the lookup functions are
 * provided by libocmwasi.a and report "no such user" (ENOENT).
 */
#ifndef OCM_WASI_PWD_H
#define OCM_WASI_PWD_H

#include <stddef.h>
#include <sys/types.h>

struct passwd {
    char *pw_name;
    char *pw_passwd;
    uid_t pw_uid;
    gid_t pw_gid;
    char *pw_gecos;
    char *pw_dir;
    char *pw_shell;
};

struct passwd *getpwnam(const char *name);
struct passwd *getpwuid(uid_t uid);
int getpwnam_r(const char *name, struct passwd *pwd, char *buf, size_t buflen, struct passwd **result);
int getpwuid_r(uid_t uid, struct passwd *pwd, char *buf, size_t buflen, struct passwd **result);
struct passwd *getpwent(void);
void setpwent(void);
void endpwent(void);

#endif /* OCM_WASI_PWD_H */
