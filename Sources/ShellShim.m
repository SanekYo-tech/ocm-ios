#import "ShellShim.h"
#import "AppLogShim.h"
#import <ios_system/ios_system.h>
#include <errno.h>
#include <locale.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Exported by ios_system (3.0.6 and later) but missing from its header. It decides whether
// the root command of a session is started inside an NSFileCoordinator.
extern void ios_IsMainThread(bool value);

// One command's output is kept as its first 64 KB and its last 512 KB; what lies between is dropped.
static const NSUInteger kOCMHeadBytes = 64 * 1024;
static const NSUInteger kOCMTailBytes = 512 * 1024;
// A command that is still running this long after a stop was requested is left to itself.
static const NSTimeInterval kOCMKillGrace = 10.0;
// How long a stopped thread gets to honour pthread_cancel before its wait is interrupted
// instead: an ordinary command is blocked in a cancellation point and ends at once, so this
// only delays the stop of a command that ignores cancellation.
static const NSTimeInterval kOCMKillEscalation = 0.7;
// How often such a wait is interrupted, until the thread ends or the grace period runs out.
static const NSTimeInterval kOCMNudgeInterval = 0.2;
// How long a command may run when its caller names no limit of its own: the job maximum.
static const NSTimeInterval kOCMDefaultCommandLimit = 10 * 60.0;
// How long a pipe reader may need to see EOF once the command has ended.
static const int64_t kOCMReaderGrace = 5 * NSEC_PER_SEC;
static const useconds_t kOCMPollInterval = 20000;
// How long a command's cleanup may take to finish before the console stops waiting for it
// (polls at `kOCMPollInterval`).
static const int kOCMCleanupWaitSpins = 500;
// A command that is still running this long is written to the log once, with what ios_system
// knows about it: the first lead when a command does not end.
static const NSTimeInterval kOCMSlowCommand = 3.0;
// Last-resort bound on waiting for the console thread. A job always ends by its own deadline
// (10 minutes at most) plus the kill grace, so reaching this means something went wrong.
static const int64_t kOCMConsoleWait = 20 * 60 * NSEC_PER_SEC;

// MARK: - Capture

/// Bounded, thread-safe output buffer: a head, a tail and a byte count.
@interface OCMCapture : NSObject
@property (readonly) NSData *bytes;
@property (readonly) NSUInteger headLength;
@property (readonly) unsigned long long totalBytes;
- (void)addBytes:(const void *)bytes length:(NSUInteger)length;
@end

@implementation OCMCapture {
    NSLock *_lock;
    NSMutableData *_head;
    NSMutableData *_tail;
    unsigned long long _total;
}

- (instancetype)init {
    if ((self = [super init])) {
        _lock = [[NSLock alloc] init];
        _head = [[NSMutableData alloc] init];
        _tail = [[NSMutableData alloc] init];
    }
    return self;
}

- (void)addBytes:(const void *)bytes length:(NSUInteger)length {
    if (length == 0) return;
    [_lock lock];
    _total += length;
    NSUInteger headRoom = kOCMHeadBytes - _head.length;
    if (headRoom > 0) {
        [_head appendBytes:bytes length:MIN(length, headRoom)];
    }
    [_tail appendBytes:bytes length:length];
    if (_tail.length > kOCMTailBytes) {
        [_tail replaceBytesInRange:NSMakeRange(0, _tail.length - kOCMTailBytes) withBytes:NULL length:0];
    }
    [_lock unlock];
}

- (NSData *)bytes {
    [_lock lock];
    NSData *data;
    if (_total <= _head.length) {
        // Nothing was dropped: the head is everything, and the tail only repeats it.
        data = [_head copy];
    } else {
        NSMutableData *both = [_head mutableCopy];
        [both appendData:_tail];
        data = [both copy];
    }
    [_lock unlock];
    return data;
}

- (NSUInteger)headLength {
    [_lock lock];
    NSUInteger length = _head.length;
    [_lock unlock];
    return length;
}

- (unsigned long long)totalBytes {
    [_lock lock];
    unsigned long long total = _total;
    [_lock unlock];
    return total;
}

@end

// MARK: - Pipe reader

/// Drains one end of a pipe on its own thread: everything it reads goes to the capture and to the callback.
@interface OCMPipeReader : NSObject
- (instancetype)initWithDescriptor:(int)descriptor
                           capture:(OCMCapture *)capture
                             output:(OCMShellOutputBlock)output
                            isError:(BOOL)isError;
