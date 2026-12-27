/*
 * Stub of <MetricKit/MetricKit.h> for the Linux compile check (dev/check-objc.ps1).
 *
 * MetricKit itself is used from Swift (CrashReporter.swift); this header exists so that an
 * Objective-C shim can `#import <MetricKit/MetricKit.h>` too.  The declarations are copied
 * verbatim from the iOS SDK (iPhoneOS16.5.sdk, MetricKit.framework/Headers): MXMetricManager.h,
 * the payload classes of MXMetricPayload.h and MXDiagnosticPayload.h, MXDiagnostic.h,
 * MXCrashDiagnostic.h, MXAppExitMetric.h and MXMetaData.h.  The other metric and diagnostic
 * classes, and -[MXMetricManager makeLogHandleWithCategory:] (it needs <os/log.h>), are not
 * part of the stub.
 *
 * Keep the signatures identical: a wrong signature here would hide a real error in the sources.
 */
#ifndef __OCM_OBJC_STUB_METICKIT_METICKIT_H__
#define __OCM_OBJC_STUB_METICKIT_METICKIT_H__

#import <Foundation/Foundation.h>
#import <Availability.h>

NS_ASSUME_NONNULL_BEGIN

@class MXCallStackTree;

/* MXDiagnostic.h */
API_AVAILABLE(ios(14.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos)
@interface MXDiagnostic : NSObject <NSSecureCoding>

@property (readonly, strong, nonnull) MXMetaData* metaData;
@property (readonly, strong, nonnull) NSString *applicationVersion;

- (NSData *)JSONRepresentation;
- (NSDictionary *)dictionaryRepresentation;

@end

/* MXCrashDiagnostic.h */
API_AVAILABLE(ios(14.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos)
@interface MXCrashDiagnostic : MXDiagnostic

@property (readonly, strong, nonnull) MXCallStackTree *callStackTree;

@property (readonly, strong, nullable) NSString *terminationReason;

@property (readonly, strong, nullable) NSString *virtualMemoryRegionInfo;

@property (readonly, strong, nullable) NSNumber *exceptionType;

@property (readonly, strong, nullable) NSNumber *exceptionCode;

@property (readonly, strong, nullable) NSNumber *signal;

@end

/* MXDiagnosticPayload.h */
API_AVAILABLE(ios(14.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos)
@interface MXDiagnosticPayload : NSObject <NSSecureCoding>

@property (readonly, strong, nullable) NSArray<MXCrashDiagnostic *> *crashDiagnostics;

@property (readonly, strong, nonnull) NSDate *timeStampBegin;
@property (readonly, strong, nonnull) NSDate *timeStampEnd;

- (NSData *)JSONRepresentation;
- (NSDictionary *)dictionaryRepresentation;

@end

/* MXMetric.h */
API_AVAILABLE(ios(13.0)) API_UNAVAILABLE(macos, tvos, watchos)
@interface MXMetric : NSObject <NSSecureCoding>
- (NSData *)JSONRepresentation;
- (NSDictionary *)dictionaryRepresentation;
@end

/* MXAppExitMetric.h */
API_AVAILABLE(ios(14.0)) API_UNAVAILABLE(macos, tvos, watchos)
@interface MXForegroundExitData : NSObject <NSSecureCoding>
@property (readonly) NSUInteger cumulativeNormalAppExitCount;
@property (readonly) NSUInteger cumulativeMemoryResourceLimitExitCount;
@property (readonly) NSUInteger cumulativeBadAccessExitCount;
@property (readonly) NSUInteger cumulativeAbnormalExitCount;
@property (readonly) NSUInteger cumulativeIllegalInstructionExitCount;
@property (readonly) NSUInteger cumulativeAppWatchdogExitCount;
@end

API_AVAILABLE(ios(14.0)) API_UNAVAILABLE(macos, tvos, watchos)
@interface MXBackgroundExitData : NSObject <NSSecureCoding>
@property (readonly) NSUInteger cumulativeNormalAppExitCount;
@property (readonly) NSUInteger cumulativeMemoryResourceLimitExitCount;
@property (readonly) NSUInteger cumulativeCPUResourceLimitExitCount;
@property (readonly) NSUInteger cumulativeMemoryPressureExitCount;
@property (readonly) NSUInteger cumulativeBadAccessExitCount;
@property (readonly) NSUInteger cumulativeAbnormalExitCount;
@property (readonly) NSUInteger cumulativeIllegalInstructionExitCount;
@property (readonly) NSUInteger cumulativeAppWatchdogExitCount;
@property (readonly) NSUInteger cumulativeSuspendedWithLockedFileExitCount;
@property (readonly) NSUInteger cumulativeBackgroundTaskAssertionTimeoutExitCount;
@end

API_AVAILABLE(ios(14.0)) API_UNAVAILABLE(macos, tvos, watchos)
@interface MXAppExitMetric : MXMetric
@property (readonly, strong, nonnull) MXForegroundExitData *foregroundExitData;
@property (readonly, strong, nonnull) MXBackgroundExitData *backgroundExitData;
@end

/* MXMetricPayload.h */
API_AVAILABLE(ios(13.0)) API_UNAVAILABLE(macos, tvos, watchos)
@interface MXMetricPayload : NSObject <NSSecureCoding>

@property (readonly, strong, nonnull) NSString *latestApplicationVersion;
@property (readonly) BOOL includesMultipleApplicationVersions;

@property (readonly, strong, nonnull) NSDate *timeStampBegin;
@property (readonly, strong, nonnull) NSDate *timeStampEnd;

@property (readonly, strong, nullable) MXAppExitMetric *applicationExitMetrics;

- (NSData *)JSONRepresentation;
- (NSDictionary *)dictionaryRepresentation API_AVAILABLE(ios(14.0)) API_UNAVAILABLE(macos, tvos, watchos) NS_REFINED_FOR_SWIFT;

@end

/* MXMetaData.h */
API_AVAILABLE(ios(13.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos)
@interface MXMetaData : NSObject <NSSecureCoding>
@property (readonly, strong, nonnull) NSString *regionFormat;
@property (readonly, strong, nonnull) NSString *osVersion;
@property (readonly, strong, nonnull) NSString *deviceType;
@property (readonly, strong, nonnull) NSString *applicationBuildVersion;
@property (readonly, strong, nonnull) NSString *platformArchitecture API_AVAILABLE(ios(14.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos);
- (NSData *)JSONRepresentation;
- (NSDictionary *)dictionaryRepresentation API_AVAILABLE(ios(14.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos) NS_REFINED_FOR_SWIFT;
@end

/* MXMetricManager.h */
API_AVAILABLE(ios(16.0)) API_UNAVAILABLE(macos, tvos, watchos)
typedef const NSString *const MXLaunchTaskID NS_TYPED_EXTENSIBLE_ENUM;

API_AVAILABLE(ios(13.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos)
@interface MXMetricManager : NSObject
@property (readonly, nonnull, strong) NSArray<MXMetricPayload *> *pastPayloads API_UNAVAILABLE(macos);
@property (readonly, nonnull, strong) NSArray<MXDiagnosticPayload *> *pastDiagnosticPayloads API_AVAILABLE(ios(14.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos);
@property (class, readonly, strong) MXMetricManager *sharedManager;

- (void)addSubscriber:(id<MXMetricManagerSubscriber>)subscriber;
- (void)removeSubscriber:(id<MXMetricManagerSubscriber>)subscriber;

+ (BOOL)extendLaunchMeasurementForTaskID:(MXLaunchTaskID)taskID error:(NSError **)error API_AVAILABLE(ios(16.0)) API_UNAVAILABLE(macos, tvos, watchos);
+ (BOOL)finishExtendedLaunchMeasurementForTaskID:(MXLaunchTaskID)taskID error:(NSError **)error API_AVAILABLE(ios(16.0)) API_UNAVAILABLE(macos, tvos, watchos);
@end

API_AVAILABLE(ios(13.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos)
@protocol MXMetricManagerSubscriber <NSObject>
@optional
- (void)didReceiveMetricPayloads:(NSArray<MXMetricPayload *> * _Nonnull)payloads API_UNAVAILABLE(macos);
- (void)didReceiveDiagnosticPayloads:(NSArray<MXDiagnosticPayload *> * _Nonnull)payloads API_AVAILABLE(ios(14.0), macos(12.0)) API_UNAVAILABLE(tvos, watchos);
@end

NS_ASSUME_NONNULL_END

#endif /* __OCM_OBJC_STUB_METICKIT_METICKIT_H__ */
