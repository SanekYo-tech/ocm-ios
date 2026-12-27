/*
 * Completion of wasi-libc's <sched.h>: the header defines struct sched_param
 * and sched_yield(), but the CPU-affinity type/macros and the scheduler
 * calls are behind its "unmodified upstream" guard. Declared here so that
 * code compiles; the functions in libocmwasi.a fail with ENOSYS (one thread,
 * no CPU affinity).
 */
#ifndef OCM_WASI_SCHED_H
#define OCM_WASI_SCHED_H

#include_next <sched.h>

#ifndef CPU_SETSIZE
#define CPU_SETSIZE 1024
typedef struct { unsigned long __bits[CPU_SETSIZE / (8 * sizeof(unsigned long))]; } cpu_set_t;
#define CPU_ZERO(s) __builtin_memset((s), 0, sizeof(cpu_set_t))
#define CPU_SET(c, s) ((void)((s)->__bits[(c) / (8 * sizeof(unsigned long))] |= 1UL << ((c) % (8 * sizeof(unsigned long)))))
#define CPU_CLR(c, s) ((void)((s)->__bits[(c) / (8 * sizeof(unsigned long))] &= ~(1UL << ((c) % (8 * sizeof(unsigned long))))))
#define CPU_ISSET(c, s) (((s)->__bits[(c) / (8 * sizeof(unsigned long))] >> ((c) % (8 * sizeof(unsigned long)))) & 1UL)
#endif

#ifndef SCHED_OTHER
#define SCHED_OTHER 0
#define SCHED_FIFO 1
#define SCHED_RR 2
#define SCHED_BATCH 3
#define SCHED_IDLE 5
#endif

int sched_setscheduler(pid_t pid, int policy, const struct sched_param *param);
int sched_getscheduler(pid_t pid);
int sched_setparam(pid_t pid, const struct sched_param *param);
int sched_getparam(pid_t pid, struct sched_param *param);
int sched_get_priority_max(int policy);
int sched_get_priority_min(int policy);
int sched_rr_get_interval(pid_t pid, struct timespec *tv);
int sched_setaffinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask);
int sched_getaffinity(pid_t pid, size_t cpusetsize, cpu_set_t *mask);

#endif /* OCM_WASI_SCHED_H */
