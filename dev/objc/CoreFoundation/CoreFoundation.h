/*
 * Stub of <CoreFoundation/CoreFoundation.h> for the Linux compile check (dev/check-objc.ps1).
 *
 * GNUstep has no CoreFoundation.  These are the type declarations of CFBase.h, CFArray.h,
 * CFData.h, CFDate.h, CFDictionary.h, CFError.h, CFNumber.h, CFString.h and CFURL.h as they
 * read for a 64-bit iOS target, plus the handful of functions the Security stub needs.
 * Everything else (CFString..., CFURL... functions) is deliberately absent: code that calls it
 * fails the check, which is the right direction.
 *
 * Keep the declarations identical to Apple's: a wrong signature would hide a real error.
 * ARC relies on two of them: `CFTypeRef` must be exactly `const void *` (clang allows the
 * implicit id <-> CFTypeRef conversions only for that typedef), and the CF_BRIDGED_TYPE
 * attributes are what make `(__bridge NSString *)` casts type-check.
 */
#ifndef __OCM_STUB_COREFOUNDATION_COREFOUNDATION_H__
#define __OCM_STUB_COREFOUNDATION_COREFOUNDATION_H__

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <MacTypes.h>

#ifndef __COREFOUNDATION__
#define __COREFOUNDATION__ 1
#endif

/* ---------------------------------------------------------------------------------------------
 * CFBase.h: export and attribute macros
 * ------------------------------------------------------------------------------------------- */
#if !defined(CF_EXTERN_C_BEGIN)
#if defined(__cplusplus)
#define CF_EXTERN_C_BEGIN extern "C" {
#define CF_EXTERN_C_END   }
#else
#define CF_EXTERN_C_BEGIN
#define CF_EXTERN_C_END
#endif
#endif

#define CF_EXPORT extern

#if !defined(CF_INLINE)
#if defined(__GNUC__)
#define CF_INLINE static __inline__
#elif defined(__cplusplus)
#define CF_INLINE static inline
#else
#define CF_INLINE static
#endif
#endif

#ifndef CF_RETURNS_RETAINED
#if __has_feature(attribute_cf_returns_retained)
#define CF_RETURNS_RETAINED __attribute__((cf_returns_retained))
#else
#define CF_RETURNS_RETAINED
#endif
#endif

#if __has_feature(nullability)
#define CF_ASSUME_NONNULL_BEGIN _Pragma("clang assume_nonnull begin")
#define CF_ASSUME_NONNULL_END   _Pragma("clang assume_nonnull end")
#else
#define CF_ASSUME_NONNULL_BEGIN
#define CF_ASSUME_NONNULL_END
#endif

#if !__has_feature(nullability)
#ifndef _Nullable
#define _Nullable
#endif
#ifndef _Nonnull
#define _Nonnull
#endif
#ifndef _Null_unspecified
#define _Null_unspecified
#endif
#endif

/* Apple's headers spell the nullability qualifiers __nullable / __nonnull /
   __null_unspecified; clang itself only makes the _-spelled ones keywords.  These two are
   mapped here (glibc defines neither).  __nonnull is deliberately NOT mapped: glibc's
   sys/cdefs.h defines __nonnull(params) as GCC's function attribute and uses it in every
   libc header, so the stub headers spell that qualifier _Nonnull instead. */
#ifndef __nullable
#define __nullable _Nullable
#endif
#ifndef __null_unspecified
#define __null_unspecified _Null_unspecified
#endif

#if defined(__OBJC__)
@class NSArray;
@class NSAttributedString;
@class NSString;
@class NSNull;
@class NSCharacterSet;
@class NSData;
@class NSDate;
@class NSTimeZone;
@class NSDictionary;
@class NSError;
@class NSLocale;
@class NSNumber;
@class NSSet;
@class NSURL;
@class NSUUID;
#endif

#if __has_attribute(objc_bridge) && __has_feature(objc_bridge_id) && __has_feature(objc_bridge_id_on_typedefs)
#define CF_BRIDGED_TYPE(T)         __attribute__((objc_bridge(T)))
#define CF_BRIDGED_MUTABLE_TYPE(T) __attribute__((objc_bridge_mutable(T)))
#define CF_RELATED_TYPE(T,C,I)     __attribute__((objc_bridge_related(T,C,I)))
#else
#define CF_BRIDGED_TYPE(T)
#define CF_BRIDGED_MUTABLE_TYPE(T)
#define CF_RELATED_TYPE(T,C,I)
#endif

