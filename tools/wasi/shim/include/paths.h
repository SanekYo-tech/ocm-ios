/*
 * <paths.h> for WASI (not in wasi-libc 34): the usual SVID default path
 * names. busybox's libbb.h includes it unconditionally. The paths point at
 * the conventional places inside the app's own filesystem; ios_system maps
 * some of them (/dev/null, /dev/tty, /tmp, /usr/share/zoneinfo, ...).
 */
#ifndef OCM_WASI_PATHS_H
#define OCM_WASI_PATHS_H

#define _PATH_DEFPATH "/usr/bin:/bin"
#define _PATH_BSHELL "/bin/sh"
#define _PATH_CONSOLE "/dev/console"
#define _PATH_CSHELL "/bin/csh"
#define _PATH_DEVNULL "/dev/null"
#define _PATH_DEVTTY "/dev/tty"
#define _PATH_DEV "/dev/"
#define _PATH_ETC "/etc"
#define _PATHGRP "/etc/group"
#define _PATH_MAILDIR "/var/mail"
#define _PATH_MAN "/usr/share/man"
#define _PATH_MNTTAB "/etc/fstab"
#define _PATH_MOUNTED "/etc/mtab"
#define _PATH_NOLOGIN "/etc/nologin"
#define _PATH_PASSWD "/etc/passwd"
#define _PATH_PRESERVE "/var/preserve"
#define _PATH_RSH "/usr/bin/rsh"
#define _PATH_SENDMAIL "/usr/sbin/sendmail"
#define _PATH_SHADOW "/etc/shadow"
#define _PATH_SHELLS "/etc/shells"
#define _PATH_TTY "/dev/tty"
#define _PATH_TMP "/tmp/"
#define _PATH_TTYIDS "/etc/ttys"
#define _PATH_UNIX "/var/run/unix"
#define _PATH_UTMP "/var/run/utmp"
#define _PATH_UTMP_DB "/var/log/utmp.db"
#define _PATH_VI "/usr/bin/vi"
#define _PATH_WTMP "/var/log/wtmp"
#define _PATH_VARRUN "/var/run/"
#define _PATH_VARLOG "/var/log/"
#define _PATH_USRTMP "/usr/tmp/"
#define _PATH_LOCALSTATEDIR "/var"

#endif /* OCM_WASI_PATHS_H */
