/*
 * ocmwasi - miscellaneous pieces of POSIX that wasi-libc 34 lacks.
 */

#include <errno.h>
#include <fcntl.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

/* fchdir: WASI has no way to turn a descriptor back into a path. Programs
 * that need it (job-control shells) cannot work anyway. */
int fchdir(int fd) { (void)fd; errno = ENOSYS; return -1; }

/* WASI has no umask; files are created by the host with the mode the
 * directory default gives. Report the customary value. */
mode_t umask(mode_t mask) { (void)mask; return 022; }

/* Ownership cannot be changed (no users). chmod/fchmod exist in wasi-libc
 * and already fail with ENOSYS. */
int chown(const char *path, uid_t owner, gid_t group) { (void)path; (void)owner; (void)group; errno = EPERM; return -1; }
int lchown(const char *path, uid_t owner, gid_t group) { (void)path; (void)owner; (void)group; errno = EPERM; return -1; }
int fchown(int fd, uid_t owner, gid_t group) { (void)fd; (void)owner; (void)group; errno = EPERM; return -1; }

/* getdtablesize: used by a few programs to size fd loops. */
int getdtablesize(void) { return 64; }

/* No signals are ever delivered, so a timer would never fire. */
unsigned int alarm(unsigned int seconds) { (void)seconds; return 0; }

/* --- temporary files ------------------------------------------------------
 *
 * wasi-libc 34 removed mkstemp()/mkdtemp() (and tzset()); GNU code ships
 * gnulib's, Info-ZIP does not. Standard implementations on open(O_EXCL).
 */
static int ocm_mktemp(char *template, int mkdirp)
{
    static const char cs[] =
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    size_t len = strlen(template);
    int attempt;
    if (len < 6 || strcmp(template + len - 6, "XXXXXX") != 0) {
        errno = EINVAL;
        return -1;
    }
    for (attempt = 0; attempt < 100; attempt++) {
        unsigned char r[6];
        int i, rc;
        if (getentropy(r, sizeof r) < 0)
            return -1;
        for (i = 0; i < 6; i++)
            template[len - 6 + i] = cs[r[i] % (sizeof cs - 1)];
        if (mkdirp) {
            rc = mkdir(template, 0700);
            if (rc == 0)
                return 0;
            if (errno != EEXIST)
                return -1;
        } else {
            rc = open(template, O_RDWR | O_CREAT | O_EXCL, 0600);
            if (rc >= 0)
                return rc;
            if (errno != EEXIST)
                return -1;
        }
    }
    errno = EEXIST;
    return -1;
}

int mkstemp(char *template) { return ocm_mktemp(template, 0); }

char *mkdtemp(char *template) { return ocm_mktemp(template, 1) == 0 ? template : NULL; }

/* Only UTC exists (no zoneinfo), nothing to re-read. */
void tzset(void) {}

/* SVID: seconds west of UTC; see shim/include/time.h. */
long timezone = 0;

/* --- working directory ----------------------------------------------------
 *
 * wasi-libc keeps the working directory itself and starts it at "/". In the
 * app, ios_system's wasm3 maps "/" onto the iOS process working directory
 * (also "/"), *not* onto the shell's current directory, so a wasm command
 * given a relative path would look at the device root. Shells publish their
 * directory as $PWD and ios_system passes the session environment to the
 * module, so adopt it before main() runs. chdir() only succeeds for an
 * existing directory; otherwise the start-up directory is kept.
 */
__attribute__((constructor)) static void ocm_cwd_from_pwd(void)
{
    const char *pwd = getenv("PWD");
    if (pwd && pwd[0] == '/')
        chdir(pwd);
}