/// Spawns the thread. On failure the descriptor is closed and the reader is inert.
- (BOOL)start;
/// Waits a bounded time for the reader to reach EOF.
- (void)waitUntilFinished;
/// Closes the descriptor of a reader that never started.
- (void)closeDescriptor;
@end

@interface OCMPipeReader ()
@property (assign) int descriptor;
@property (assign) BOOL isError;
@property (strong) dispatch_semaphore_t finished;
- (void)deliverBytes:(const void *)bytes length:(NSUInteger)length;
@end

static void *OCMPipeReaderMain(void *argument) {
    // The +1 that pthread_create received is released when `reader` goes out of scope.
    OCMPipeReader *reader = (__bridge_transfer OCMPipeReader *)argument;
    pthread_setname_np(reader.isError ? "ocm-pipe-err" : "ocm-pipe-out");
    @autoreleasepool {
        uint8_t buffer[16384];
        for (;;) {
            ssize_t count = read(reader.descriptor, buffer, sizeof(buffer));
            if (count > 0) {
                [reader deliverBytes:buffer length:(NSUInteger)count];
            } else if (count == 0) {
                break;  // EOF: every write end is closed.
            } else if (errno != EINTR) {
                break;
            }
        }
        close(reader.descriptor);
        reader.descriptor = -1;
        dispatch_semaphore_signal(reader.finished);
    }
    return NULL;
}

@implementation OCMPipeReader {
    OCMCapture *_capture;
    OCMShellOutputBlock _output;
    BOOL _isError;
}

- (instancetype)initWithDescriptor:(int)descriptor
                           capture:(OCMCapture *)capture
                             output:(OCMShellOutputBlock)output
                            isError:(BOOL)isError {
    if ((self = [super init])) {
        _descriptor = descriptor;
        _capture = capture;
        _output = [output copy];
        _isError = isError;
        _finished = dispatch_semaphore_create(0);
    }
    return self;
}

- (BOOL)start {
    pthread_t thread;
    if (pthread_create(&thread, NULL, OCMPipeReaderMain, (__bridge_retained void *)self) != 0) {
        close(_descriptor);
        _descriptor = -1;
        return NO;
    }
    pthread_detach(thread);
    return YES;
}

- (void)waitUntilFinished {
    dispatch_semaphore_wait(_finished, dispatch_time(DISPATCH_TIME_NOW, kOCMReaderGrace));
}

- (void)closeDescriptor {
    if (_descriptor >= 0) {
        close(_descriptor);
        _descriptor = -1;
    }
}

- (void)deliverBytes:(const void *)bytes length:(NSUInteger)length {
    [_capture addBytes:bytes length:length];
    if (_output) {
        _output([NSData dataWithBytes:bytes length:length], _isError);
    }
}

@end

// MARK: - Result

@interface OCMShellResult ()
// Redeclared readwrite so the implementation can synthesize their storage.
@property int exitCode;
@property NSData *bytes;
@property NSUInteger headLength;
@property unsigned long long totalBytes;
@property BOOL truncated;
@property BOOL killed;
@property BOOL abandoned;
@property (nullable) NSString *failure;
@end

@implementation OCMShellResult

- (instancetype)initWithExitCode:(int)exitCode
                           bytes:(NSData *)bytes
                      headLength:(NSUInteger)headLength
                      totalBytes:(unsigned long long)totalBytes
                       truncated:(BOOL)truncated
                           killed:(BOOL)killed
                        abandoned:(BOOL)abandoned
                          failure:(NSString *)failure {
    if ((self = [super init])) {
        _exitCode = exitCode;
        _bytes = [bytes copy];
        _headLength = headLength;
        _totalBytes = totalBytes;
        _truncated = truncated;
        _killed = killed;
        _abandoned = abandoned;
        _failure = [failure copy];
    }
    return self;
}

@end

// MARK: - Console thread

static NSMutableArray<dispatch_block_t> *gConsoleQueue;
static NSLock *gConsoleLock;
static dispatch_semaphore_t gConsoleWakeUp;
static dispatch_once_t gConsoleOnce;
static pthread_t gConsoleThread = 0;
static NSURL *gRootURL = nil;
static atomic_int gRunning = 0;

// ios_system keeps commands from starting or ending while another one is still ending: several
// of its functions spin on this counter, which its libc replacement exports.
extern _Atomic(int) cleanup_counter;

/// Interrupts the wait of the thread it runs on and nothing else: the syscall reports EINTR, and
/// the command decides what to do with that. `tail -f` treats a failed kevent() as fatal and
/// leaves through ios_exit, so ios_system's own cleanup runs as for any ended command. The
/// handler never ends the thread itself: a pthread_exit from here tore the thread out of that
/// cleanup and left its pid taken.
static void OCMStopSignalHandler(int signalNumber) {
    (void)signalNumber;
}

