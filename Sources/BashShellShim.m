#import "BashShellShim.h"
#import "OCMFdProbe.h"
#import <ios_system/ios_system.h>

#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <sched.h>
#include <sys/stat.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Exported by ios_system (3.0.6 and later) but missing from its header.
extern void ios_IsMainThread(bool value);
// ios_system's libc replacement counts the command threads that are inside their cleanup;
// `ios_fork` spins on it without a bound. Declared here (as in ShellShim.m) so a thread that
// was cancelled inside its cleanup can never make every later spawn spin forever.
extern _Atomic(int) cleanup_counter;
// The environment of one pid, addressed explicitly instead of through the "current pid".
extern int ios_setenv_pid(const char *variableName, const char *value, int overwrite, pid_t pid);
extern int ios_unsetenv_pid(const char *variableName, pid_t pid);

// A command that is still running this long after a stop was requested is left to itself
// (the notice says so) and the shell moves on.
static const NSTimeInterval kOCMBashKillGrace = 10.0;
// How long a cancelled thread gets before its blocking calls are interrupted by a signal.
static const NSTimeInterval kOCMBashKillEscalation = 0.7;
static const NSTimeInterval kOCMBashNudgeInterval = 0.2;
static const useconds_t kOCMBashPollInterval = 10000;
// How long to wait for the cleanups in progress before a spawn (polls at the interval above).
static const int kOCMBashCleanupWaitSpins = 500;
// How long a started command gets to register its thread in its pid before the pid is
// treated as lost (see -wait).
static const NSTimeInterval kOCMBashStartGrace = 1.0;
// How often a fork is retried when a cleanup moved the "current pid" under it.
static const int kOCMBashForkAttempts = 3;

// Spawn construction (session switch, ios_fork, directory, environment, streams and the
// ios_system call itself) is serialized: ios_system keeps a single "current pid" and a
// single pid_mtx across all threads, so two forks must never overlap.
static NSLock *gBashSpawnLock;
static dispatch_once_t gBashSpawnOnce;
static _Atomic(uint32_t) gBashSessionCounter = 0x4F434D00u;

static void OCMBashStopSignalHandler(int signalNumber) {
    (void)signalNumber;
}

static void OCMBashSetup(void) {
    dispatch_once(&gBashSpawnOnce, ^{
        gBashSpawnLock = [[NSLock alloc] init];
        // The wait of a cancelled command that ignores pthread_cancel is interrupted by a
        // signal instead. No SA_RESTART: the point of the signal is the EINTR. Nothing else
        // in the app uses SIGUSR1.
        struct sigaction stop;
        memset(&stop, 0, sizeof(stop));
        stop.sa_handler = OCMBashStopSignalHandler;
        sigemptyset(&stop.sa_mask);
        stop.sa_flags = 0;
        sigaction(SIGUSR1, &stop, NULL);
        OCMFdProbeInstall();
    });
}

// Waits, with a bound, for the command threads that are ending to finish their cleanup. `NO`
// when one is wedged: a thread cancelled inside its cleanup handler never decrements the
// counter again, and the next ios_fork would spin on it forever. The counter is reset then,
// so the shell stays usable (the same guard ShellShim.m keeps around its commands).
static BOOL OCMBashCleanupSettled(void) {
    int spins = 0;
    while (cleanup_counter > 0 && spins < kOCMBashCleanupWaitSpins) {
        usleep(kOCMBashPollInterval);
        spins++;
    }
    if (cleanup_counter <= 0) return YES;
    atomic_store(&cleanup_counter, 0);
    return NO;
}

// Makes the process directory one that exists before a session is created: ios_system's
// initSessionParameters copies -currentDirectoryPath into the new session with strcpy, and
// that is nil when the process stands in a directory that was deleted (the directory of a
// job whose folder went away since) -- a crash. The job's own directory is used when it is
// there, so nothing moves for the command; otherwise the app's documents, the workspace.
static void OCMBashEnterExistingDirectory(NSString *directory) {
    NSFileManager *manager = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    NSString *target = nil;
    if (directory.length > 0 && [manager fileExistsAtPath:directory isDirectory:&isDirectory] && isDirectory) {
        target = directory;
    } else {
        target = [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject] copy];
    }
    if (target.length > 0) {
        [manager changeCurrentDirectoryPath:target];
    }
}

