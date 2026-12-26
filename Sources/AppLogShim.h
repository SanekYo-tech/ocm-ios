#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Receives every line logged through `OCMLog`, from any thread.
typedef void (^OCMLogHandler)(NSString *category, NSString *message);

/// Installs the Swift handler and replays, in order, the lines that were logged before it
/// existed. Calling it again replaces the handler; `AppLog.install()` does it once.
void OCMSetLogHandler(OCMLogHandler handler);

/// Logs one line from the Objective-C side. `category` names the subsystem (`shell`, `python`,
/// `git`, `zen`, ...), `message` is one line of text. Secrets are redacted and the message is cut
/// to 400 characters before it is stored or forwarded. Until a handler is installed the lines
/// wait in a C-side buffer of 200 entries.
void OCMLog(NSString *category, NSString *message);

/// The redaction `OCMLog` applies: strips `Bearer ...`, `sk-...` / `ghp_...` style tokens and the
/// values of `apiKey` / `access_token` / `refresh_token` style fields, flattens newlines and cuts
/// the result to 400 characters. The Swift side calls it too, so both sides redact alike.
NSString *OCMLogRedact(NSString *message);

/// The first `limit` characters of `text`, with an ellipsis when something was cut. Never splits
/// a surrogate pair.
NSString *OCMLogClip(NSString *text, NSUInteger limit);

NS_ASSUME_NONNULL_END