/// Waits, with a bound, for a command's cleanup to finish. `NO` when one is wedged: a thread
/// cancelled inside its cleanup handler never decrements the counter again, and every later
/// command would spin on it forever. The counter is reset then, so the console stays usable.
static BOOL OCMCleanupSettled(void) {
    int spins = 0;
    while (cleanup_counter > 0 && spins < kOCMCleanupWaitSpins) {
        usleep(kOCMPollInterval);
        spins++;
    }
    if (cleanup_counter <= 0) return YES;
    OCMLog(@"shell", [NSString stringWithFormat:@"ios_system cleanup counter stuck at %d: resetting it",
                       cleanup_counter]);
    atomic_store(&cleanup_counter, 0);
    return NO;
}

static OCMShellResult *OCMExecuteOnConsole(NSString *command,
                                           NSString *cwd,
                                           NSArray<NSArray<NSString *> *> *assignments,
                                           NSData *stdinBody,
                                           BOOL (^shouldKill)(void),
                                           OCMShellOutputBlock output);

static void *OCMConsoleMain(void *argument) {
    (void)argument;
    pthread_setname_np("ocm-shell-console");
    for (;;) {
        @autoreleasepool {
            dispatch_block_t block = nil;
            [gConsoleLock lock];
            if (gConsoleQueue.count > 0) {
                block = gConsoleQueue[0];
                [gConsoleQueue removeObjectAtIndex:0];
            }
            [gConsoleLock unlock];
            if (block) {
                @autoreleasepool {
                    block();
                }
                continue;
            }
            // Sleeps until a block is queued: no wake-ups while the shell is idle, including
            // while the app is kept alive in the background.
            dispatch_semaphore_wait(gConsoleWakeUp, DISPATCH_TIME_FOREVER);
        }
    }
    return NULL;
}

static void OCMSetupConsole(void) {
    dispatch_once(&gConsoleOnce, ^{
        gConsoleLock = [[NSLock alloc] init];
        gConsoleQueue = [[NSMutableArray alloc] init];
        gConsoleWakeUp = dispatch_semaphore_create(0);
    });
}

/// `NO` when the console thread could not be started; the shell is unusable then, but nothing waits.
static BOOL OCMEnsureConsoleThread(void) {
    OCMSetupConsole();
    [gConsoleLock lock];
    BOOL ready = (gConsoleThread != 0);
    if (!ready) {
        pthread_t thread = 0;
        if (pthread_create(&thread, NULL, OCMConsoleMain, NULL) == 0) {
            gConsoleThread = thread;
            ready = YES;
        }
    }
    [gConsoleLock unlock];
    return ready;
}

void OCMShellRunSync(dispatch_block_t block) {
    if (!OCMEnsureConsoleThread()) return;
    if (pthread_equal(pthread_self(), gConsoleThread) != 0) {
        block();
        return;
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [gConsoleLock lock];
    [gConsoleQueue addObject:^{
        @autoreleasepool {
            block();
            dispatch_semaphore_signal(done);
        }
    }];
    dispatch_semaphore_signal(gConsoleWakeUp);
    [gConsoleLock unlock];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, kOCMConsoleWait)) != 0) {
        // The block stays queued and finishes on its own; this caller stops waiting instead of hanging.
        NSLog(@"[shell] a console block did not finish in time");
        OCMLog(@"shell", [NSString stringWithFormat:@"console wait timeout after %.0f s: the block stays queued",
                          (double)(kOCMConsoleWait / NSEC_PER_SEC)]);
    }
}

// MARK: - Environment