// MARK: - Command line serialization

static BOOL OCMBashContains(NSString *text, unichar character) {
    for (NSUInteger index = 0; index < text.length; index++) {
        if ([text characterAtIndex:index] == character) return YES;
    }
    return NO;
}

// ios_system's parser: quotes are recognized only at the start of an argument; a double
// quoted word may not contain '"', a single quoted one may not contain '\'', and a
// record-separator wrapped word (0x1e) may not contain 0x1e. Quoted words are not expanded
// ($, ~, globs) and are skipped by the redirection scan. Wrapping arguments that way makes
// the parser hand the command exactly the argv the shell produced.
static NSString *OCMBashRecordWrap(NSString *argument) {
    unichar separator = 0x1e;
    return [NSString stringWithFormat:@"%C%@%C", separator, argument, separator];
}

static NSString *OCMBashQuoteArgument(NSString *argument, BOOL commandWord) {
    BOOL hasSingle = OCMBashContains(argument, '\'');
    BOOL hasDouble = OCMBashContains(argument, '"');
    BOOL hasRecord = OCMBashContains(argument, 0x1e);
    if (commandWord) {
        // The parser has a special case for a command line that starts with a double quote
        // (Vim), so the command word prefers single quotes and the record separator.
        if (!hasSingle) return [NSString stringWithFormat:@"'%@'", argument];
        if (!hasRecord) return OCMBashRecordWrap(argument);
        if (!hasDouble) return [NSString stringWithFormat:@"\"%@\"", argument];
    } else {
        if (!hasRecord) return OCMBashRecordWrap(argument);
        if (!hasSingle) return [NSString stringWithFormat:@"'%@'", argument];
        if (!hasDouble) return [NSString stringWithFormat:@"\"%@\"", argument];
    }
    // Contains both quote characters and the record separator: escape what the unquoted
    // path splits on. Expansion of $/~ still applies; such an argument is not expected.
    NSMutableString *escaped = [NSMutableString stringWithCapacity:argument.length + 8];
    for (NSUInteger index = 0; index < argument.length; index++) {
        unichar character = [argument characterAtIndex:index];
        if (character == ' ' || character == '\\' || character == '"' || character == '\'') {
            [escaped appendString:@"\\"];
        }
        [escaped appendFormat:@"%C", character];
    }
    return escaped;
}

static NSString *OCMBashCommandLine(NSArray<NSString *> *argv) {
    NSMutableString *line = [NSMutableString string];
    for (NSUInteger index = 0; index < argv.count; index++) {
        if (index > 0) [line appendString:@" "];
        [line appendString:OCMBashQuoteArgument(argv[index], index == 0)];
    }
    return line;
}

// MARK: - Crash diagnostics

// ios_system installs its own SIGSEGV/SIGBUS handler whenever a command thread starts;
// that handler ends the faulting thread with a single line ("segmentation fault"). The
// handler here runs first, prints the faulting thread's frames, then hands over to the
// handler that was installed before it, so nothing changes for the thread while the log
// says where the fault happened.
static struct sigaction gSavedCrashAction[2];
static BOOL gSavedCrashActionValid[2] = {NO, NO};

static void OCMBashCrashHandler(int signalNumber, siginfo_t *info, void *context) {
    (void)context;
    void *frames[64];
    int count = backtrace(frames, 64);
    dprintf(STDERR_FILENO, "[ocm-bash] signal %d at %p on thread %p, %d frames:\n",
            signalNumber, info != NULL ? info->si_addr : NULL, (void *)pthread_self(), count);
    backtrace_symbols_fd(frames, count, STDERR_FILENO);
    int slot = signalNumber == SIGSEGV ? 0 : 1;
    if (gSavedCrashActionValid[slot]) {
        struct sigaction saved = gSavedCrashAction[slot];
        if (!(saved.sa_flags & SA_SIGINFO) && saved.sa_handler != SIG_DFL
            && saved.sa_handler != SIG_IGN && (void *)saved.sa_handler != (void *)OCMBashCrashHandler) {
            saved.sa_handler(signalNumber);
            return;
        }
    }
    pthread_exit(NULL);
}

