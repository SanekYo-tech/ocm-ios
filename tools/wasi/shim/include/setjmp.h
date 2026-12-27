/*
 * Replacement <setjmp.h> for programs that include it unconditionally
 * (see shim/ocmwasi_setjmp.c). Placed in front of the system headers with
 * -I for those programs only. Never include the system <setjmp.h> from here:
 * wasi-libc's version is unusable on wasm3.
 */
#ifndef OCM_WASI_SETJMP_H
#define OCM_WASI_SETJMP_H

typedef long ocm_jmp_buf[8];

typedef ocm_jmp_buf jmp_buf;
typedef ocm_jmp_buf sigjmp_buf;

int ocmi_setjmp(ocm_jmp_buf env);
void ocmi_longjmp(ocm_jmp_buf env, int value) __attribute__((__noreturn__));

#define setjmp(env)          ocmi_setjmp(env)
#define _setjmp(env)         ocmi_setjmp(env)
#define sigsetjmp(env, savemask) ((void)(savemask), ocmi_setjmp(env))
#define longjmp(env, val)    ocmi_longjmp(env, val)
#define _longjmp(env, val)   ocmi_longjmp(env, val)
#define siglongjmp(env, val) ocmi_longjmp(env, val)

#endif /* OCM_WASI_SETJMP_H */
