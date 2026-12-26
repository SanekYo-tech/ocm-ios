#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Whether ios_system can run a command on this device.
typedef NS_ENUM(NSInteger, OCMShellCommandAvailability) {
    /// ios_system does not know the command at all.
    OCMShellCommandMissing,
    /// The command is listed in a command plist, but the framework that implements it is not embedded.
    OCMShellCommandUnavailable,
    OCMShellCommandAvailable,
};

/// Raw output of a running command: bytes from stdout (`isError == NO`) or from stderr (`isError == YES`).
typedef void (^OCMShellOutputBlock)(NSData *data, BOOL isError);

/// One command run through ios_system.
@interface OCMShellResult : NSObject
/// The command's exit code; 130 when it was interrupted, 125 or 1 when it could not be started.
@property (readonly) int exitCode;
/// The output that was kept: its first `headLength` bytes, then its last bytes.
@property (readonly) NSData *bytes;
@property (readonly) NSUInteger headLength;
/// Everything the command wrote, including what was dropped.
@property (readonly) unsigned long long totalBytes;
/// `YES` when output was dropped between the head and the tail.
@property (readonly) BOOL truncated;
/// A stop was requested while the command ran.
@property (readonly) BOOL killed;
/// The command ignored the stop and is still running; its streams were left in place for it.
@property (readonly) BOOL abandoned;
/// Why the command could not be started, with its trailing newline; `nil` when it ran.
@property (readonly, nullable) NSString *failure;
@end

/// Prepares ios_system on its console thread and confines it to the app's OpenCode workspace.
/// Idempotent; returns once the environment is ready.
void OCMShellInit(NSString *root);

/// Whether ios_system can run `command` here. Safe from any thread.
OCMShellCommandAvailability OCMShellHasCommand(NSString *command);

/// The external commands ios_system can run on this device, sorted.
NSArray<NSString *> *OCMShellAvailableCommands(void);

/// The environment as external commands see it (`NAME` to `value`).
NSDictionary<NSString *, NSString *> *OCMShellEnvironment(void);

/// Exports a variable for the commands that follow (the same table `OCMShellEnvironment` reads).
void OCMShellSetEnvironmentValue(NSString *name, NSString *value);
void OCMShellUnsetEnvironmentValue(NSString *name);

/// Runs one command on the console thread and blocks the caller until the command has ended.
///
/// `assignments` are `[name, value]` pairs that only this command sees; `stdinBody` is what the
/// command reads from stdin (a heredoc). While the command runs, `shouldKill` is polled on the
/// console thread and the command is stopped as soon as it returns YES. `output` receives the
/// command's bytes as they arrive, from reader threads.
OCMShellResult *OCMRunCommand(NSString *command,
                              NSString *cwd,
                              NSArray<NSArray<NSString *> *> *assignments,
                              NSData * _Nullable stdinBody,
                              BOOL (^ _Nullable shouldKill)(void),
                              OCMShellOutputBlock _Nullable output);

/// Asks the console thread to stop the command it is running.
void OCMShellKill(void);

/// `YES` while a command occupies the console thread.
BOOL OCMShellIsRunning(void);

/// Diagnostics: performs the locale switch every BSD command starts with and reports whether
/// the C library answered. Safe to call on any thread except the main one.
BOOL OCMShellLocaleProbe(void);

/// Runs `block` on the console thread and waits for it. Every ios_system call must go through here.
void OCMShellRunSync(dispatch_block_t block);

NS_ASSUME_NONNULL_END