void OCMShellInit(NSString *root) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OCMEnsureConsoleThread();
        OCMShellRunSync(^{
            @autoreleasepool {
                initializeEnvironment();
                joinMainThread = false;
                sideLoading = true;

                // The wait of a command that ignores pthread_cancel is interrupted by a signal
                // instead (see the wait loop in `OCMExecuteOnConsole`). Dispositions are
                // process-wide; nothing else in this app uses SIGUSR1. No SA_RESTART: the point
                // of the signal is the EINTR.
                struct sigaction stop;
                memset(&stop, 0, sizeof(stop));
                stop.sa_handler = OCMStopSignalHandler;
                sigemptyset(&stop.sa_mask);
                stop.sa_flags = 0;
                sigaction(SIGUSR1, &stop, NULL);

                // The shell writes to pipes from Swift and from ios_system commands; a reader
                // that went away must give EPIPE, not kill the app. ios_system's command
                // threads install their own SIGPIPE handler per command.
                signal(SIGPIPE, SIG_IGN);

                NSURL *rootURL = [NSURL fileURLWithPath:root isDirectory:YES];
                gRootURL = rootURL;
                ios_setMiniRootURL(rootURL);
                ios_setMiniRoot(root);
                ios_setDirectoryURL(rootURL);
                // A root command whose plist entry says it works on files would run inside an
                // NSFileCoordinator. Its first use waits for the system's file coordination
                // service, which can take ten-odd seconds to answer: the first `ls` of a session
                // seemed to hang. Nothing the shell touches belongs to a remote file provider,
                // so nothing is coordinated. The session must exist by then -- ios_setMiniRootURL
                // creates it -- since the flag lives in the session.
                ios_IsMainThread(false);

                ios_setenv("HOME", root.UTF8String, 1);
                ios_setenv("PWD", root.UTF8String, 1);
                ios_setenv("TMPDIR", NSTemporaryDirectory().UTF8String, 1);
                NSString *wasmDir = [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"wasm"];
                NSString *path;
                if ([[NSFileManager defaultManager] fileExistsAtPath:wasmDir]) {
                    path = [NSString stringWithFormat:@"%@/bin:/usr/local/bin:/usr/bin:/bin:%@", root, wasmDir];
                } else {
                    path = [NSString stringWithFormat:@"%@/bin:/usr/local/bin:/usr/bin:/bin", root];
                }
                ios_setenv("PATH", path.UTF8String, 1);
                ios_setenv("LANG", "C.UTF-8", 1);
                // Darwin has no "C.UTF-8" locale: setlocale(LC_ALL, "") fails on it, which
                // leaves every native tool in the C locale anyway and makes the ones that
                // check (bsdtar: "Failed to set default locale") warn. LC_ALL=C is accepted
                // everywhere and changes nothing else: the WASI modules only know the C
                // locale, UTF-8 bytes pass through every tool as they are, and CPython
                // switches on its UTF-8 mode by itself under the C locale.
                ios_setenv("LC_ALL", "C", 1);
                // Apple's tar (bsdtar) packs extended attributes and resource forks into
                // AppleDouble "._name" entries and unpacks such entries of a Mac-made
                // archive back into the files; neither is wanted for archives shared with
                // other systems. An archive from a Mac is extracted with
                // `tar -xzf a.tgz --exclude='._*'`.
                ios_setenv("COPYFILE_DISABLE", "1", 1);
                ios_setenv("TERM", "xterm-256color", 1);
                // curl verifies TLS through OpenSSL, which has no default store on iOS: the
                // bundle carries the Mozilla roots, for it as for Python.
                NSString *roots = [[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"];
                if (roots.length > 0) ios_setenv("SSL_CERT_FILE", roots.UTF8String, 1);
                // The command list is loaded lazily; do it now, while only this thread runs.
                (void)ios_executable("ls");
            }
        });
    });
}

NSDictionary<NSString *, NSString *> *OCMShellEnvironment(void) {
    __block NSDictionary<NSString *, NSString *> *table = nil;
    OCMShellRunSync(^{
        NSMutableDictionary<NSString *, NSString *> *result = [NSMutableDictionary dictionary];
        for (NSString *entry in environmentAsArray()) {
            NSRange equals = [entry rangeOfString:@"="];
            if (equals.location == NSNotFound || equals.location == 0) continue;
            result[[entry substringToIndex:equals.location]] = [entry substringFromIndex:equals.location + 1];
        }
        table = [result copy];
    });
    return table ?: @{};
}

void OCMShellSetEnvironmentValue(NSString *name, NSString *value) {
    OCMShellRunSync(^{
        ios_setenv(name.UTF8String ?: "", value.UTF8String ?: "", 1);
    });
}

void OCMShellUnsetEnvironmentValue(NSString *name) {
    OCMShellRunSync(^{
        ios_unsetenv(name.UTF8String ?: "");
    });
}

// MARK: - Command availability

// `ios_executable` answers for every name in the command plists, whether or not the framework that
// implements it was embedded. The plists name that framework for each command, so the bundle is checked.
// Commands ios_system implements itself ("SELF") are not in this table.
static NSDictionary<NSString *, NSString *> *gCommandBinaries;
// Every name of both plists, "SELF" commands included.
static NSSet<NSString *> *gKnownCommands;
static dispatch_once_t gCommandListOnce;

