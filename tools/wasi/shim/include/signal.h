/*
 * Completion of wasi-libc's <signal.h> (included in front of the system
 * headers for every module; the real header is pulled in with include_next).
 *
 * wasi-libc 34 only declares signal()/raise() and the SIG*_ constants; it
 * forward-declares `struct sigaction` without defining it and has no signal
 * mask operations, no sigaltstack/stack_t and no SA_* flags. GNU code uses
 * those (gnulib, xz, tar, gzip, ...). The functions are implemented by
 * shim/ocmwasi_signals.c as harmless no-ops: nothing is ever delivered
 * except a synchronous raise().
 */
#ifndef OCM_WASI_SIGNAL_H
#define OCM_WASI_SIGNAL_H

#include_next <signal.h>

#include <stddef.h>
#include <sys/types.h>

#ifndef SA_NOCLDSTOP
#define SA_NOCLDSTOP 1
#define SA_ONSTACK   0x08000000
#define SA_RESETHAND 0x80000000
#define SA_RESTART   0x10000000
#define SA_SIGINFO   4
#define SA_NODEFER   0x40000000
#define SA_NOCLDWAIT 2
#endif

/* how values for sigprocmask() (wasi-libc leaves them out) */
#ifndef SIG_BLOCK
#define SIG_BLOCK   0
#define SIG_UNBLOCK 1
#define SIG_SETMASK 2
#endif

/* sigwait(): no signals are delivered, so there is nothing to wait for */
int sigwait(const sigset_t *set, int *sig);

int sigisemptyset(const sigset_t *set);

struct sigaction {
    void (*sa_handler)(int);
    void (*sa_sigaction)(int, void *, void *);
    sigset_t sa_mask;
    int sa_flags;
    void (*sa_restorer)(void);
};

struct sigaltstack {
    void *ss_sp;
    size_t ss_size;
    int ss_flags;
};
typedef struct sigaltstack stack_t;

#ifndef SS_ONSTACK
#define SS_ONSTACK 1
#define SS_DISABLE 2
#endif

int sigaction(int signum, const struct sigaction *act, struct sigaction *oldact);
int sigprocmask(int how, const sigset_t *set, sigset_t *oldset);
int sigpending(sigset_t *set);
int sigsuspend(const sigset_t *mask);
int sigemptyset(sigset_t *set);
int sigfillset(sigset_t *set);
int sigaddset(sigset_t *set, int signum);
int sigdelset(sigset_t *set, int signum);
int sigismember(const sigset_t *set, int signum);
int siginterrupt(int sig, int flag);
int sigaltstack(const stack_t *ss, stack_t *oss);
int kill(pid_t pid, int sig);

#endif /* OCM_WASI_SIGNAL_H */