/* CFAvailability.h: CF_ENUM / CF_OPTIONS (the C and Objective-C variants) */
#if __has_attribute(enum_extensibility)
#define __CF_ENUM_ATTRIBUTES __attribute__((enum_extensibility(open)))
#define __CF_CLOSED_ENUM_ATTRIBUTES __attribute__((enum_extensibility(closed)))
#define __CF_OPTIONS_ATTRIBUTES __attribute__((flag_enum,enum_extensibility(open)))
#else
#define __CF_ENUM_ATTRIBUTES
#define __CF_CLOSED_ENUM_ATTRIBUTES
#define __CF_OPTIONS_ATTRIBUTES
#endif

#define __CF_ENUM_GET_MACRO(_1, _2, NAME, ...) NAME
#define __CF_ENUM_FIXED_IS_AVAILABLE (__cplusplus && __cplusplus >= 201103L && (__has_extension(cxx_strong_enums) || __has_feature(objc_fixed_enum))) || (!__cplusplus && __has_feature(objc_fixed_enum))

#if __CF_ENUM_FIXED_IS_AVAILABLE
#define __CF_NAMED_ENUM(_type, _name)     enum __CF_ENUM_ATTRIBUTES _name : _type _name; enum _name : _type
#define __CF_ANON_ENUM(_type)             enum __CF_ENUM_ATTRIBUTES : _type
#else
#define __CF_NAMED_ENUM(_type, _name)     _type _name; enum
#define __CF_ANON_ENUM(_type)             enum
#endif
#define CF_ENUM(...) __CF_ENUM_GET_MACRO(__VA_ARGS__, __CF_NAMED_ENUM, __CF_ANON_ENUM, )(__VA_ARGS__)

#if __CF_ENUM_FIXED_IS_AVAILABLE
#define __CF_NAMED_OPTIONS(_type, _name) enum __CF_OPTIONS_ATTRIBUTES _name : _type _name; enum _name : _type
#define __CF_ANON_OPTIONS(_type) enum __CF_OPTIONS_ATTRIBUTES : _type
#else
#define __CF_NAMED_OPTIONS(_type, _name) _type _name; enum
#define __CF_ANON_OPTIONS(_type) enum
#endif
#define CF_OPTIONS(...) __CF_ENUM_GET_MACRO(__VA_ARGS__, __CF_NAMED_OPTIONS, __CF_ANON_OPTIONS, )(__VA_ARGS__)

CF_EXTERN_C_BEGIN

/* ---------------------------------------------------------------------------------------------
 * CFBase.h: types and polymorphic functions
 * ------------------------------------------------------------------------------------------- */
#if __LLP64__
typedef unsigned long long CFTypeID;
typedef unsigned long long CFOptionFlags;
typedef unsigned long long CFHashCode;
typedef signed long long CFIndex;
#else
typedef unsigned long CFTypeID;
typedef unsigned long CFOptionFlags;
typedef unsigned long CFHashCode;
typedef signed long CFIndex;
#endif

/* Base "type" of all "CF objects", and polymorphic functions on them */
typedef const CF_BRIDGED_TYPE(id) void * CFTypeRef;

/* CFString.h (before the functions that return a CFStringRef) */
typedef const struct CF_BRIDGED_TYPE(NSString) __CFString * CFStringRef;
typedef struct CF_BRIDGED_MUTABLE_TYPE(NSMutableString) __CFString * CFMutableStringRef;
CF_EXPORT CFTypeID CFStringGetTypeID(void);

CF_EXPORT CFTypeRef CFRetain(CFTypeRef cf);
CF_EXPORT void CFRelease(CFTypeRef cf);
CF_EXPORT CFIndex CFGetRetainCount(CFTypeRef cf);
CF_EXPORT Boolean CFEqual(CFTypeRef cf1, CFTypeRef cf2);
CF_EXPORT CFHashCode CFHash(CFTypeRef cf);
CF_EXPORT CFStringRef CFCopyDescription(CFTypeRef cf);
CF_EXPORT CFTypeID CFGetTypeID(CFTypeRef cf);

