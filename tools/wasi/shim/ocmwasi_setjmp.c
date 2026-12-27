/*
 * ocmwasi - a setjmp/longjmp that never jumps.
 *
 * wasi-libc 34 implements setjmp/longjmp on top of the WebAssembly
 * exception-handling proposal (its <setjmp.h> refuses to compile without
 * `-mllvm -wasm-enable-sjlj`). The wasm3 in ios_system rejects such modules
 * outright: "wasm3 does not handle exceptions or setjmp/longjmp (yet)". So no
 * program that calls longjmp() can work there, period.
 *
 * Some programs (busybox ash) include <setjmp.h> unconditionally. To let them
 * build at all, the build adds shim/include/ in front of the system headers
 * for those programs only; shim/include/setjmp.h maps setjmp to ocmi_setjmp
 * and longjmp to ocmi_longjmp.
 *
 * Consequence, by design: setjmp() always returns 0 and every call to
 * longjmp() ends the process. Code paths that never longjmp behave normally;
 * the moment a program would "jump back", it exits instead (status 2, like a
 * shell reporting an error after printing its message).
 */

#include <stdlib.h>

typedef long ocm_jmp_buf[8];

int ocmi_setjmp(ocm_jmp_buf env)
{
    (void)env;
    return 0;
}

void ocmi_longjmp(ocm_jmp_buf env, int value)
{
    (void)env;
    (void)value;
    exit(2);
}