static void OCMBashArmCrashReporter(void) {
    int signals[2] = {SIGSEGV, SIGBUS};
    for (int slot = 0; slot < 2; slot++) {
        struct sigaction ours, previous;
        memset(&ours, 0, sizeof(ours));
        ours.sa_sigaction = OCMBashCrashHandler;
        sigemptyset(&ours.sa_mask);
        ours.sa_flags = SA_SIGINFO;
        if (sigaction(signals[slot], &ours, &previous) != 0) continue;
        BOOL oursWasInstalled = !(previous.sa_flags & SA_SIGINFO)
            && (void *)previous.sa_handler == (void *)OCMBashCrashHandler;
        if (!oursWasInstalled) {
            gSavedCrashAction[slot] = previous;
            gSavedCrashActionValid[slot] = YES;
        }
    }
}

// MARK: - fd watch (diagnostics)

typedef struct {
    FILE *input;
    int fds[3];
    _Atomic(int) *done;
} OCMBashWatch;

static void *OCMBashWatchMain(void *argument) {
    OCMBashWatch *watch = (OCMBashWatch *)argument;
    int lastFD[3] = {-2, -2, -2};
    int lastFileno = -2;
    int reported = 0;
    long samples = 0;
    for (int spins = 0; spins < 40000 && reported < 12; spins++) {
        if (atomic_load(watch->done)) break;
        samples++;
        int fdflags[3], fl[3], types[3];
        for (int i = 0; i < 3; i++) {
            fdflags[i] = fcntl(watch->fds[i], F_GETFD);
            fl[i] = fcntl(watch->fds[i], F_GETFL);
            struct stat st;
            types[i] = fstat(watch->fds[i], &st) == 0 ? (int)(st.st_mode & S_IFMT) : -1;
        }
        int fno = watch->input != NULL ? fileno(watch->input) : -2;
        BOOL changed = NO;
        for (int i = 0; i < 3; i++) {
            int key = fdflags[i] * 100000 + (fl[i] + 1) * 100 + (types[i] + 1);
            if (key != lastFD[i]) { changed = YES; lastFD[i] = key; }
        }
        if (fno != lastFileno) { changed = YES; lastFileno = fno; }
        if (changed) {
            NSLog(@"[fdwatch] sample %ld: fds %d/%d/%d F_GETFD %d %d %d F_GETFL %d %d %d type %d %d %d; fileno(stdin FILE*)=%d",
                  samples, watch->fds[0], watch->fds[1], watch->fds[2], fdflags[0], fdflags[1], fdflags[2],
                  fl[0], fl[1], fl[2], types[0], types[1], types[2], fno);
            reported++;
        }
        sched_yield();
    }
    NSLog(@"[fdwatch] done after %ld samples", samples);
    free(watch);
    return NULL;
}

static void OCMBashStartWatch(FILE *input, FILE *output, FILE *error, _Atomic(int) *done) {
    OCMBashWatch *watch = malloc(sizeof(OCMBashWatch));
    watch->input = input;
    watch->fds[0] = fileno(input);
    watch->fds[1] = fileno(output);
    watch->fds[2] = fileno(error);
    watch->done = done;
    pthread_t thread;
    if (pthread_create(&thread, NULL, OCMBashWatchMain, watch) == 0) pthread_detach(thread);
    else free(watch);
}

// MARK: - Streams and environment

static FILE *OCMBashStreamForDescriptor(int32_t descriptor, const char *mode, const char *fallbackMode) {
    if (descriptor >= 0) {
        int copy = fcntl(descriptor, F_DUPFD, 256);
        if (copy >= 0) {
            FILE *stream = fdopen(copy, mode);
            if (stream != NULL) return stream;
            close(copy);
        }
    }
    return fopen("/dev/null", fallbackMode);
}