/* Type to mean any instance of a property list type */
typedef CF_BRIDGED_TYPE(id) CFTypeRef CFPropertyListRef;

/* CFNull.h */
typedef const struct CF_BRIDGED_TYPE(NSNull) __CFNull * CFNullRef;

/* CFAllocator.h */
typedef const struct CF_BRIDGED_TYPE(id) __CFAllocator * CFAllocatorRef;
CF_EXPORT const CFAllocatorRef kCFAllocatorDefault;
CF_EXPORT const CFAllocatorRef kCFAllocatorSystemDefault;
CF_EXPORT const CFAllocatorRef kCFAllocatorMalloc;
CF_EXPORT const CFAllocatorRef kCFAllocatorNull;
CF_EXPORT CFAllocatorRef CFAllocatorGetDefault(void);
CF_EXPORT CFTypeID CFAllocatorGetTypeID(void);

/* CFDate.h */
typedef double CFTimeInterval;
typedef CFTimeInterval CFAbsoluteTime;
CF_EXPORT const CFTimeInterval kCFAbsoluteTimeIntervalSince1970;
CF_EXPORT const CFTimeInterval kCFAbsoluteTimeIntervalSince1904;
typedef const struct CF_BRIDGED_TYPE(NSDate) __CFDate * CFDateRef;

/* CFArray.h */
typedef const struct CF_BRIDGED_TYPE(NSArray) __CFArray * CFArrayRef;
typedef struct CF_BRIDGED_MUTABLE_TYPE(NSMutableArray) __CFArray * CFMutableArrayRef;
CF_EXPORT CFTypeID CFArrayGetTypeID(void);

/* CFDictionary.h */
typedef const struct CF_BRIDGED_TYPE(NSDictionary) __CFDictionary * CFDictionaryRef;
typedef struct CF_BRIDGED_MUTABLE_TYPE(NSMutableDictionary) __CFDictionary * CFMutableDictionaryRef;
CF_EXPORT CFTypeID CFDictionaryGetTypeID(void);

/* CFData.h */
typedef const struct CF_BRIDGED_TYPE(NSData) __CFData * CFDataRef;
typedef struct CF_BRIDGED_MUTABLE_TYPE(NSMutableData) __CFData * CFMutableDataRef;
CF_EXPORT CFTypeID CFDataGetTypeID(void);

/* CFNumber.h */
typedef const struct CF_BRIDGED_TYPE(NSNumber) __CFBoolean * CFBooleanRef;
typedef const struct CF_BRIDGED_TYPE(NSNumber) __CFNumber * CFNumberRef;
CF_EXPORT const CFBooleanRef kCFBooleanTrue;
CF_EXPORT const CFBooleanRef kCFBooleanFalse;

/* CFURL.h */
typedef const struct CF_BRIDGED_TYPE(NSURL) __CFURL * CFURLRef;

/* CFUUID.h */
typedef const struct CF_BRIDGED_TYPE(NSUUID) __CFUUID * CFUUIDRef;

/* CFError.h */
typedef CFStringRef CFErrorDomain CF_EXTENSIBLE_STRING_ENUM;
typedef struct CF_BRIDGED_TYPE(NSError) __CFError * CFErrorRef;
CF_EXPORT const CFErrorDomain kCFErrorDomainPOSIX;
CF_EXPORT const CFErrorDomain kCFErrorDomainOSStatus;
CF_EXPORT const CFErrorDomain kCFErrorDomainMach;
CF_EXPORT const CFErrorDomain kCFErrorDomainCocoa;
CF_EXPORT const CFStringRef kCFErrorLocalizedDescriptionKey;
CF_EXPORT const CFStringRef kCFErrorLocalizedFailureReasonKey;
CF_EXPORT const CFStringRef kCFErrorLocalizedRecoverySuggestionKey;
CF_EXPORT const CFStringRef kCFErrorDescriptionKey;
CF_EXPORT const CFStringRef kCFErrorUnderlyingErrorKey;
CF_EXPORT CFStringRef CFErrorCopyDescription(CFErrorRef err);
CF_EXPORT CFErrorRef CFErrorCreate(CFAllocatorRef allocator, CFErrorDomain domain, CFIndex code, CFDictionaryRef _Nullable userInfo);

CF_EXTERN_C_END

#endif /* __OCM_STUB_COREFOUNDATION_COREFOUNDATION_H__ */
