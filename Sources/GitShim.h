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

/// What the official client's `Project.resolve` reads from the repository containing `cwd`:
/// `origin` (the URL of that remote), `root` (the lexically first root commit of HEAD) and
/// `cached` (the id kept in `<common dir>/opencode`). Empty outside a repository.
NSDictionary<NSString *, NSString *> *OCMGitProjectFacts(NSString *cwd);

NS_ASSUME_NONNULL_END