// Known to fail on this device although the framework it is listed under is embedded.
static BOOL OCMBrokenCommand(NSString *command) {
    // `wol` is listed under network_ios, but that framework exports no entry point for it.
    return [command isEqualToString:@"say"] || [command isEqualToString:@"wol"];
}

static void OCMEnsureCommandList(void) {
    dispatch_once(&gCommandListOnce, ^{
        NSMutableDictionary<NSString *, NSString *> *binaries = [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *known = [NSMutableSet set];
        NSBundle *bundle = [NSBundle mainBundle];
        for (NSString *name in @[@"commandDictionary", @"extraCommandsDictionary"]) {
            NSURL *url = [bundle URLForResource:name withExtension:@"plist"];
            NSData *data = url ? [NSData dataWithContentsOfURL:url options:0 error:NULL] : nil;
            id plist = data ? [NSPropertyListSerialization propertyListWithData:data
                                                                        options:NSPropertyListImmutable
                                                                         format:NULL
                                                                          error:NULL] : nil;
            if (![plist isKindOfClass:[NSDictionary class]]) continue;
            [(NSDictionary *)plist enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
                NSString *binary = nil;
                if ([value isKindOfClass:[NSArray class]] && [(NSArray *)value count] > 0) {
                    binary = [(NSArray *)value firstObject];
                } else if ([value isKindOfClass:[NSDictionary class]]) {
                    binary = [(NSDictionary *)value objectForKey:@"bin"];
                }
                [known addObject:key];
                if ([binary isKindOfClass:[NSString class]] && binary.length > 0 && ![binary isEqualToString:@"SELF"]) {
                    binaries[key] = binary;
                }
            }];
        }
        gCommandBinaries = [binaries copy];
        gKnownCommands = [known copy];
    });
}

static NSString *OCMWasmToolPath(NSString *command) {
    if (command.length == 0 || [command containsString:@"/"]) return nil;
    NSString *wasmDir = [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"wasm"];
    NSString *candidate = [wasmDir stringByAppendingPathComponent:[command stringByAppendingString:@".wasm3"]];
    return [[NSFileManager defaultManager] fileExistsAtPath:candidate] ? candidate : nil;
}

OCMShellCommandAvailability OCMShellHasCommand(NSString *command) {
    if (command.length == 0) return OCMShellCommandMissing;
    if (OCMWasmToolPath(command) != nil) return OCMShellCommandAvailable;
    if (ios_executable(command.UTF8String) == 0) return OCMShellCommandMissing;
    if (OCMBrokenCommand(command)) return OCMShellCommandUnavailable;
    OCMEnsureCommandList();
    NSString *binary = gCommandBinaries[command];
    if (binary.length == 0) return OCMShellCommandAvailable;
    NSString *path = [[NSBundle mainBundle].privateFrameworksPath stringByAppendingPathComponent:binary];
    return [[NSFileManager defaultManager] fileExistsAtPath:path] ? OCMShellCommandAvailable
                                                                  : OCMShellCommandUnavailable;
}

NSArray<NSString *> *OCMShellAvailableCommands(void) {
    OCMEnsureCommandList();
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (NSString *name in gKnownCommands) {
        if (OCMShellHasCommand(name) == OCMShellCommandAvailable) {
            [names addObject:name];
        }
    }
    NSString *wasmDir = [[NSBundle mainBundle].resourcePath stringByAppendingPathComponent:@"wasm"];
    NSArray<NSString *> *entries = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:wasmDir error:nil];
    for (NSString *file in entries) {
        if ([file hasSuffix:@".wasm3"]) {
            [names addObject:[file stringByDeletingPathExtension]];
        }
    }
    return [[names allObjects] sortedArrayUsingSelector:@selector(compare:)];
}

// MARK: - Running a command

