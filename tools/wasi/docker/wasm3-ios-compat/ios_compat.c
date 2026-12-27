/*
 * Linux stand-ins for the ios_system symbols used by the app's wasm3 driver
 * and by holzschu's WASI shim (see ios_error.h for the rationale).
 *
 * What differs from the real iOS embedding, on purpose:
 *  - stdio: the thread streams are the process stdin/stdout/stderr.
 *  - environment: the process environment (`environ`), i.e. whatever the test
 *    harness passes with `env KEY=...`.
 *  - ios_exit(): really exits with the guest's exit code (ios_system's version
 *    unwinds the pseudo-process instead).
 * Everything else (interpreter, WASI shim, preopens "/" and "./" -> host cwd,
 * argv[0] = module basename, 1 MB runtime stack) is the app's own code.
 */
#include "ios_error.h"

#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char** environ;

FILE* thread_stdin = NULL;
FILE* thread_stdout = NULL;
FILE* thread_stderr = NULL;

char** environmentVariables(int pid)
{
    (void)pid;
    return environ;
}

int ios_currentPid(void)
{
    return 1;
}

int ios_isatty(int fd)
{
    return isatty(fd) ? 1 : 0;
}

int ios_fork(void)
{
    return 1; /* pseudo pid */
}

int ios_system(const char* command)
{
    int status = system(command);
    return status == -1 ? 127 : 0;
}

int ios_waitpid(int pid)
{
    (void)pid;
    return 0;
}

int ios_releaseThreadId(int pid)
{
    (void)pid;
    return 0;
}

int ios_getCommandStatus(void)
{
    return 0;
}

char* ios_getenv(const char* variable)
{
    return getenv(variable);
}

int ios_setenv(const char* variable, const char* value, int force)
{
    return setenv(variable, value, force) == 0 ? 0 : -1;
}

int ios_unsetenv(const char* variable)
{
    return unsetenv(variable) == 0 ? 0 : -1;
}

void ios_exit(int status)
{
    fflush(NULL);
    _exit(status);
}
