/*
 * Stub of the SDK's <Availability.h> for the Linux compile check (dev/check-objc.ps1; see
 * dev/README.md, "Local checks").
 *
 * The check compiles for a Linux target, where clang cannot evaluate Apple's platform/version
 * availability attributes, so API_AVAILABLE expands to nothing.  Deprecation and
 * unavailability annotations are kept: they produce the same diagnostics (-Wdeprecated-declarations,
 * "'x' is unavailable") the real toolchain produces.
 *
 * Only the pieces the stub headers in this directory quote from Apple's headers are here.
 */
#ifndef __OCM_OBJC_STUB_AVAILABILITY__
#define __OCM_OBJC_STUB_AVAILABILITY__

#define API_AVAILABLE(...)
#define __API_AVAILABLE(...)
#define API_DEPRECATED(...)                      __attribute__((deprecated))
#define API_DEPRECATED_WITH_REPLACEMENT(...)     __attribute__((deprecated))
/* The stubs emulate the iOS platform and declare nothing that is unavailable on iOS, so
   API_UNAVAILABLE (e.g. API_UNAVAILABLE(tvos) on UIDevice) must not mark anything. */
#define API_UNAVAILABLE(...)
#define API_UNAVAILABLE_DEPRECATED(...)
#define API_TO_BE_DEPRECATED                     100000
#define __OSX_AVAILABLE_STARTING(...)
#define __OSX_AVAILABLE_BUT_DEPRECATED(...)      __attribute__((deprecated))

/* CFAvailability.h: per-enumerator annotations (the CFAvailability.h variants that apply when
 * Apple's <Availability.h> cannot be used; deprecation stays a diagnostic). */
#ifndef CF_ENUM_AVAILABLE
#define CF_ENUM_AVAILABLE(_mac, _ios)
#endif
#ifndef CF_ENUM_DEPRECATED
#define CF_ENUM_DEPRECATED(_macIntro, _macDep, _iosIntro, _iosDep, ...) __attribute__((deprecated))
#endif

/* Foundation / UIKit markers that Apple's headers carry.  Swift-only ones are empty. */
#ifndef NS_SWIFT_NAME
#define NS_SWIFT_NAME(_name)
#endif
#ifndef NS_SWIFT_UNAVAILABLE
#define NS_SWIFT_UNAVAILABLE(_msg)
#endif
#ifndef NS_SWIFT_UI_ACTOR
#define NS_SWIFT_UI_ACTOR
#endif
#ifndef NS_REFINED_FOR_SWIFT
#define NS_REFINED_FOR_SWIFT
#endif
#ifndef NS_EXTENSION_UNAVAILABLE_IOS
#define NS_EXTENSION_UNAVAILABLE_IOS(...)
#endif
#ifndef NS_HEADER_AUDIT_BEGIN
#define NS_HEADER_AUDIT_BEGIN(...)
#endif
#ifndef NS_HEADER_AUDIT_END
#define NS_HEADER_AUDIT_END(...)
#endif
#ifndef NS_TYPED_ENUM
#define NS_TYPED_ENUM
#endif
#ifndef NS_TYPED_EXTENSIBLE_ENUM
#define NS_TYPED_EXTENSIBLE_ENUM
#endif
#ifndef NS_REQUIRES_SUPER
#if __has_attribute(objc_requires_super)
#define NS_REQUIRES_SUPER __attribute__((objc_requires_super))
#else
#define NS_REQUIRES_SUPER
#endif
#endif
#ifndef CF_EXTENSIBLE_STRING_ENUM
#define CF_EXTENSIBLE_STRING_ENUM
#endif

#endif /* __OCM_OBJC_STUB_AVAILABILITY__ */