static NSDictionary<NSString *, NSString *> *OCMBashParseEnvironment(NSArray<NSString *> *environment) {
    NSMutableDictionary<NSString *, NSString *> *wanted = [NSMutableDictionary dictionaryWithCapacity:environment.count];
    for (NSString *entry in environment) {
        NSRange equals = [entry rangeOfString:@"="];
        if (equals.location == NSNotFound || equals.location == 0) continue;
        wanted[[entry substringToIndex:equals.location]] = [entry substringFromIndex:equals.location + 1];
    }
    return wanted;
}

// Makes environment[pid] exactly `wanted`: the fork copied the caller's table, so only the
// difference is touched. When the table already matches (the common case for concurrent
// pipeline stages of one shell state) nothing is reallocated while other commands read it.
// The table is addressed by pid, never through the "current pid", which another command's
// cleanup may move at any time.
static void OCMBashApplyEnvironment(pid_t pid, NSDictionary<NSString *, NSString *> *wanted) {
    char **current = environmentVariables(pid);
    BOOL identical = YES;
    NSUInteger present = 0;
    NSMutableArray<NSString *> *names = nil;
    if (current != NULL) {
        names = [NSMutableArray array];
        for (int index = 0; current[index] != NULL; index++) {
            NSString *entry = [NSString stringWithUTF8String:current[index]];
            if (entry == nil) { identical = NO; continue; }
            NSRange equals = [entry rangeOfString:@"="];
            if (equals.location == NSNotFound || equals.location == 0) continue;
            NSString *name = [entry substringToIndex:equals.location];
            NSString *value = [entry substringFromIndex:equals.location + 1];
            [names addObject:name];
            present += 1;
            if (![wanted[name] isEqualToString:value]) identical = NO;
        }
    }
    if (identical && present == wanted.count) return;
    for (NSString *name in names) {
        if (wanted[name] == nil) ios_unsetenv_pid(name.UTF8String, pid);
    }
    for (NSString *name in wanted) {
        ios_setenv_pid(name.UTF8String, wanted[name].UTF8String, 1, pid);
    }
}

// MARK: - Process

typedef struct {
    pthread_t thread;
    _Atomic(int) *done;
} OCMBashJoinRequest;

static void *OCMBashJoinMain(void *argument) {
    OCMBashJoinRequest *request = (OCMBashJoinRequest *)argument;
    pthread_join(request->thread, NULL);
    atomic_store(request->done, 1);
    free(request);
    return NULL;
}

@implementation OCMBashSystemProcess {
    pid_t _processID;
    const void *_session;
    FILE *_input;
    FILE *_output;
    FILE *_error;
    NSLock *_lock;
    BOOL _ended;
    BOOL _finalized;
    BOOL _abandoned;
    int32_t _rawStatus;
    _Atomic(int) _stopSignal;
    _Atomic(int) _joined;
    _Atomic(int) _watchDone;
    pthread_t _owner;
    // Whether ios_system left the command's thread joinable: it keeps the first thread of a
    // session ("the last thread") to be joined later and detaches the others. Joining it
    // after the command ended gives its stack back; a thread that was abandoned is detached.
    BOOL _joinable;
    pthread_t _thread;
}

- (instancetype)initWithPid:(pid_t)pid
                    session:(const void *)session
                      input:(FILE *)input
                     output:(FILE *)output
                      error:(FILE *)error
                     thread:(pthread_t)thread
                   joinable:(BOOL)joinable {
    if ((self = [super init])) {
        _processID = pid;
        _session = session;
        _input = input;
        _output = output;
        _error = error;
        _lock = [[NSLock alloc] init];
        _owner = pthread_self();
        _thread = thread;
        _joinable = joinable;
        atomic_store(&_stopSignal, 0);
        atomic_store(&_joined, 0);
        atomic_store(&_watchDone, 0);
        OCMBashStartWatch(input, output, error, &_watchDone);
    }
    return self;
}

