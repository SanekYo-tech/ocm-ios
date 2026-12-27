/*
 * Stub of the SDK's <os/base.h> for the Linux compile check (dev/check-objc.ps1).
 * Only the export / attribute macros that os/lock.h, os/object.h and the dispatch headers
 * quote are here; their clang branches are Apple's.  <Availability.h> is the stub in this
 * directory too.
 */
#ifndef __OS_BASE__
#define __OS_BASE__

#include <Availability.h>
#include <sys/cdefs.h>
#include <stdint.h>

#ifndef OS_EXPORT
#define OS_EXPORT extern __attribute__((visibility("default")))
#endif

#define OS_NORETURN __attribute__((__noreturn__))
#define OS_NOTHROW __attribute__((__nothrow__))

#define OS_NONNULL1 __attribute__((__nonnull__(1)))
#define OS_NONNULL2 __attribute__((__nonnull__(2)))
#define OS_NONNULL3 __attribute__((__nonnull__(3)))
#define OS_NONNULL4 __attribute__((__nonnull__(4)))
#define OS_NONNULL5 __attribute__((__nonnull__(5)))
#define OS_NONNULL6 __attribute__((__nonnull__(6)))
#define OS_NONNULL7 __attribute__((__nonnull__(7)))
#define OS_NONNULL8 __attribute__((__nonnull__(8)))
#define OS_NONNULL9 __attribute__((__nonnull__(9)))
#define OS_NONNULL10 __attribute__((__nonnull__(10)))
#define OS_NONNULL_ALL __attribute__((__nonnull__))

#define OS_SENTINEL __attribute__((__sentinel__))
#define OS_PURE __attribute__((__pure__))
#define OS_CONST __attribute__((__const__))
#define OS_WARN_RESULT __attribute__((__warn_unused_result__))
#define OS_MALLOC __attribute__((__malloc__))
#define OS_USED __attribute__((__used__))
#define OS_UNUSED __attribute__((__unused__))
#define OS_ALWAYS_INLINE __attribute__((__always_inline__))
#define OS_INLINE static __inline__
#define OS_EXPECT(x, v) __builtin_expect((x), (v))

/* ABI annotations checked only by -Wptrcheck; no effect on the signatures. */
#define OS_ASSUME_PTR_ABI_SINGLE_BEGIN
#define OS_ASSUME_PTR_ABI_SINGLE_END

#if __has_feature(assume_nonnull)
#define OS_ASSUME_NONNULL_BEGIN _Pragma("clang assume_nonnull begin")
#define OS_ASSUME_NONNULL_END   _Pragma("clang assume_nonnull end")
#else
#define OS_ASSUME_NONNULL_BEGIN
#define OS_ASSUME_NONNULL_END
#endif

#if __has_attribute(swift_unavailable)
#define OS_SWIFT_UNAVAILABLE(_msg) __attribute__((swift_unavailable(_msg)))
#else
#define OS_SWIFT_UNAVAILABLE(_msg)
#endif

#define OS_SWIFT_UNAVAILABLE_FROM_ASYNC(msg)

#endif /* __OS_BASE__ */