static OCMShellResult *OCMExecuteOnConsole(NSString *command,
                                           NSString *cwd,
                                           NSArray<NSArray<NSString *> *> *assignments,
                                           NSData *stdinBody,
                                           BOOL (^shouldKill)(void),
                                           OCMShellOutputBlock output) {
    @autoreleasepool {
        // Everything is declared up front: `goto cleanup` must not skip an initialisation.
        FILE *input = NULL;
        FILE *outputStream = NULL;
        FILE *errorStream = NULL;
        int outputPipe[2] = {-1, -1};
        int errorPipe[2] = {-1, -1};
        OCMCapture *capture = [[OCMCapture alloc] init];
        OCMPipeReader *outputReader = nil;
        OCMPipeReader *errorReader = nil;
        NSString *failure = nil;
        NSDate *killStartedAt = nil;
        NSDate *startedAt = nil;
        int exitCode = 0;
        int systemResult = 0;
        int pid = 0;
        BOOL outputStarted = NO;
        BOOL errorStarted = NO;
        BOOL killed = NO;
        BOOL abandoned = NO;
        BOOL rootCancelled = NO;
        BOOL stageCancelled = NO;
        BOOL rootSignalled = NO;
        NSDate *nudgedAt = nil;
        BOOL slowLogged = NO;

        atomic_store(&gRunning, 1);

        if (command.length == 0) goto cleanup;

        // Stopped before it began: never start it.
        if (shouldKill != nil && shouldKill()) {
            killed = YES;
            exitCode = 130;
            goto cleanup;
        }

        if (pipe(outputPipe) != 0) {
            failure = @"shell: cannot create the output stream\n";
            exitCode = 1;
            goto cleanup;
        }
        if (pipe(errorPipe) != 0) {
            close(outputPipe[0]);
            close(outputPipe[1]);
            failure = @"shell: cannot create the output stream\n";
            exitCode = 1;
            goto cleanup;
        }
        outputStream = fdopen(outputPipe[1], "w");
        errorStream = fdopen(errorPipe[1], "w");
        if (outputStream == NULL || errorStream == NULL) {
            if (outputStream == NULL) close(outputPipe[1]);
            if (errorStream == NULL) close(errorPipe[1]);
            close(outputPipe[0]);
            close(errorPipe[0]);
            failure = @"shell: cannot create the output stream\n";
            exitCode = 1;
            goto cleanup;
        }
        outputReader = [[OCMPipeReader alloc] initWithDescriptor:outputPipe[0] capture:capture output:output isError:NO];
        errorReader = [[OCMPipeReader alloc] initWithDescriptor:errorPipe[0] capture:capture output:output isError:YES];
        outputStarted = [outputReader start];
        errorStarted = [errorReader start];
        if (!outputStarted || !errorStarted) {
            failure = @"shell: cannot start reading the command output\n";
            exitCode = 1;
            goto cleanup;
        }

        if (stdinBody != nil) {
            input = tmpfile();
            if (input == NULL) {
                failure = @"shell: cannot create the input stream\n";
                exitCode = 1;
                goto cleanup;
            }
            if (stdinBody.length > 0) {
                fwrite(stdinBody.bytes, 1, stdinBody.length, input);
            }
            rewind(input);
        } else {
            // Never NULL: ios_system's cleanup and the commands themselves call fileno() on all
            // three streams. With a NULL stdin `cat` crashed inside its file loop, the crash
            // handler then crashed again in the cleanup, and the thread ended deadlocked on a
            // stdio lock with its pid still taken -- every external command hung this way.
            // /dev/null reads as end of file at once.
            input = fopen("/dev/null", "r");
            if (input == NULL) {
                failure = @"shell: cannot open /dev/null\n";
                exitCode = 1;
                goto cleanup;
            }
        }

        // The fork records the current directory; ios_system returns the process to it when the
        // command ends. The command itself is moved to its own directory afterwards.
        if (gRootURL == nil) {
            failure = @"shell: the console is not initialized\n";
            exitCode = 1;
            goto cleanup;
        }
        // A command that was given up on earlier may still be ending. ios_system would spin on
        // that without a bound of its own, so it is waited for here first.
        (void)OCMCleanupSettled();
        ios_setDirectoryURL(gRootURL);
        pid = ios_fork();
        if (pid <= 0) {
            failure = @"shell: cannot start the command\n";
            exitCode = 1;
            goto cleanup;
        }
        ios_setDirectoryURL([NSURL fileURLWithPath:cwd isDirectory:YES]);
        ios_setenv("PWD", cwd.UTF8String ?: "", 1);
        for (NSArray<NSString *> *pair in assignments) {
            if (pair.count == 2) {
                ios_setenv(pair[0].UTF8String ?: "", pair[1].UTF8String ?: "", 1);
            }
        }

        // ios_system copies the session streams into the thread-local ones only while those are NULL,
        // so both are set for every command and cleared again below.
        ios_setStreams(input, outputStream, errorStream);
        thread_stdin = input;
        thread_stdout = outputStream;
        thread_stderr = errorStream;

        // ios_system registers a thread as the session's "last thread" in exactly one case: a pipe
        // stage started while the session had none. That thread stays joinable ("will be joined
        // later"); every other thread is detached. The stages of this command are all started
        // before ios_system returns, so the last thread read here belongs to it -- unless it was
        // already there before, left behind by an earlier command that never ended cleanly.
        pthread_t previousLast = ios_getLastThreadId();
        startedAt = [NSDate date];
        systemResult = ios_system(command.UTF8String ?: "");
        pthread_t last = ios_getLastThreadId();
        pthread_t stage = (last != previousLast && (intptr_t)last > 0) ? last : 0;

        // `joinMainThread` is off, so ios_system returns at once. Completion follows the contract
        // of ios_waitpid (libc_replacement.c): ios_getThreadId is -1 until the thread starts,
        // positive while it runs and 0 once its cleanup has released the pid. A pipe stage is
        // waited for as well: it writes into the streams closed below, through the session's
        // last thread, which its cleanup clears.
        for (;;) {
            pthread_t running = ios_getThreadId(pid);
            if (running == 0 && (stage == 0 || ios_getLastThreadId() == 0)) break;
            // A caller that passes no `shouldKill` still gets a bound, the longest a job may
            // run, so one runaway command never holds the console for good.
            BOOL stop = (shouldKill != nil) ? shouldKill()
                                            : (-[startedAt timeIntervalSinceNow] > kOCMDefaultCommandLimit);
            if (stop) {
                if (killStartedAt == nil) killStartedAt = [NSDate date];
                // One cancellation per thread, aimed at a thread this command owns and only once
                // that thread exists: the root's, and the stage's once the root is gone. ios_kill()
                // is deliberately not used: it acts on the session's root-thread field, which
                // ios_system clears only when a command ends by itself, so after a command was
                // given up on the field can name a thread that no longer exists. And a second
                // cancellation could land inside the thread's cleanup handler and leave it
                // half-done.
                // pthread_cancel only acts at a cancellation point, and a command may wait where
                // there is none (`tail -f` sits in kevent() until its file changes). Such a thread
                // is interrupted by a signal instead, every 0.2 s from kOCMKillEscalation on: the
                // wait returns EINTR, and a command with nothing to fall back to ends by itself
                // and cleans up. A thread that keeps going is left to the grace period. One that
                // is already in its cleanup is left alone: ios_system counts the cleanups in progress.
                BOOL escalate = -[killStartedAt timeIntervalSinceNow] > kOCMKillEscalation;
                if (escalate && nudgedAt == nil) nudgedAt = [NSDate date];
                BOOL nudge = (nudgedAt != nil && -[nudgedAt timeIntervalSinceNow] >= kOCMNudgeInterval
                              && cleanup_counter == 0);
                if ((intptr_t)running > 0) {
                    if (!rootCancelled) {
                        rootCancelled = YES;
                        pthread_cancel(running);
                    } else if (nudge) {
                        if (!rootSignalled) {
                            rootSignalled = YES;
                            OCMLog(@"shell", [NSString stringWithFormat:@"cancel had no effect, interrupting the wait of: %@",
                                              OCMLogClip(command, 200)]);
                        }
                        pthread_kill(running, SIGUSR1);
                        nudgedAt = [NSDate date];
                    }
                } else if (stage != 0 && ios_getLastThreadId() == stage) {
                    if (!stageCancelled) {
                        stageCancelled = YES;
                        pthread_cancel(stage);
                    } else if (nudge) {
                        pthread_kill(stage, SIGUSR1);
                        nudgedAt = [NSDate date];
                    }
                }
            }
            if (!slowLogged && -[startedAt timeIntervalSinceNow] > kOCMSlowCommand) {
                slowLogged = YES;
                OCMLog(@"shell", [NSString stringWithFormat:
                    @"still running after %.0f s: thread %p, last thread %p, status %d, stop requested: %s ⏎  command: %@",
                    kOCMSlowCommand, running, ios_getLastThreadId(), ios_getCommandStatus(),
                    killStartedAt != nil ? "yes" : "no", OCMLogClip(command, 200)]);
            }
            if (killStartedAt != nil && -[killStartedAt timeIntervalSinceNow] > kOCMKillGrace) {
                OCMLog(@"shell", [NSString stringWithFormat:@"kill grace of %.0f s expired, giving up on: %@",
                                  kOCMKillGrace, OCMLogClip(command, 200)]);
                abandoned = YES;
                break;
            }
            usleep(kOCMPollInterval);
        }

        if (killStartedAt != nil) killed = YES;
        if (stage != 0 && !abandoned) {
            // The stage is joinable and has ended; joining frees its stack.
            pthread_join(stage, NULL);
        }
        if (abandoned) {
            if (ios_getThreadId(pid) == (pthread_t)-1) {
                // It never started, so nothing will release the pid or the lock ios_fork left held:
                // give both back, or the next command would wait for them forever. Nothing is left
                // running either, so the pipes are closed as usual.
                ios_storeThreadId(pthread_self());
                ios_releaseThreadId(pid);
                abandoned = NO;
                exitCode = 130;
            } else {
                // The thread ignored the stop and may never end. It must not take the console
                // with it: the pid is released and the next command gets a fresh one. Its streams
                // and the readers are left in place for it; should it end after all, its cleanup
                // finds no pid of its own and only closes those streams.
                (void)OCMCleanupSettled();
                if (ios_getThreadId(pid) > 0) ios_releaseThreadId(pid);
            }
        } else {
            // The command's cleanup restores the environment and the directory a moment after its
            // thread is released; wait for that so nothing here lands in the wrong table.
            int spins = 0;
            while (ios_currentPid() == pid && spins < 2000) {
                usleep(1000);
                spins++;
            }
            int status = ios_getCommandStatus();
            // A command that was stopped reports 0.
            exitCode = killed ? 130 : (status != 0 ? status : systemResult);
        }

    cleanup:
        thread_stdin = NULL;
        thread_stdout = NULL;
        thread_stderr = NULL;
        ios_setStreams(NULL, NULL, NULL);

        // Diagnostics only: nothing below changes what the callers see.
        if (failure != nil) {
            OCMLog(@"shell", [NSString stringWithFormat:@"command did not start (exit %d): %@ command: %@",
                              exitCode, failure, OCMLogClip(command, 200)]);
        }
        if (abandoned) {
            OCMLog(@"shell", [NSString stringWithFormat:@"command given up on: pid %d, thread %p ⏎  command: %@",
                              pid, ios_getThreadId(pid), OCMLogClip(command, 200)]);
        }

        if (abandoned) {
            // The command may still write into the pipes: leave the streams and the readers to it.
            outputStream = NULL;
            errorStream = NULL;
            input = NULL;
            outputReader = nil;
            errorReader = nil;
        }
        if (outputStream != NULL) fclose(outputStream);
        if (errorStream != NULL) fclose(errorStream);
        if (input != NULL) fclose(input);
        if (outputReader != nil) {
            if (outputStarted) {
                [outputReader waitUntilFinished];
            } else {
                [outputReader closeDescriptor];
            }
        }
        if (errorReader != nil) {
            if (errorStarted) {
                [errorReader waitUntilFinished];
            } else {
                [errorReader closeDescriptor];
            }
        }

        atomic_store(&gRunning, 0);
        return [[OCMShellResult alloc] initWithExitCode:exitCode
                                                  bytes:capture.bytes
                                             headLength:capture.headLength
                                             totalBytes:capture.totalBytes
                                              truncated:(capture.totalBytes > capture.bytes.length)
                                                  killed:killed
                                               abandoned:abandoned
                                                failure:failure];
    }
}

