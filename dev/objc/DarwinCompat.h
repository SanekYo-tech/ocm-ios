/*
 * Prefix header of the Objective-C compile check (dev/check-objc.ps1 passes it with -include).
 *
 * GNUstep-base stands in for Foundation, so everything it declares is GNUstep's real
 * declaration.  This header adds only the pieces of Apple's Foundation / libc that the iOS
 * sources use and GNUstep-base 1.29 or glibc do not have.  Every declaration is copied
 * verbatim from the iOS SDK (iPhoneOS16.5.sdk) or the Darwin headers; a wrong signature here
 * would hide a real error, so nothing is written from memory.
 *
 * When a new "no known class method for selector" or "use of undeclared identifier" shows up
 * in the check and the API is a legitimate iOS API, add it here from the SDK header.
 */
#ifndef __OCM_OBJC_STUB_DARWIN_COMPAT_H__
#define __OCM_OBJC_STUB_DARWIN_COMPAT_H__

#pragma clang system_header

#import <Availability.h>
#import <Foundation/Foundation.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>

/* ------------------------------------------------------------------------------------------
 * <objc/NSObjCRuntime.h>: the CF <-> Objective-C bridging helpers (libobjc2 has no copy).
 * ---------------------------------------------------------------------------------------- */
#if __has_feature(objc_arc)

CF_INLINE CFTypeRef CFBridgingRetain(id X) {
    return (__bridge_retain CFTypeRef)X;
}
CF_INLINE id CFBridgingRelease(CFTypeRef X) {
    return (__bridge_transfer id)X;
}

#endif

/* ------------------------------------------------------------------------------------------
 * NSData.h: NSDataReadingOptions and the reading methods that take them (iOS 4.0 / 5.0).
 * ---------------------------------------------------------------------------------------- */
typedef NS_OPTIONS(NSUInteger, NSDataReadingOptions) {
    NSDataReadingMappedIfSafe =   1UL << 0,	// Hint to map the file in if possible and safe
    NSDataReadingUncached = 1UL << 1,	// Hint to get the file not to be cached in the kernel
    NSDataReadingMappedAlways = 1UL << 3,	// Hint to map the file in if possible. This takes precedence over NSDataReadingMappedIfSafe if both are given.
} API_AVAILABLE(macos(10.6), ios(4.0), watchos(2.0), tvos(9.0));

@interface NSData (OCMDarwinFoundation)

+ (nullable instancetype)dataWithContentsOfFile:(NSString *)path options:(NSDataReadingOptions)readOptionsMask error:(NSError **)errorPtr;
+ (nullable instancetype)dataWithContentsOfURL:(NSURL *)url options:(NSDataReadingOptions)readOptionsMask error:(NSError **)errorPtr;

@end

/* NSDataWritingWithoutOverwriting (iOS 6.0); GNUstep declares NSDataWritingAtomic only. */
enum {
    NSDataWritingWithoutOverwriting = 1UL << 1 // Hint to  prevent overwriting an existing file. Cannot be combined with NSDataWritingAtomic.
};

/* ------------------------------------------------------------------------------------------
 * NSJSONSerialization.h: the option values added after the ones GNUstep declares.
 * ---------------------------------------------------------------------------------------- */
enum {
    NSJSONReadingFragmentsAllowed = (1UL << 2),
    NSJSONReadingJSON5Allowed = (1UL << 3),
    NSJSONReadingTopLevelDictionaryAssumed = (1UL << 4),
    NSJSONWritingSortedKeys = (1UL << 1),
    NSJSONWritingFragmentsAllowed = (1UL << 2),
    NSJSONWritingWithoutEscapingSlashes = (1UL << 3)
};

/* ------------------------------------------------------------------------------------------
 * <pthread.h>: Darwin's pthread_setname_np names the calling thread.  glibc has a two-argument
 * function of the same name, declared only with _GNU_SOURCE, which the sources cannot use.
 * ---------------------------------------------------------------------------------------- */
int pthread_setname_np(const char *name);

#endif /* __OCM_OBJC_STUB_DARWIN_COMPAT_H__ */
