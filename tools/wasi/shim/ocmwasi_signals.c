/*
 * ocmwasi - signals.
 *
 * wasi-libc only has signal()/raise() (in libwasi-emulated-signal: raise()
 * calls the handler synchronously; nothing else is ever delivered). The
 * POSIX signal-mask API is missing entirely; these stubs let programs install
 * handlers and manipulate masks without failing.
 */

#include <errno.h>
#include <signal.h>
#include <stddef.h>
#include <sys/types.h>

int kill(pid_t pid, int sig) { (void)pid; (void)sig; errno = EPERM; return -1; }
int killpg(int pgrp, int sig) { (void)pgrp; (void)sig; errno = EPERM; return -1; }

int sigaction(int signum, const struct sigaction *act, struct sigaction *oldact)
{
    (void)signum;
    if (oldact) {
        __builtin_memset(oldact, 0, sizeof *oldact);
        oldact->sa_handler = SIG_DFL;
    }
    (void)act;
    return 0;
}

int sigprocmask(int how, const sigset_t *set, sigset_t *oldset)
{
    (void)how; (void)set;
    if (oldset) *oldset = 0;
    return 0;
}

int sigpending(sigset_t *set) { *set = 0; return 0; }
int sigsuspend(const sigset_t *mask) { (void)mask; errno = EINTR; return -1; }
int sigemptyset(sigset_t *set) { *set = 0; return 0; }
int sigfillset(sigset_t *set) { *set = ~(sigset_t)0; return 0; }
int sigaddset(sigset_t *set, int signum) { (void)set; (void)signum; return 0; }
int sigdelset(sigset_t *set, int signum) { (void)set; (void)signum; return 0; }
int sigismember(const sigset_t *set, int signum) { (void)set; (void)signum; return 0; }
int siginterrupt(int sig, int flag) { (void)sig; (void)flag; return 0; }
int sigaltstack(const stack_t *ss, stack_t *oss)
{
    (void)ss;
    if (oss) { oss->ss_sp = NULL; oss->ss_size = 0; oss->ss_flags = SS_DISABLE; }
    return 0;
}

int sigwait(const sigset_t *set, int *sig)
{
    (void)set; (void)sig;
    errno = ENOSYS;
    return ENOSYS;
}

int sigisemptyset(const sigset_t *set) { return *set == 0; }