- (void)dealloc {
    // Streams not closed by -wait belong to a command that was abandoned (or never waited);
    // they are deliberately left in place for the still-running command.
    if (_finalized && !_abandoned) {
        if (_input != NULL) { fclose(_input); _input = NULL; }
        if (_output != NULL) { fclose(_output); _output = NULL; }
        if (_error != NULL) { fclose(_error); _error = NULL; }
    }
}

- (int32_t)identifier {
    return (int32_t)_processID;
}

- (BOOL)hasEnded {
    [_lock lock];
    BOOL ended = _ended;
    [_lock unlock];
    if (ended) return YES;
    return (intptr_t)ios_getThreadId(_processID) == 0;
}

- (BOOL)abandoned {
    [_lock lock];
    BOOL value = _abandoned;
    [_lock unlock];
    return value;
}

- (void)requestStop:(int)signalNumber {
    int current = atomic_load(&_stopSignal);
    if (current == SIGKILL) return;
    if (current == 0 || signalNumber == SIGKILL) {
        atomic_store(&_stopSignal, signalNumber);
    }
}

- (void)terminate {
    [self requestStop:SIGTERM];
}

- (void)kill {
    [self requestStop:SIGKILL];
}

// Waits for the thread `thread` of a command that is being stopped: one cancellation, then
// from kOCMBashKillEscalation on a SIGUSR1 every kOCMBashNudgeInterval (the EINTR ends a
// wait that has no cancellation point), and `YES` once the grace period ran out.
- (BOOL)stopThread:(pthread_t)thread since:(NSDate **)stopStarted nudgedAt:(NSDate **)nudgedAt {
    if (*stopStarted == nil) {
        *stopStarted = [NSDate date];
        if ((intptr_t)thread > 0) pthread_cancel(thread);
        return NO;
    }
    NSTimeInterval elapsed = -[*stopStarted timeIntervalSinceNow];
    if (elapsed > kOCMBashKillEscalation && (intptr_t)thread > 0) {
        if (*nudgedAt == nil || -[*nudgedAt timeIntervalSinceNow] >= kOCMBashNudgeInterval) {
            pthread_kill(thread, SIGUSR1);
            *nudgedAt = [NSDate date];
        }
    }
    return elapsed > kOCMBashKillGrace;
}