OCMShellResult *OCMRunCommand(NSString *command,
                              NSString *cwd,
                              NSArray<NSArray<NSString *> *> *assignments,
                              NSData *stdinBody,
                              BOOL (^shouldKill)(void),
                              OCMShellOutputBlock output) {
    __block OCMShellResult *result = nil;
    OCMShellRunSync(^{
        result = OCMExecuteOnConsole(command ?: @"", cwd ?: @"", assignments ?: @[], stdinBody, shouldKill, output);
    });
    if (result == nil) {
        OCMLog(@"shell", [NSString stringWithFormat:@"command did not start: the console thread is unavailable: %@",
                          OCMLogClip(command, 200)]);
    }
    return result ?: [[OCMShellResult alloc] initWithExitCode:1
                                                        bytes:[NSData data]
                                                   headLength:0
                                                   totalBytes:0
                                                    truncated:NO
                                                        killed:NO
                                                     abandoned:NO
                                                      failure:@"shell: the console thread is unavailable\n"];
}

void OCMShellKill(void) {
    // Jobs are stopped through the `shouldKill` closure they hand to OCMRunCommand, which names
    // the job to stop. A global flag could only hit whichever job happened to be running next, so
    // this function does nothing and stays only for source compatibility.
}

BOOL OCMShellIsRunning(void) {
    return atomic_load(&gRunning) != 0;
}

BOOL OCMShellLocaleProbe(void) {
    // Diagnostics: the first thing every BSD command does. Answers whether the C library's
    // locale switch returns at all in this process, on a thread of the caller's choosing.
    return setlocale(LC_CTYPE, "") != NULL;
}
