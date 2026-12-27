/*
 * Linux portability shims for holzschu's m3_api_wasi.c, which is written for
 * Darwin (iOS). Forced into the build with -include; nothing else changes.
 *
 *  - Darwin spells the POSIX stat timestamps st_atimespec/st_mtimespec/
 *    st_ctimespec; glibc spells them st_atim/st_mtim/st_ctim.
 *  - struct timeval / futimes() live in <sys/time.h> on Linux, directory
 *    entries in <dirent.h> (the fork includes both only for iPhone).
 *  - The a-Shell extension imports (ashell_system, ashell_getenv, ...)
 *    call ios_system/ios_getenv/...; ios_error.h declares them (the fork
 *    includes that header only for iPhone).
 *
 * Everything that matters for behaviour (interpreter, WASI shim, preopen
 * table "/" and "./" -> host cwd, argv handling, stack size) is the app's
 * own code, compiled unchanged.
 */
#ifndef OCM_LINUX_PORTABILITY_H
#define OCM_LINUX_PORTABILITY_H

#include <sys/time.h>
#include <sys/stat.h>
#include <dirent.h>

#define st_atimespec st_atim
#define st_mtimespec st_mtim
#define st_ctimespec st_ctim

#include "ios_error.h"

#endif /* OCM_LINUX_PORTABILITY_H */