- (int32_t)wait {
    [_lock lock];
    if (_finalized) {
        int32_t cached = _rawStatus;
        [_lock unlock];
        return cached;
    }
    [_lock unlock];
    OCMBashArmCrashReporter();

    NSDate *startedAt = [NSDate date];
    NSDate *stopStarted = nil;
    NSDate *nudgedAt = nil;
    BOOL abandoned = NO;
    BOOL lost = NO;
    pthread_t thread = 0;
    int probeFD = _input != NULL ? fileno(_input) : -1;
    int probeSpins = 0;
    for (;;) {
        thread = ios_getThreadId(_processID);
        if (probeFD >= 0 && (probeSpins++ % 50) == 0) {
            int flags = fcntl(probeFD, F_GETFL);
            int fdflags = fcntl(probeFD, F_GETFD);
            NSLog(@"[fd] wait pid %d: stdin fd %d -> F_GETFL %d (%s) F_GETFD %d", _processID, probeFD, flags, flags < 0 ? strerror(errno) : "ok", fdflags);
        }
        if ((intptr_t)thread == 0) break;
        // A short command ends before ios_system returns, and its cleanup clears the
        // session's "last thread" before the spawner could read it: the thread is taken
        // from the pid while the command still runs.
        if (_joinable && _thread == 0 && (intptr_t)thread > 0) _thread = thread;
        if ((intptr_t)thread == -1 && _thread != 0 && -[startedAt timeIntervalSinceNow] > kOCMBashStartGrace) {
            // The command thread never registered in this pid: the cleanup of a command that
            // ended while the fork was in progress moved the "current pid" under it, and the
            // thread stored itself elsewhere. The thread itself is known, so it is waited
            // for directly and the pid is given back afterwards.
            lost = YES;
            break;
        }
        int stop = atomic_load(&_stopSignal);
        if (stop != 0 && [self stopThread:thread since:&stopStarted nudgedAt:&nudgedAt]) {
            abandoned = YES;
            break;
        }
        usleep(kOCMBashPollInterval);
    }

    if (lost) {
        // Join on a helper thread, so a stop can still reach the command while it runs.
        thread = _thread;
        OCMBashJoinRequest *request = malloc(sizeof(OCMBashJoinRequest));
        request->thread = thread;
        request->done = &_joined;
        pthread_t joiner;
        pthread_create(&joiner, NULL, OCMBashJoinMain, request);
        pthread_detach(joiner);
        for (;;) {
            if (atomic_load(&_joined)) break;
            int stop = atomic_load(&_stopSignal);
            if (stop != 0 && [self stopThread:thread since:&stopStarted nudgedAt:&nudgedAt]) {
                abandoned = YES;
                break;
            }
            usleep(kOCMBashPollInterval);
        }
        // The helper owns the join now; the thread is not ours to detach or join.
        _thread = 0;
        if (!abandoned) {
            // No fork is in progress under the spawn lock, so the pid can be released.
            [gBashSpawnLock lock];
            ios_releaseThreadId(_processID);
            [gBashSpawnLock unlock];
        }
    }

    atomic_store(&_watchDone, 1);
    usleep(2000);  // the watcher must be done with the FILE* before it is closed
    [_lock lock];
    if (abandoned) {
        _abandoned = YES;
        _ended = YES;
        _finalized = YES;
        _rawStatus = atomic_load(&_stopSignal);
        int32_t raw = _rawStatus;
        [_lock unlock];
        // The command may still write into its streams and read its session: leave both.
        // Its thread is detached so that its stack is reclaimed if it ever does end.
        if (_thread != 0) {
            pthread_detach(_thread);
            _thread = 0;
        }
        return raw;
    }
    [_lock unlock];

    if (_thread != 0) {
        // The command's cleanup has released its pid; joining waits for the last lines of
        // that cleanup and frees the thread's stack.
        pthread_join(_thread, NULL);
        _thread = 0;
    }

    BOOL owner = pthread_equal(_owner, pthread_self()) != 0;
    if (!owner) {
        // Not the spawning thread: its session (and its status) must be selected explicitly.
        [gBashSpawnLock lock];
        ios_switchSession(_session);
        [gBashSpawnLock unlock];
    }
    int status = ios_getCommandStatus();
    int stop = atomic_load(&_stopSignal);
    int32_t raw = stop != 0 ? stop : (((int32_t)status & 0xFF) << 8);

    [_lock lock];
    _rawStatus = raw;
    _ended = YES;
    _finalized = YES;
    [_lock unlock];

    // The command's cleanup has finished; its streams and session are ours to release.
    NSLog(@"[fd] wait pid %d: closing %d %d %d", _processID, _input ? fileno(_input) : -1, _output ? fileno(_output) : -1, _error ? fileno(_error) : -1);
    if (_input != NULL) { fclose(_input); _input = NULL; }
    if (_output != NULL) { fclose(_output); _output = NULL; }
    if (_error != NULL) { fclose(_error); _error = NULL; }
    [gBashSpawnLock lock];
    ios_closeSession(_session);
    [gBashSpawnLock unlock];
    return raw;
}

@end

// MARK: - Spawn

