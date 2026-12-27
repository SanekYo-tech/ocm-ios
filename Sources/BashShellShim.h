#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One command started through ios_system by OCMBashSpawn.
@interface OCMBashSystemProcess : NSObject
/// The ios_system virtual pid.
@property (readonly) int32_t identifier;
/// `YES` once the command's thread has released its pid.
@property (readonly) BOOL hasEnded;
/// `YES` when the command ignored a stop for the whole grace period.
@property (readonly) BOOL abandoned;
/// Blocks until the command ended and returns the wait(2) style status: exit code << 8,
/// or the signal number when it was stopped. Closes the duplicated streams and the
/// session; call it on the thread that called OCMBashSpawn.
- (int32_t)wait;
/// SIGTERM: cancels the command's thread; the status becomes 128 + 15 when it stops.
- (void)terminate;
/// SIGKILL: cancels the command's thread; the status becomes 128 + 9 when it stops.
- (void)kill;
@end

/// Starts `argv` as one ios_system command with exactly this environment ("NAME=value"
/// list), working directory and standard descriptors. The descriptors are duplicated
/// before this returns, so the caller may close its own. All ios_system calls for the
/// command happen on the calling thread, serialized with the other spawns; every command
/// gets its own ios_system session so its exit status and error output are its own.
/// Returns nil when the command could not be started at all.
OCMBashSystemProcess * _Nullable OCMBashSpawn(NSArray<NSString *> *argv,
                                             NSArray<NSString *> *environment,
                                             NSString *directory,
                                             int32_t standardInput,
                                             int32_t standardOutput,
                                             int32_t standardError);

NS_ASSUME_NONNULL_END
