/*
 * Stand-in for ios_system's ios_error.h, used only when building the app's
 * WebAssembly interpreter natively on Linux (see docker/build-wasm3-ios.sh).
 *
 * ios_system v3.0.6 runs wasm3 in-process; its driver (shell_cmds_ios/wasm3.c)
 * and holzschu's WASI shim (m3_api_wasi.c) reference a handful of ios_system
 * symbols: the per-thread stdio streams and the per-session environment. The
 * real header declares them; this file declares the same names so the exact
 * interpreter code compiles unchanged. ios_compat.c gives them plain, single
 * process implementations (stdin/stdout/stderr + environ).
 */
#ifndef OCM_IOS_ERROR_H
#define OCM_IOS_ERROR_H

#include <errno.h>
#include <stdio.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ios_system: thread-local FILE* for the running command. */
extern FILE* thread_stdin;
extern FILE* thread_stdout;
extern FILE* thread_stderr;

/* ios_system: environment of the pseudo-process `pid`. */
char** environmentVariables(int pid);
int ios_currentPid(void);
int ios_isatty(int fd);

/* Used by the a-Shell extension imports (ashell_system). */
int ios_fork(void);
int ios_system(const char* command);
int ios_waitpid(int pid);
int ios_releaseThreadId(int pid);
int ios_getCommandStatus(void);
char* ios_getenv(const char* variable);
int ios_setenv(const char* variable, const char* value, int force);
int ios_unsetenv(const char* variable);

/* ios_system's exit() replacement: does not return. */
void ios_exit(int status);

#ifdef __cplusplus
}
#endif

#endif /* OCM_IOS_ERROR_H */