OCMBashSystemProcess *OCMBashSpawn(NSArray<NSString *> *argv,
                                   NSArray<NSString *> *environment,
                                   NSString *directory,
                                   int32_t standardInput,
                                   int32_t standardOutput,
                                   int32_t standardError) {
    if (argv.count == 0 || argv[0].length == 0) return nil;
    OCMBashSetup();
    NSLog(@"[fd] spawn %@: request fds %d %d %d", argv[0], standardInput, standardOutput, standardError);
    OCMBashArmCrashReporter();
    NSString *commandLine = OCMBashCommandLine(argv);
    NSDictionary<NSString *, NSString *> *wanted = OCMBashParseEnvironment(environment);
    FILE *input = OCMBashStreamForDescriptor(standardInput, "rb", "rb");
    FILE *output = OCMBashStreamForDescriptor(standardOutput, "wb", "wb");
    FILE *error = OCMBashStreamForDescriptor(standardError, "wb", "wb");
    NSLog(@"[fd] spawn %@: dup fds %d %d %d", argv[0], input ? fileno(input) : -1, output ? fileno(output) : -1, error ? fileno(error) : -1);
    if (input == NULL || output == NULL || error == NULL) {
        if (input != NULL) fclose(input);
        if (output != NULL) fclose(output);
        if (error != NULL) fclose(error);
        return nil;
    }

    // A command that was given up on may still be inside its cleanup; ios_fork would spin on
    // the cleanup counter without a bound.
    (void)OCMBashCleanupSettled();
    [gBashSpawnLock lock];
    uint32_t slot = atomic_fetch_add(&gBashSessionCounter, 2u);
    const void *session = (const void *)(uintptr_t)slot;
    OCMBashEnterExistingDirectory(directory);
    ios_switchSession(session);
    ios_IsMainThread(false);
    pid_t pid = 0;
    for (int attempt = 0; attempt < kOCMBashForkAttempts; attempt++) {
        pid = ios_fork();
        if (pid > 0 && ios_currentPid() == pid && (intptr_t)ios_getThreadId(pid) == -1) break;
        // The cleanup of a command that ended while this fork was in progress moved the
        // "current pid" under it (ios_system keeps one global and the cleanup writes it
        // without a lock), and the fork reserved a slot it does not own. That slot is
        // unusable: give the lock the fork left held back, and try again.
        ios_storeThreadId(0);
        pid = 0;
        usleep(1000);
    }
    if (pid <= 0) {
        ios_closeSession(session);
        [gBashSpawnLock unlock];
        fclose(input);
        fclose(output);
        fclose(error);
        return nil;
    }
    if (directory.length > 0) {
        ios_setDirectoryURL([NSURL fileURLWithPath:directory isDirectory:YES]);
    }
    OCMBashApplyEnvironment(pid, wanted);
    // The command's streams are its own thread-local ones; the session keeps the process
    // stdio as its streams on purpose. ios_isatty(fd) answers "terminal" exactly when a
    // command stream is the session's stream (fileno(thread_stdout) == fileno(session->stdout)):
    // with the command streams installed in the session, `ls` printed in columns and
    // gzip/bzip2 refused to read or write a "terminal". The shell is never interactive, so
    // every command's stream must differ from the session's.
    thread_stdin = input;
    thread_stdout = output;
    thread_stderr = error;
    // ios_system starts a non-main command on a thread and keeps it joinable when the
    // session had no thread yet (it is "the last thread", cleared by the command's cleanup).
    // Reading it right here, on the thread that has this session selected, names our thread;
    // a session that already had one gets a detached thread, which must not be joined.
    pthread_t previousLast = ios_getLastThreadId();
    int result = ios_system(commandLine.UTF8String ?: "");
    pthread_t last = ios_getLastThreadId();
    BOOL joinable = (intptr_t)previousLast == 0;
    pthread_t thread = (joinable && last != previousLast && (intptr_t)last > 0) ? last : 0;
    // Only this thread's thread-local pointers are cleared; the session keeps its streams.
    thread_stdin = NULL;
    thread_stdout = NULL;
    thread_stderr = NULL;
    [gBashSpawnLock unlock];

    if (result < 0) {
        // ios_system did not start a thread and left the pid reserved: release it.
        [gBashSpawnLock lock];
        ios_storeThreadId(0);
        ios_closeSession(session);
        [gBashSpawnLock unlock];
        fclose(input);
        fclose(output);
        fclose(error);
        return nil;
    }
    return [[OCMBashSystemProcess alloc] initWithPid:pid
                                              session:session
                                                input:input
                                               output:output
                                                error:error
                                               thread:thread
                                             joinable:joinable];
}
