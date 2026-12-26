#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs a `git ...` command against the repository containing `cwd`.
NSString *OCMGitRun(NSString *command, NSString *cwd);

/// True if the raw shell command is a git invocation.
BOOL OCMGitIsCommand(NSString *command);

/// Exit status of the last OCMGitRun call.
int OCMGitLastExit(void);

/// Asks the running command (a clone, fetch or push in progress) to stop; the next libgit2
/// progress callback aborts with "<command> cancelled". Safe from any thread.
void OCMGitCancel(void);

NS_ASSUME_NONNULL_END