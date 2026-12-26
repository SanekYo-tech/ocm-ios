#import "AppLogShim.h"
#import <objc/message.h>
#import <objc/runtime.h>

// The Objective-C half of the logger. `AppLog.swift` owns the Swift half: the ring buffer that
// the diagnostics report quotes and the `os.Logger` writers. The two halves meet here:
//
//  * A shim calls `OCMLog(category, message)`. The message is redacted and cut right here, before
//    anything is stored, then handed to the Swift handler if one is installed. Otherwise it is
//    appended to a small C-side buffer (the newest 200 lines).
//  * `AppLog.install()` calls `OCMSetLogHandler` once. The handler is stored and everything the
//    buffer held is replayed to it, in order, before the call returns. From then on every line
//    goes straight to Swift; the buffer stays empty.
//  * `install()` runs at launch: the constructor at the end of this file queues
//    `+[CrashReporter start]` on the main queue, and that Swift method calls `AppLog.install()`
//    first. Until then only shim lines written during the first moments of the process wait in
//    the buffer.

// MARK: - Limits

static const NSUInteger kOCMLogMessageLimit = 400;
static const NSUInteger kOCMLogBufferLimit = 200;

// MARK: - Redaction

// Shared by every thread; NSRegularExpression is documented as thread-safe.
static NSRegularExpression *gAuthHeader;
static NSRegularExpression *gPrefixedToken;
static NSRegularExpression *gNamedSecret;
static NSRegularExpression *gURLCredentials;
static dispatch_once_t gPatternsOnce;

static NSRegularExpression *OCMPattern(NSString *text) {
    return [NSRegularExpression regularExpressionWithPattern:text
                                                    options:NSRegularExpressionCaseInsensitive
                                                      error:NULL];
}

static void OCMEnsurePatterns(void) {
    dispatch_once(&gPatternsOnce, ^{
        // "Authorization: Bearer abc..." and "Basic ...": the scheme stays, the credential goes.
        gAuthHeader = OCMPattern(@"(\\b(?:bearer|basic)\\s+)[A-Za-z0-9\\-._~+/=]{6,}");
        // Vendor tokens: sk-..., sk-ant-..., ghp_..., github_pat_..., glpat-..., xoxb-..., ocp_...
        gPrefixedToken = OCMPattern(@"\\b(?:sk|ghp|gho|ghu|ghs|ghr|github_pat|glpat|xox[baprs]|ocp)[-_][A-Za-z0-9\\-_]{8,}");
        // Named fields in JSON, query strings, headers or prose: "apiKey": "x", access_token=x,
        // refresh_token: x. The name and separator stay, the value goes.
        gNamedSecret = OCMPattern(@"\\b((?:api[_-]?key|access[_-]?token|refresh[_-]?token|id[_-]?token|client[_-]?secret|password|passwd|secret|token|key)[\"']?\\s*[:=]\\s*[\"']?)([^\\s\"'\\],;&|}]{3,})");
        // https://user:credential@host/
        gURLCredentials = OCMPattern(@"\\b([a-z][a-z0-9+.-]*://[^/\\s:@]+:)([^@\\s/]+)@");
    });
}

NSString *OCMLogClip(NSString *text, NSUInteger limit) {
    if (text.length <= limit) return text ?: @"";
    NSUInteger cut = limit;
    // Never cut between the two halves of a surrogate pair.
    if (cut > 0) {
        unichar last = [text characterAtIndex:cut - 1];
        if (last >= 0xD800 && last <= 0xDBFF) cut--;
    }
    return [[text substringToIndex:cut] stringByAppendingString:@"…"];
}

NSString *OCMLogRedact(NSString *message) {
    OCMEnsurePatterns();
    NSString *text = message ?: @"";
    text = [text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"];
    text = [gAuthHeader stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1••••"];
    text = [gPrefixedToken stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"••••"];
    text = [gNamedSecret stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1••••"];
    text = [gURLCredentials stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1••••@"];
    // One stored line per call: line breaks become a visible marker.
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" ⏎ "];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return OCMLogClip(text, kOCMLogMessageLimit);
}

// MARK: - Bridge

static NSLock *gBridgeLock;
static OCMLogHandler gHandler;
static NSMutableArray<NSDictionary<NSString *, NSString *> *> *gPending;
static dispatch_once_t gBridgeOnce;

static void OCMEnsureBridge(void) {
    dispatch_once(&gBridgeOnce, ^{
        gBridgeLock = [[NSLock alloc] init];
        gPending = [[NSMutableArray alloc] init];
    });
}

void OCMSetLogHandler(OCMLogHandler handler) {
    OCMEnsureBridge();
    OCMLogHandler installed = [handler copy];
    NSArray<NSDictionary<NSString *, NSString *> *> *pending = nil;
    [gBridgeLock lock];
    gHandler = installed;
    pending = [gPending copy];
    [gPending removeAllObjects];
    [gBridgeLock unlock];
    // Outside the lock: the handler may log, and it must never see the lock held.
    for (NSDictionary<NSString *, NSString *> *entry in pending) {
        installed(entry[@"category"], entry[@"message"]);
    }
}

void OCMLog(NSString *category, NSString *message) {
    OCMEnsureBridge();
    NSString *safe = OCMLogRedact(message);
    if (safe.length == 0) return;
    NSString *name = category.length ? category : @"app";
    OCMLogHandler handler = nil;
    [gBridgeLock lock];
    handler = gHandler;
    if (!handler) {
        if (gPending.count >= kOCMLogBufferLimit) [gPending removeObjectAtIndex:0];
        [gPending addObject:@{@"category": name, @"message": safe}];
    }
    [gBridgeLock unlock];
    if (handler) handler(name, safe);
}

// MARK: - Launch hook

// Nothing in Swift runs at launch before the UI, and `App.swift` must not change, so this
// constructor (it runs before `main`) queues one block on the main queue. The main queue first
// drains once the run loop of `UIApplicationMain` turns: that is where `CrashReporter.start()`
// runs, which installs the log bridge and registers MetricKit and the exception handler. The
// Swift class is looked up by its Objective-C name (`@objc(CrashReporter)`), so this file does not
// need the generated Swift header.
__attribute__((constructor))
static void OCMAppLogLaunch(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        Class reporter = NSClassFromString(@"CrashReporter");
        SEL start = NSSelectorFromString(@"start");
        if (reporter && start && class_respondsToSelector(object_getClass(reporter), start)) {
            ((void (*)(id, SEL))objc_msgSend)(reporter, start);
        }
    });
}
