/*
 * Stub of the SDK's <UIKit/UIKitDefines.h> for the Linux compile check (dev/check-objc.ps1).
 * The public-headers branch of the real file, verbatim.  <Availability.h> is the stub in this
 * directory (API_AVAILABLE is empty on a Linux target).
 */
#import <Availability.h>

#ifdef __cplusplus
#define UIKIT_EXTERN		extern "C" __attribute__((visibility ("default")))
#else
#define UIKIT_EXTERN	        extern __attribute__((visibility ("default")))
#endif

#define UIKIT_STATIC_INLINE	static inline

#define UIKIT_AVAILABLE_IOS_ONLY(vers)      __IOS_AVAILABLE(vers) __WATCHOS_UNAVAILABLE __TVOS_UNAVAILABLE
#define UIKIT_AVAILABLE_WATCHOS_ONLY(vers)  __IOS_UNAVAILABLE __WATCHOS_AVAILABLE(vers) __TVOS_UNAVAILABLE
#define UIKIT_AVAILABLE_TVOS_ONLY(vers)     __IOS_UNAVAILABLE __WATCHOS_UNAVAILABLE __TVOS_AVAILABLE(vers)
#define UIKIT_AVAILABLE_IOS_TVOS(_ios, _tvos) __IOS_AVAILABLE(_ios) __WATCHOS_UNAVAILABLE __TVOS_AVAILABLE(_tvos)
#define UIKIT_AVAILABLE_IOS_WATCHOS_TVOS(_ios, _watchos, _tvos) __IOS_AVAILABLE(_ios) __WATCHOS_AVAILABLE(_watchos) __TVOS_AVAILABLE(_tvos)
#define UIKIT_CLASS_AVAILABLE_IOS_ONLY(vers) UIKIT_EXTERN __IOS_AVAILABLE(vers) __WATCHOS_UNAVAILABLE __TVOS_UNAVAILABLE
#define UIKIT_CLASS_AVAILABLE_WATCHOS_ONLY(vers) UIKIT_EXTERN __IOS_UNAVAILABLE __WATCHOS_AVAILABLE(vers) __TVOS_UNAVAILABLE
#define UIKIT_CLASS_AVAILABLE_TVOS_ONLY(vers) UIKIT_EXTERN __IOS_UNAVAILABLE __WATCHOS_UNAVAILABLE __TVOS_AVAILABLE(vers)
#define UIKIT_CLASS_AVAILABLE_IOS_TVOS(_ios, _tvos) UIKIT_EXTERN __IOS_AVAILABLE(_ios) __WATCHOS_UNAVAILABLE __TVOS_AVAILABLE(_tvos)
#define UIKIT_CLASS_AVAILABLE_IOS_WATCHOS_TVOS(_ios, _watchos, _tvos) UIKIT_EXTERN __IOS_AVAILABLE(_ios) __WATCHOS_AVAILABLE(_watchos) __TVOS_AVAILABLE(_tvos)

#ifndef __IOS_AVAILABLE
#define __IOS_AVAILABLE(_vers)
#define __WATCHOS_UNAVAILABLE
#define __TVOS_UNAVAILABLE
#define __IOS_UNAVAILABLE
#define __WATCHOS_AVAILABLE(_vers)
#define __TVOS_AVAILABLE(_vers)
#endif

#if !defined(UIKIT_EXTERN_C_BEGIN) && !defined(UIKIT_EXTERN_C_END)
    #ifdef __cplusplus
        #define UIKIT_EXTERN_C_BEGIN extern "C" {
        #define UIKIT_EXTERN_C_END }
    #else
        #define UIKIT_EXTERN_C_BEGIN
        #define UIKIT_EXTERN_C_END
    #endif
#endif

#if !defined(UIKIT_HAS_UIFOUNDATION_SYMBOLS)
    #if defined(UIKIT_BUILDING_UIKITMACHELPER) || __has_feature(modules)
        #define UIKIT_HAS_UIFOUNDATION_SYMBOLS TARGET_OS_IPHONE
    #else
        #define UIKIT_HAS_UIFOUNDATION_SYMBOLS 1
    #endif // defined(UIKIT_BUILDING_UIKITMACHELPER)
#endif // !defined(UIKIT_HAS_UIFOUNDATION_SYMBOLS)
