#import "GitShim.h"
#import "AppLogShim.h"
#import <git2.h>
#import <Security/Security.h>
#include <stdlib.h>
#include <string.h>

static int gExit = 0;
static dispatch_once_t gOnce;
static NSString *gInitError = nil;
// Set by OCMGitCancel(); libgit2 callbacks read it and abort the command.
static volatile int gCancel = 0;

// The `git -c key=value` pairs of the command being run, as git keeps its own `-c` overrides
// for one process: they last until the next command, and a repeated key keeps the last
// value. A key given without `=` is a boolean "true" to git: it is kept as NSNull so that
// reading it as a string can answer git's "missing value" error. Created on first use,
// since a literal is not a constant initializer for every compiler.
static NSMutableDictionary<NSString *, id> *gConfigOverrides = nil;

static void ensureGit(void) {
    dispatch_once(&gOnce, ^{
        if (git_libgit2_init() < 0) gInitError = @"libgit2 failed to initialize";
    });
}

void OCMGitCancel(void) {
    gCancel = 1;
}

static NSString *lastGitError(void) {
    const git_error *e = git_error_last();
    if (e && e->message) return [NSString stringWithUTF8String:e->message];
    return @"unknown libgit2 error";
}

static void fail(NSMutableString *out, NSString *message) {
    gExit = 1;
    [out appendFormat:@"fatal: %@\n", message];
}

// The same line with git's own exit status (128), for the errors that repeat one of its
// `die`s word for word. The rest of the shim exits 1.
static void failWithStatus(NSMutableString *out, NSString *message, int status) {
    fail(out, message);
    gExit = status;
}

// git prints `error: ...` and exits 1 for argument problems.
static void errorLine(NSMutableString *out, NSString *message) {
    gExit = 1;
    [out appendFormat:@"error: %@\n", message];
}

static void unsupported(NSMutableString *out, NSString *arg) {
    errorLine(out, [NSString stringWithFormat:@"unsupported argument: %@", arg]);
}

static BOOL isDigits(NSString *s) {
    return s.length > 0 &&
        [s rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound;
}

// The canonical spelling of a configuration key: git folds the case of the section and
// of the variable, and keeps the case of a subsection in between ("remote.Origin.url").
static NSString *canonicalConfigKey(NSString *key) {
    NSArray<NSString *> *parts = [key componentsSeparatedByString:@"."];
    NSMutableArray<NSString *> *fixed = [parts mutableCopy];
    fixed[0] = [parts.firstObject lowercaseString];
    fixed[fixed.count - 1] = [parts.lastObject lowercaseString];
    return [fixed componentsJoinedByString:@"."];
}

// The `git -c key=value` pair of this command for `key`: 1 and the value as a C string that
// lives until the command is over, 0 when the key was not given, -1 when it was given
// without `=`. The key may be spelled in any case.
static int configOverrideString(NSString *key, const char **value) {
    *value = NULL;
    if (!gConfigOverrides) return 0;
    id given = gConfigOverrides[canonicalConfigKey(key)];
    if (!given) return 0;
    if (![given isKindOfClass:[NSString class]]) return -1;
    *value = [(NSString *)given UTF8String];
    return 1;
}

static NSArray<NSString *> *splitArgs(NSString *input) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableString *cur = [NSMutableString string];
    BOOL inSingle = NO, inDouble = NO, has = NO;
    for (NSUInteger i = 0; i < input.length; i++) {
        unichar c = [input characterAtIndex:i];
        if (c == '\\' && !inSingle && i + 1 < input.length) {
            [cur appendFormat:@"%C", [input characterAtIndex:++i]];
            has = YES;
            continue;
        }
        if (c == '\'' && !inDouble) { inSingle = !inSingle; has = YES; continue; }
        if (c == '"' && !inSingle) { inDouble = !inDouble; has = YES; continue; }
        if ((c == ' ' || c == '\t' || c == '\n') && !inSingle && !inDouble) {
            if (has) { [out addObject:[cur copy]]; [cur setString:@""]; has = NO; }
            continue;
        }
        [cur appendFormat:@"%C", c];
        has = YES;
    }
    if (has) [out addObject:[cur copy]];
    return out;
}

// The repository that contains `cwd`. From a subfolder the search goes upward like git's
// own, until the filesystem changes; NULL when there is none.
// git2/repository.h: GIT_EXTERN(int) git_repository_discover(git_buf *out, const char *start_path, int across_fs, const char *ceiling_dirs); GIT_EXTERN(int) git_repository_open(git_repository **out, const char *path);
static git_repository *openRepo(NSString *cwd) {
    git_buf found;
    memset(&found, 0, sizeof(found));
    git_repository *repo = NULL;
    // `found` is the git directory itself (the `.git` folder, or a bare repository's root).
    if (git_repository_discover(&found, cwd.fileSystemRepresentation, 0, NULL) == 0 && found.ptr) {
        git_repository_open(&repo, found.ptr);
    }
    git_buf_dispose(&found);
    return repo;
}

static char statusChar(unsigned int s, BOOL indexSide) {
    if (indexSide) {
        if (s & GIT_STATUS_INDEX_NEW) return 'A';
        if (s & GIT_STATUS_INDEX_MODIFIED) return 'M';
        if (s & GIT_STATUS_INDEX_DELETED) return 'D';
        if (s & GIT_STATUS_INDEX_RENAMED) return 'R';
        if (s & GIT_STATUS_INDEX_TYPECHANGE) return 'T';
    } else {
        if (s & GIT_STATUS_WT_NEW) return '?';
        if (s & GIT_STATUS_WT_MODIFIED) return 'M';
        if (s & GIT_STATUS_WT_DELETED) return 'D';
        if (s & GIT_STATUS_WT_RENAMED) return 'R';
        if (s & GIT_STATUS_WT_TYPECHANGE) return 'T';
    }
    return ' ';
}

static NSString *oidString(const git_oid *oid) {
    char buf[GIT_OID_HEXSZ + 1];
    git_oid_tostr(buf, sizeof(buf), oid);
    return [NSString stringWithUTF8String:buf];
}

static NSString *shortOID(const git_oid *oid) {
    return [oidString(oid) substringToIndex:7];
}

// iOS exposes the same container as /var/... and /private/var/...; make them equal.
static NSString *normalizedPath(NSString *path) {
    NSString *p = [NSURL fileURLWithPath:path].standardizedURL.path;
    if ([p hasPrefix:@"/private/"]) p = [p substringFromIndex:9];
    return p;
}

// Translates a path typed relative to `cwd` into a pathspec relative to the
// repository workdir, which is what libgit2 expects. nil when outside the repo.
static NSString *repoRelative(git_repository *repo, NSString *cwd, NSString *path) {
    const char *wd = git_repository_workdir(repo);
    NSString *wdString = wd ? [NSString stringWithUTF8String:wd] : nil;
    if (!wdString) return nil;
    NSString *abs = path.isAbsolutePath ? path : [cwd stringByAppendingPathComponent:path];
    NSString *root = normalizedPath(wdString);
    NSString *target = normalizedPath(abs);
    if ([target isEqualToString:root]) return @".";
    if ([target hasPrefix:[root stringByAppendingString:@"/"]]) {
        return [target substringFromIndex:root.length + 1];
    }
    return nil;
}

// The working directory's path the way the user sees it (`/var/...`, not `/private/var/...`),
// without the trailing slash libgit2 adds. Empty for a bare repository.
static NSString *repoRoot(git_repository *repo) {
    const char *wd = git_repository_workdir(repo);
    return wd ? normalizedPath([NSString stringWithUTF8String:wd]) : @"";
}

// The current directory inside the repository as a path prefix with a trailing slash
// ("sub/dir/"). Empty at the root, and when the directory is not inside the work tree.
static NSString *cwdPrefix(git_repository *repo, NSString *cwd) {
    NSString *rel = repoRelative(repo, cwd, @".");
    if (!rel || [rel isEqualToString:@"."]) return @"";
    return [rel stringByAppendingString:@"/"];
}

// A repository-relative path the way `git status` prints it: relative to the current
// directory (status.relativePaths, on by default), so "sub/a.txt" seen from "sub/" is
// "a.txt" and "b.txt" is "../b.txt"; each directory of the prefix that is not a parent of
// the path costs one "..".
static NSString *pathRelativeToCwd(NSString *path, NSString *prefix) {
    if (prefix.length == 0 || path.length == 0) return path;
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    NSArray<NSString *> *dirs = [prefix componentsSeparatedByString:@"/"];  // ends with ""
    NSUInteger common = 0;
    // The last part of each is a file name and the empty tail of the prefix: never matched.
    while (common + 1 < parts.count && common + 1 < dirs.count &&
           [parts[common] isEqualToString:dirs[common]]) {
        common++;
    }
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = common + 1; i < dirs.count; i++) [result appendString:@"../"];
    [result appendString:[[parts subarrayWithRange:NSMakeRange(common, parts.count - common)]
                      componentsJoinedByString:@"/"]];
    return result;
}

// Fills a pathspec array from workdir-relative strings; the caller calls freePathspec.
static BOOL makePathspec(git_strarray *sa, NSArray<NSString *> *specs) {
    memset(sa, 0, sizeof(*sa));
    if (specs.count == 0) return YES;
    sa->strings = calloc(specs.count, sizeof(char *));
    if (!sa->strings) return NO;
    for (NSString *s in specs) {
        char *copy = strdup(s.UTF8String);
        if (!copy) return NO;
        sa->strings[sa->count++] = copy;
    }
    return YES;
}

static void freePathspec(git_strarray *sa) {
    for (size_t i = 0; i < sa->count; i++) free(sa->strings[i]);
    free(sa->strings);
    memset(sa, 0, sizeof(*sa));
}

static int countMatch(const char *path, const char *matched_pathspec, void *payload) {
    (void)path;
    (void)matched_pathspec;
    if (gCancel) return GIT_EUSER;
    if (payload) (*(NSUInteger *)payload)++;
    return 0;
}

// Resolves a revision (branch, tag, HEAD~1, oid) to a commit. 0 on success.
static int lookupCommit(git_commit **out, git_repository *repo, NSString *rev) {
    git_object *obj = NULL, *peeled = NULL;
    if (git_revparse_single(&obj, repo, rev.UTF8String) != 0) return -1;
    int rc = git_object_peel(&peeled, obj, GIT_OBJECT_COMMIT);
    git_object_free(obj);
    if (rc != 0) return rc;
    *out = (git_commit *)peeled;
    return 0;
}

static int treeOfRev(git_tree **out, git_repository *repo, NSString *rev) {
    git_commit *commit = NULL;
    if (lookupCommit(&commit, repo, rev) != 0) return -1;
    int rc = git_commit_tree(out, commit);
    git_commit_free(commit);
    return rc;
}

static BOOL headUnborn(git_repository *repo) {
    return git_repository_head_unborn(repo) == 1;
}

// "main" on a branch, "HEAD detached at abc1234" on a detached HEAD.
static NSString *headDescription(git_repository *repo) {
    git_reference *head = NULL;
    const char *name = NULL;
    if (git_repository_head(&head, repo) == 0 && head) {
        if (git_branch_name(&name, head) == 0 && name) {
            NSString *result = [NSString stringWithUTF8String:name];
            git_reference_free(head);
            return result;
        }
        const git_oid *oid = git_reference_target(head);
        NSString *result = oid ? [NSString stringWithFormat:@"HEAD detached at %@", shortOID(oid)] : @"HEAD";
        git_reference_free(head);
        return result;
    }
    // Unborn HEAD: read the branch name from HEAD itself.
    if (git_reference_lookup(&head, repo, "HEAD") == 0 && head) {
        const char *target = git_reference_symbolic_target(head);
        NSString *result = target ? [NSString stringWithUTF8String:target] : @"HEAD";
        git_reference_free(head);
        if ([result hasPrefix:@"refs/heads/"]) result = [result substringFromIndex:11];
        return result;
    }
    return @"HEAD";
}

// Hides credentials embedded in a URL (https://user:token@host/...) before printing.
static NSString *maskedURL(NSString *url) {
    NSRange scheme = [url rangeOfString:@"://"];
    if (scheme.location == NSNotFound) return url;
    NSRange rest = NSMakeRange(NSMaxRange(scheme), url.length - NSMaxRange(scheme));
    NSRange at = [url rangeOfString:@"@" options:0 range:rest];
    NSRange slash = [url rangeOfString:@"/" options:0 range:rest];
    if (at.location == NSNotFound || (slash.location != NSNotFound && slash.location < at.location)) return url;
    return [NSString stringWithFormat:@"%@***%@",
            [url substringToIndex:NSMaxRange(scheme)],
            [url substringFromIndex:at.location]];
}

static int diffLineCallback(const git_diff_delta *delta,
                            const git_diff_hunk *hunk,
                            const git_diff_line *line,
                            void *payload) {
    (void)delta;
    (void)hunk;
    NSMutableString *out = (__bridge NSMutableString *)payload;
    if (out.length > 1000000) {
        [out appendString:@"\n…[diff truncated]\n"];
        return GIT_EUSER;
    }
    // The text of a context, added or deleted line comes without the marker that tells
    // them apart: git starts every such line with it, and libgit2 leaves that to the
    // printer (its own git_diff_print_callback__to_buf does the same).
    if (line->origin == GIT_DIFF_LINE_ADDITION || line->origin == GIT_DIFF_LINE_DELETION ||
        line->origin == GIT_DIFF_LINE_CONTEXT) {
        [out appendFormat:@"%c", line->origin];
    }
    if (line->content_len > 0) {
        NSString *s = [[NSString alloc] initWithBytes:line->content length:line->content_len encoding:NSUTF8StringEncoding];
        if (!s) s = [[NSString alloc] initWithBytes:line->content length:line->content_len encoding:NSISOLatin1StringEncoding];
        if (s) [out appendString:s];
    }
    return 0;
}

static int checkoutNotify(git_checkout_notify_t why,
                          const char *path,
                          const git_diff_file *baseline,
                          const git_diff_file *target,
                          const git_diff_file *workdir,
                          void *payload) {
    (void)baseline;
    (void)target;
    (void)workdir;
    if (why != GIT_CHECKOUT_NOTIFY_CONFLICT) return 0;
    NSMutableString *out = (__bridge NSMutableString *)payload;
    [out appendFormat:@"error: Your local changes to '%s' would be overwritten by checkout. Please commit your changes or stash them before you switch branches.\n",
     path ? path : ""];
    return 0;
}

// Prints one line per finished clone stage ("Counting objects: 100% ... done.")
// and aborts the transfer when OCMGitCancel() was called.
static int cloneProgress(const char *str, int len, void *payload) {
    if (gCancel) return GIT_EUSER;
    if (!str || len <= 0) return 0;
    NSMutableString *out = (__bridge NSMutableString *)payload;
    NSString *text = [[NSString alloc] initWithBytes:str length:(NSUInteger)len encoding:NSUTF8StringEncoding];
    NSString *flattened = [text stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    for (NSString *part in [flattened componentsSeparatedByString:@"\n"]) {
        if ([part containsString:@"done."]) [out appendFormat:@"%@\n", part];
    }
    return 0;
}

// Appends the `--stat` of a diff in git's format: one line per file (` a.txt | 3 +++`)
// and then the summary (` 1 file changed, 3 insertions(+)`), laid out for `width` columns
// (80 is git's default). Nothing for an empty diff: git prints nothing there, where
// libgit2 would say " 0 files changed, 0 insertions(+), 0 deletions(-)".
// git2/diff.h: GIT_EXTERN(int) git_diff_get_stats(git_diff_stats **out, git_diff *diff); GIT_EXTERN(size_t) git_diff_stats_files_changed(const git_diff_stats *stats); GIT_EXTERN(int) git_diff_stats_to_buf(git_buf *out, const git_diff_stats *stats, git_diff_stats_format_t format, size_t width); GIT_EXTERN(void) git_diff_stats_free(git_diff_stats *stats);
static void printStat(git_diff *diff, NSUInteger width, NSMutableString *out) {
    git_diff_stats *stats = NULL;
    git_buf text;
    memset(&text, 0, sizeof(text));
    if (git_diff_get_stats(&stats, diff) == 0 && stats) {
        if (git_diff_stats_files_changed(stats) > 0 &&
            git_diff_stats_to_buf(&text, stats, GIT_DIFF_STATS_FULL, (size_t)width) == 0 && text.ptr) {
            [out appendFormat:@"%s", text.ptr];
        }
        git_diff_stats_free(stats);
    }
    git_buf_dispose(&text);
}

// Parses `--stat=<n>` into the width of the diffstat. NO for anything else after the `=`.
static BOOL parseStatWidth(NSString *arg, NSUInteger *width) {
    NSString *digits = [arg substringFromIndex:7];
    if (!isDigits(digits)) return NO;
    *width = (NSUInteger)[digits integerValue];
    return YES;
}

// Appends what `log -p` and `log --stat` print for a commit, in git's order: the diffstat
// (laid out for `statWidth` columns), then the patch. Both compare the commit's tree with
// the first parent's (an empty tree for a root commit).
static void printCommitDiff(git_repository *repo, git_commit *commit, BOOL patch, BOOL stat,
                             NSUInteger statWidth, NSMutableString *out) {
    git_tree *newTree = NULL, *oldTree = NULL;
    git_commit *parent = NULL;
    git_diff *diff = NULL;
    if (git_commit_tree(&newTree, commit) != 0) return;
    if (git_commit_parentcount(commit) > 0 && git_commit_parent(&parent, commit, 0) == 0) {
        git_commit_tree(&oldTree, parent);
    }
    if (git_diff_tree_to_tree(&diff, repo, oldTree, newTree, NULL) == 0 && diff) {
        if (stat) printStat(diff, statWidth, out);
        if (patch) git_diff_print(diff, GIT_DIFF_FORMAT_PATCH, diffLineCallback, (__bridge void *)out);
        git_diff_free(diff);
    }
    if (oldTree) git_tree_free(oldTree);
    if (parent) git_commit_free(parent);
    git_tree_free(newTree);
}

// MARK: - network (fetch / pull / push)

// The git token that Settings stores through `ServerConfig.gitToken` (Swift). That class is not
// visible to Objective-C, so the item is read here with the service and account of `Keychain`
// in ServerConfig.swift — keep the two in sync.
static NSString *const kTokenKeychainService = @"app.opencodemob.ios";
static NSString *const kTokenKeychainAccount = @"ocm.git.token";

// Username sent with the token. GitHub documents `x-access-token` for installation tokens and
// accepts it for personal ones; GitLab and Gitea ignore the username when the password is a
// token (there the token itself would do as the username too). One value for all three.
static NSString *const kTokenUsername = @"x-access-token";

// The stored token, trimmed; nil when there is none. It is never printed or logged.
static NSString *storedToken(void) {
    NSDictionary *query = @{
        (__bridge NSString *)kSecClass: (__bridge NSString *)kSecClassGenericPassword,
        (__bridge NSString *)kSecAttrService: kTokenKeychainService,
        (__bridge NSString *)kSecAttrAccount: kTokenKeychainAccount,
        (__bridge NSString *)kSecReturnData: @YES,
        (__bridge NSString *)kSecMatchLimit: (__bridge NSString *)kSecMatchLimitOne,
    };
    CFTypeRef item = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &item) != errSecSuccess || !item) return nil;
    NSString *token = [[NSString alloc] initWithData:CFBridgingRelease(item) encoding:NSUTF8StringEncoding];
    token = [token stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return token.length ? token : nil;
}

// Everything the network callbacks of one fetch / pull / push need. libgit2 hands a single
// `payload` pointer to every callback, so they all receive this object; it dies with the command.
@interface OCMGitTransferContext : NSObject
@property (nonatomic, strong) NSMutableString *out;
// The Keychain token for this command. Never logged.
@property (nonatomic, copy) NSString *token;
// How many times the server asked for credentials: a second ask means the token was rejected.
@property (nonatomic) NSUInteger credentialCalls;
// What a fetch changed, printed after "From <url>" once the fetch is over.
@property (nonatomic, strong) NSMutableString *refLines;
// Outcome of a push: whether libgit2 found anything to send (and the server's tip then),
// how many refs the remote took, and why it refused the others.
@property (nonatomic) BOOL negotiated;
@property (nonatomic, assign) git_oid remoteBefore;
@property (nonatomic) NSUInteger pushedRefs;
@property (nonatomic) NSUInteger rejectedRefs;
@property (nonatomic, copy) NSString *rejectReason;
// Checkout notifications of a pull: uncommitted files the merge would overwrite.
@property (nonatomic, strong) NSMutableArray<NSString *> *conflicts;
@property (nonatomic) BOOL cancelOnConflict;
@end

@implementation OCMGitTransferContext
- (instancetype)init {
    if ((self = [super init])) {
        _out = [NSMutableString string];
        _refLines = [NSMutableString string];
        _conflicts = [NSMutableArray array];
    }
    return self;
}
@end

// Sideband text from the server goes through the clone reporter ("… done." lines only).
static int transferSideband(const char *str, int len, void *payload) {
    OCMGitTransferContext *transfer = (__bridge OCMGitTransferContext *)payload;
    return cloneProgress(str, len, (__bridge void *)(transfer.out));
}

// Called many times during a transfer; the totals are read afterwards, so only a cancel matters.
static int transferProgress(const git_indexer_progress *stats, void *payload) {
    (void)stats;
    (void)payload;
    return gCancel ? GIT_EUSER : 0;
}

static int pushTransferProgress(unsigned int current, unsigned int total, size_t bytes, void *payload) {
    (void)current;
    (void)total;
    (void)bytes;
    (void)payload;
    return gCancel ? GIT_EUSER : 0;
}

// Called with every ref of the push, an up-to-date one included: each update carries the
// tip the server announced before it, and equal tips mean there is nothing to send.
// git2/remote.h: typedef struct git_push_update { char *src_refname; git_oid src; char *dst_refname; git_oid dst; } git_push_update;
static int pushNegotiation(const git_push_update **updates, size_t len, void *payload) {
    if (gCancel) return GIT_EUSER;
    OCMGitTransferContext *transfer = (__bridge OCMGitTransferContext *)payload;
    if (len > 0 && updates && updates[0]) {
        transfer.negotiated = YES;
        transfer.remoteBefore = updates[0]->src;
    }
    return 0;
}

// git2/credential.h: GIT_EXTERN(int) git_credential_userpass_plaintext_new(git_credential **out, const char *username, const char *password);
// and typedef int GIT_CALLBACK(git_credential_acquire_cb)(git_credential **out, const char *url, const char *username_from_url, unsigned int allowed_types, void *payload);
// libgit2 calls this for every authentication challenge. The token is handed out once: a second
// challenge means the server rejected it, and answering again would loop.
static int acquireCredential(git_credential **out, const char *url, const char *username_from_url,
                             unsigned int allowed_types, void *payload) {
    (void)url;
    (void)username_from_url;
    OCMGitTransferContext *transfer = (__bridge OCMGitTransferContext *)payload;
    *out = NULL;
    // GIT_CREDENTIAL_USERPASS_PLAINTEXT is the 1.1.0 name (GIT_CRED_* does not exist in these headers).
    if (!(allowed_types & GIT_CREDENTIAL_USERPASS_PLAINTEXT)) return GIT_PASSTHROUGH;
    if (transfer.token.length == 0) return GIT_PASSTHROUGH;
    if (transfer.credentialCalls++ > 0) return GIT_EAUTH;
    return git_credential_userpass_plaintext_new(out, kTokenUsername.UTF8String, transfer.token.UTF8String);
}

// "refs/remotes/origin/main" -> "origin/main", "refs/heads/main" and "refs/tags/v1" -> "main", "v1".
static NSString *shortRefName(NSString *refname) {
    for (NSString *prefix in @[@"refs/heads/", @"refs/remotes/", @"refs/tags/"]) {
        if ([refname hasPrefix:prefix]) return [refname substringFromIndex:prefix.length];
    }
    return refname;
}

// The same ref as the remote names it: "refs/remotes/origin/main" -> "main".
static NSString *remoteSideName(NSString *refname) {
    NSString *shortName = shortRefName(refname);
    NSRange slash = [shortName rangeOfString:@"/"];
    if ([refname hasPrefix:@"refs/remotes/"] && slash.location != NSNotFound) {
        return [shortName substringFromIndex:NSMaxRange(slash)];
    }
    return shortName;
}

// git pads the columns of its fetch report; this pads one field to a fixed width.
static NSString *padded(NSString *name, NSUInteger width) {
    return name.length >= width ? name : [name stringByPaddingToLength:width withString:@" " startingAtIndex:0];
}

// "512 B", "3.4 KiB", "1.20 MiB" the way git prints sizes.
static NSString *byteSize(size_t bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%lu B", (unsigned long)bytes];
    double value = (double)bytes / 1024.0;
    if (value < 1024.0) return [NSString stringWithFormat:@"%.1f KiB", value];
    value /= 1024.0;
    if (value < 1024.0) return [NSString stringWithFormat:@"%.2f MiB", value];
    return [NSString stringWithFormat:@"%.2f GiB", value / 1024.0];
}

// git2/remote.h: int GIT_CALLBACK(update_tips)(const char *refname, const git_oid *a, const git_oid *b, void *data);
// What a fetch changed, in git's format (" * [new branch]      main -> origin/main"). Collected
// first and printed by fetchFromRemote once it knows anything moved at all.
static int fetchUpdateTips(const char *refname, const git_oid *oldOid, const git_oid *newOid, void *payload) {
    if (gCancel) return GIT_EUSER;
    OCMGitTransferContext *transfer = (__bridge OCMGitTransferContext *)payload;
    if (!refname) return 0;
    NSString *name = [NSString stringWithUTF8String:refname];
    NSString *shortName = shortRefName(name);
    NSString *remoteName = padded(remoteSideName(name), 11);
    BOOL deleted = (newOid == NULL || git_oid_is_zero(newOid));
    BOOL created = !deleted && (oldOid == NULL || git_oid_is_zero(oldOid));
    if (deleted) {
        [transfer.refLines appendFormat:@"%@%@ -> %@\n", padded(@" - [deleted]", 21), padded(@"(none)", 11), shortName];
    } else if (created) {
        NSString *kind = [name hasPrefix:@"refs/tags/"] ? @"tag" : @"branch";
        [transfer.refLines appendFormat:@"%@%@ -> %@\n", padded([NSString stringWithFormat:@" * [new %@]", kind], 21), remoteName, shortName];
    } else {
        [transfer.refLines appendFormat:@"   %@..%@  %@ -> %@\n", shortOID(oldOid), shortOID(newOid), remoteName, shortName];
    }
    return 0;
}

// git2/remote.h: typedef int GIT_CALLBACK(git_push_update_reference_cb)(const char *refname, const char *status, void *data);
// Outcome of one pushed ref: `status` carries the server's reason when it refused the update.
static int pushUpdateReference(const char *refname, const char *status, void *payload) {
    (void)refname;
    OCMGitTransferContext *transfer = (__bridge OCMGitTransferContext *)payload;
    if (status) {
        transfer.rejectedRefs++;
        transfer.rejectReason = [NSString stringWithUTF8String:status];
    } else {
        transfer.pushedRefs++;
    }
    return 0;
}

// git2/checkout.h: typedef int GIT_CALLBACK(git_checkout_notify_cb)(git_checkout_notify_t why, const char *path, const git_diff_file *baseline, const git_diff_file *target, const git_diff_file *workdir, void *payload);
// Notifications of a pull's checkout: conflicts are uncommitted changes the merge would
// overwrite. The dry run only collects them; the real checkout cancels on the first one.
static int mergeConflict(git_checkout_notify_t why, const char *path, const git_diff_file *baseline,
                         const git_diff_file *target, const git_diff_file *workdir, void *payload) {
    (void)baseline;
    (void)target;
    (void)workdir;
    if (why != GIT_CHECKOUT_NOTIFY_CONFLICT) return 0;
    OCMGitTransferContext *transfer = (__bridge OCMGitTransferContext *)payload;
    [transfer.conflicts addObject:[NSString stringWithUTF8String:path ?: ""]];
    return transfer.cancelOnConflict ? GIT_EUSER : 0;
}

// True when a libgit2 error means the remote refused our identity.
static BOOL authFailure(int rc, NSString *message) {
    if (rc == GIT_EAUTH) return YES;
    NSString *lower = message.lowercaseString;
    return [lower containsString:@"401"] || [lower containsString:@"403"] ||
           [lower containsString:@"auth"] || [lower containsString:@"credential"] ||
           [lower containsString:@"permission denied"];
}

// Explains a failed transfer in libgit2's or git's words. `verb` names the command for the
// token hints; `url` is already masked.
static void transferFailed(NSString *verb, int rc, OCMGitTransferContext *transfer, NSString *url) {
    NSMutableString *out = transfer.out;
    if (gCancel || rc == GIT_EUSER) {
        errorLine(out, [NSString stringWithFormat:@"%@ cancelled", verb]);
        return;
    }
    if (transfer.credentialCalls > 1) {
        // The callback stopped after one answer, so a second challenge is the server's verdict.
        fail(out, [NSString stringWithFormat:@"Authentication failed for '%@'", url]);
        [out appendString:@"hint: the token stored in Настройки → Git was rejected; check that it is valid and may access this repository\n"];
        return;
    }
    NSString *message = lastGitError();
    BOOL auth = authFailure(rc, message);
    if (auth && transfer.token.length == 0) {
        fail(out, [NSString stringWithFormat:@"%@ needs a token: add one in Настройки → Git", verb]);
        return;
    }
    fail(out, message);
    if (auth) {
        [out appendString:@"hint: the token stored in Настройки → Git did not grant access; for GitHub it needs the classic `repo` scope or fine-grained Contents read and write\n"];
    } else if ([message.lowercaseString containsString:@"ssh"] || [message.lowercaseString containsString:@"url protocol"]) {
        [out appendString:@"hint: SSH remotes are not supported on iOS; use an HTTPS URL\n"];
    }
}

// The callback table every network command shares: progress into `transfer.out`, the token for
// authentication, and cancellation through gCancel.
static void setupCallbacks(git_remote_callbacks *callbacks, OCMGitTransferContext *transfer) {
    callbacks->sideband_progress = transferSideband;
    callbacks->credentials = acquireCredential;
    callbacks->transfer_progress = transferProgress;
    callbacks->update_tips = fetchUpdateTips;
    callbacks->push_transfer_progress = pushTransferProgress;
    callbacks->push_update_reference = pushUpdateReference;
    callbacks->push_negotiation = pushNegotiation;
    callbacks->payload = (__bridge void *)transfer;
}

// A configured remote by name, or NULL with git's complaint already printed.
// git2/remote.h: GIT_EXTERN(int) git_remote_lookup(git_remote **out, git_repository *repo, const char *name);
static git_remote *lookupRemote(git_repository *repo, NSString *name, NSMutableString *out) {
    git_remote *remote = NULL;
    if (git_remote_lookup(&remote, repo, name.UTF8String) == 0 && remote) return remote;
    fail(out, [NSString stringWithFormat:@"'%@' does not appear to be a git repository", name]);
    git_strarray names;
    memset(&names, 0, sizeof(names));
    if (git_remote_list(&names, repo) == 0) {
        if (names.count == 0) {
            [out appendString:@"hint: no remote is configured; add one with git remote add origin <url>\n"];
        } else {
            NSMutableArray<NSString *> *configured = [NSMutableArray array];
            for (size_t i = 0; i < names.count; i++) {
                [configured addObject:[NSString stringWithUTF8String:names.strings[i] ?: ""]];
            }
            [out appendFormat:@"hint: configured remotes: %@\n", [configured componentsJoinedByString:@", "]];
        }
        git_strarray_dispose(&names);
    }
    return NULL;
}

// git2/remote.h: GIT_EXTERN(size_t) git_remote_refspec_count(const git_remote *remote); GIT_EXTERN(const git_refspec *)git_remote_get_refspec(const git_remote *remote, size_t n);
// git2/refspec.h: GIT_EXTERN(const char *) git_refspec_dst(const git_refspec *refspec); GIT_EXTERN(int) git_refspec_force(const git_refspec *refspec);
// `git fetch origin main` refreshes origin/main in current git; libgit2 would only write
// FETCH_HEAD for that bare refspec. The configured refspec that maps the branch is added so the
// tracking branch moves too (the bare one stays: libgit2 resolves tags by name through it).
static NSArray<NSString *> *fetchSpecs(git_remote *remote, NSArray<NSString *> *given) {
    NSMutableArray<NSString *> *specs = [NSMutableArray array];
    size_t count = git_remote_refspec_count(remote);
    for (NSString *refspec in given) {
        [specs addObject:refspec];
        NSString *bare = [refspec hasPrefix:@"+"] ? [refspec substringFromIndex:1] : refspec;
        if ([bare containsString:@":"] || [bare containsString:@"*"] || [bare hasPrefix:@"^"]) continue;
        NSString *src = [NSString stringWithFormat:@"refs/heads/%@", bare];
        for (size_t i = 0; i < count; i++) {
            // git2/refspec.h: GIT_EXTERN(int) git_refspec_src_matches(const git_refspec *refspec, const char *refname); GIT_EXTERN(int) git_refspec_transform(git_buf *out, const git_refspec *spec, const char *name);
            const git_refspec *spec = git_remote_get_refspec(remote, i);
            if (!spec || !git_refspec_dst(spec) || !git_refspec_src_matches(spec, src.UTF8String)) continue;
            git_buf dst;
            memset(&dst, 0, sizeof(dst));
            if (git_refspec_transform(&dst, spec, src.UTF8String) == 0 && dst.ptr) {
                [specs addObject:[NSString stringWithFormat:@"%@%s:%s", git_refspec_force(spec) ? @"+" : @"", src.UTF8String, dst.ptr]];
            }
            git_buf_dispose(&dst);
            break;
        }
    }
    return specs;
}

// One fetch from `remote`, which the caller frees. `refspecs` nil means the remote's configured
// ones. Returns libgit2's code; the report and any error message are already in `transfer.out`.
// git2/remote.h: GIT_EXTERN(int) git_remote_fetch(git_remote *remote, const git_strarray *refspecs, const git_fetch_options *opts, const char *reflog_message);
static int fetchFromRemote(git_remote *remote, NSArray<NSString *> *refspecs, git_fetch_prune_t prune,
                           git_remote_autotag_option_t tags, NSString *verb, OCMGitTransferContext *transfer) {
    NSMutableString *out = transfer.out;
    NSString *url = maskedURL([NSString stringWithUTF8String:git_remote_url(remote) ?: ""]);
    git_fetch_options opts = GIT_FETCH_OPTIONS_INIT;  // no depth in 1.1.0: shallow fetches are refused above
    setupCallbacks(&opts.callbacks, transfer);
    opts.prune = prune;
    opts.download_tags = tags;
    git_strarray specs;
    if (!makePathspec(&specs, refspecs)) {
        fail(out, @"out of memory");
        return GIT_ERROR;
    }
    int rc = git_remote_fetch(remote, refspecs.count ? &specs : NULL, &opts, NULL);
    freePathspec(&specs);
    if (rc != 0) {
        transferFailed(verb, rc, transfer, url);
        return rc;
    }
    // git2/remote.h: GIT_EXTERN(const git_indexer_progress *) git_remote_stats(git_remote *remote);
    const git_indexer_progress *stats = git_remote_stats(remote);
    if (stats && stats->total_objects > 0) {
        [out appendFormat:@"Receiving objects: 100%% (%u/%u), %@, done.\n", stats->received_objects, stats->total_objects, byteSize(stats->received_bytes)];
        if (stats->total_deltas > 0) {
            [out appendFormat:@"Resolving deltas: 100%% (%u/%u), done.\n", stats->indexed_deltas, stats->total_deltas];
        }
    }
    if (transfer.refLines.length > 0) [out appendFormat:@"From %@\n%@", url, transfer.refLines];
    return 0;
}

// The local branch HEAD points at (NULL when HEAD is detached or unborn) and its short name
// (nil when detached). The result must be freed with git_reference_free.
// git2/refs.h: GIT_EXTERN(const char *) git_reference_name(const git_reference *ref); GIT_EXTERN(const char *) git_reference_symbolic_target(const git_reference *ref); GIT_EXTERN(int) git_reference_lookup(git_reference **out, git_repository *repo, const char *name);
// git2/branch.h: GIT_EXTERN(int) git_branch_lookup(git_reference **out, git_repository *repo, const char *branch_name, git_branch_t branch_type);
static git_reference *headBranch(git_repository *repo, NSString **nameOut) {
    git_reference *head = NULL, *symbolicHead = NULL, *branch = NULL;
    NSString *name = nil;
    if (git_repository_head(&head, repo) == 0 && head) {
        // In libgit2 1.1.0 this is the reference HEAD resolves to, with no symbolic target
        // of its own: it is named after the branch when HEAD is attached, and plain "HEAD"
        // when it is detached. Reading the symbolic target here made every branch look detached.
        NSString *resolved = [NSString stringWithUTF8String:git_reference_name(head) ?: ""];
        if ([resolved hasPrefix:@"refs/heads/"]) name = shortRefName(resolved);
    } else if (headUnborn(repo) && git_reference_lookup(&symbolicHead, repo, "HEAD") == 0 && symbolicHead) {
        // No commit yet: the branch is the one HEAD names.
        const char *symbolic = git_reference_symbolic_target(symbolicHead);
        if (symbolic) name = shortRefName([NSString stringWithUTF8String:symbolic]);
    }
    if (head) git_reference_free(head);
    if (symbolicHead) git_reference_free(symbolicHead);
    if (name) {
        *nameOut = name;
        git_branch_lookup(&branch, repo, name.UTF8String, GIT_BRANCH_LOCAL);
    }
    return branch;
}

// True when `branch` has an upstream, or when the remote already carries a branch of that name
// (then `git push` without arguments is not creating anything new).
// git2/branch.h: GIT_EXTERN(int) git_branch_upstream(git_reference **out, const git_reference *branch);
static BOOL branchIsTracked(git_repository *repo, git_reference *branch, NSString *remoteName, NSString *branchName) {
    git_reference *tracked = NULL;
    BOOL trackedFound = NO;
    if (git_branch_upstream(&tracked, branch) == 0 && tracked) trackedFound = YES;
    if (tracked) git_reference_free(tracked);
    if (trackedFound) return YES;
    tracked = NULL;
    NSString *name = [NSString stringWithFormat:@"refs/remotes/%@/%@", remoteName, branchName];
    if (git_reference_lookup(&tracked, repo, name.UTF8String) == 0 && tracked) trackedFound = YES;
    if (tracked) git_reference_free(tracked);
    return trackedFound;
}

// Commits reachable from `from` but not from `other`; -1 when the walk cannot start. Bounded so
// that a long divergence cannot hold the command hostage.
// git2/revwalk.h: GIT_EXTERN(int) git_revwalk_hide(git_revwalk *walk, const git_oid *commit_id);
static long countUnique(git_repository *repo, const git_oid *from, const git_oid *other) {
    git_revwalk *walk = NULL;
    if (git_revwalk_new(&walk, repo) != 0 || !walk) return -1;
    long count = 0;
    git_oid oid;
    if (git_revwalk_push(walk, from) == 0 && git_revwalk_hide(walk, other) == 0) {
        while (count < 100000 && git_revwalk_next(&oid, walk) == 0) {
            if (gCancel) break;
            count++;
        }
    }
    git_revwalk_free(walk);
    return count;
}

// git's message when a merge would overwrite uncommitted changes. Nothing has been touched.
static void refuseOverwrite(NSArray<NSString *> *paths, NSMutableString *out) {
    errorLine(out, @"Your local changes to the following files would be overwritten by merge:");
    for (NSString *path in paths) [out appendFormat:@"\t%@\n", path];
    [out appendString:@"Please commit your changes or stash them before you merge.\nAborting\n"];
    [out appendString:@"hint: git stash is not supported on iOS; commit the changes instead\n"];
}

// Points whatever HEAD names — a branch, or HEAD itself when detached — at `target`,
// with `message` in the reflog. A branch that does not exist yet is created.
// git2/refs.h: GIT_EXTERN(int) git_reference_lookup(git_reference **out, git_repository *repo, const char *name); GIT_EXTERN(git_reference_t) git_reference_type(const git_reference *ref); GIT_EXTERN(const char *) git_reference_symbolic_target(const git_reference *ref); GIT_EXTERN(int) git_reference_create(git_reference **out, git_repository *repo, const char *name, const git_oid *id, int force, const char *log_message); GIT_EXTERN(void) git_reference_free(git_reference *ref);
// git2/repository.h: GIT_EXTERN(int) git_repository_set_head_detached(git_repository *repo, const git_oid *commit_oid);
static BOOL moveHead(git_repository *repo, const git_oid *target, NSString *message, NSMutableString *out) {
    git_reference *head = NULL;
    BOOL done = NO;
    if (git_reference_lookup(&head, repo, "HEAD") == 0 && head) {
        if (git_reference_type(head) == GIT_REFERENCE_SYMBOLIC) {
            const char *name = git_reference_symbolic_target(head);
            git_reference *branch = NULL;
            if (name && git_reference_create(&branch, repo, name, target, 1, message.UTF8String) == 0) {
                done = YES;
                if (branch) git_reference_free(branch);
            }
        } else {
            done = git_repository_set_head_detached(repo, target) == 0;
        }
        git_reference_free(head);
    }
    if (!done) errorLine(out, [NSString stringWithFormat:@"the files were updated but HEAD could not be moved: %@", lastGitError()]);
    return done;
}

// `git diff --stat` between two trees (NULL is an empty tree), appended to `out`.
static void printDiffStat(git_repository *repo, git_tree *oldTree, git_tree *newTree, NSMutableString *out) {
    git_diff *diff = NULL;
    if (git_diff_tree_to_tree(&diff, repo, oldTree, newTree, NULL) == 0 && diff) {
        printStat(diff, 80, out);
        git_diff_free(diff);
    }
}

// Moves the current branch (or an unborn HEAD) onto `their` without a merge commit. Refuses,
// before touching anything, when uncommitted changes would be overwritten.
// git2/merge.h: GIT_EXTERN(int) git_merge(git_repository *repo, const git_annotated_commit **their_heads, size_t their_heads_len, const git_merge_options *merge_opts, const git_checkout_options *checkout_opts);
static void fastForward(git_repository *repo, git_annotated_commit *their, BOOL unborn, BOOL noStat,
                        OCMGitTransferContext *transfer, NSMutableString *out) {
    const git_annotated_commit *theirHeads[1] = { their };
    const git_oid *newOid = git_annotated_commit_id(their);
    git_commit *newCommit = NULL, *oldCommit = NULL;
    git_tree *newTree = NULL, *oldTree = NULL;
    git_oid oldOid;
    memset(&oldOid, 0, sizeof(oldOid));
    if (git_commit_lookup(&newCommit, repo, newOid) != 0 || !newCommit || git_commit_tree(&newTree, newCommit) != 0) {
        fail(out, lastGitError());
    } else {
        // git2/refs.h: GIT_EXTERN(int) git_reference_name_to_id(git_oid *out, git_repository *repo, const char *name);
        if (!unborn && git_reference_name_to_id(&oldOid, repo, "HEAD") == 0 && git_commit_lookup(&oldCommit, repo, &oldOid) == 0 && oldCommit) {
            git_commit_tree(&oldTree, oldCommit);
        }
        // Dry run: GIT_CHECKOUT_NONE writes nothing, it only reports the conflicts.
        transfer.cancelOnConflict = NO;
        git_checkout_options checkout = GIT_CHECKOUT_OPTIONS_INIT;
        checkout.checkout_strategy = GIT_CHECKOUT_NONE;
        checkout.notify_flags = GIT_CHECKOUT_NOTIFY_CONFLICT;
        checkout.notify_cb = mergeConflict;
        checkout.notify_payload = (__bridge void *)transfer;
        // Its return code is not consulted: the dry run only collects conflicts, and anything
        // else it trips over (an unborn HEAD has no baseline) is better reported by git_merge.
        git_checkout_tree(repo, (const git_object *)newCommit, &checkout);
        if (transfer.conflicts.count > 0) {
            refuseOverwrite(transfer.conflicts, out);
        } else {
            // The real checkout is SAFE (it never discards changes) and still cancels on a
            // conflict, should anything change between the dry run and now.
            transfer.cancelOnConflict = YES;
            [transfer.conflicts removeAllObjects];
            git_merge_options merge = GIT_MERGE_OPTIONS_INIT;
            checkout.checkout_strategy = GIT_CHECKOUT_SAFE;
            int rc = git_merge(repo, theirHeads, 1, &merge, &checkout);
            if (rc != 0) {
                if (transfer.conflicts.count > 0) refuseOverwrite(transfer.conflicts, out);
                else fail(out, lastGitError());
            } else {
                // libgit2 1.1.0 writes MERGE_HEAD, MERGE_MSG and MERGE_MODE before it looks at
                // the analysis, so a fast-forward would leave a merge "in progress" behind, and
                // every later pull would refuse to start. A fast-forward has no merge state.
                // git2/repository.h: GIT_EXTERN(int) git_repository_state_cleanup(git_repository *repo);
                git_repository_state_cleanup(repo);
                // git_merge checks a fast-forward out and leaves the branch where it was: the
                // next pull would find a working copy ahead of HEAD and refuse to touch it.
                moveHead(repo, newOid, @"pull: Fast-forward", out);
                [out appendFormat:@"Updating %@..%@\nFast-forward\n", unborn ? @"0000000" : shortOID(&oldOid), shortOID(newOid)];
                if (!noStat) printDiffStat(repo, oldTree, newTree, out);
            }
        }
    }
    if (oldTree) git_tree_free(oldTree);
    if (oldCommit) git_commit_free(oldCommit);
    if (newTree) git_tree_free(newTree);
    if (newCommit) git_commit_free(newCommit);
}

// `git fetch [remote] [refspec ...]`: downloads and updates the remote-tracking refs.
static void runFetch(git_repository *repo, NSArray<NSString *> *args, NSMutableString *out) {
    NSString *remoteName = nil;
    NSMutableArray<NSString *> *refspecs = [NSMutableArray array];
    git_fetch_prune_t prune = GIT_FETCH_PRUNE_UNSPECIFIED;
    git_remote_autotag_option_t tags = GIT_REMOTE_DOWNLOAD_TAGS_UNSPECIFIED;
    for (NSString *a in args) {
        if ([a isEqualToString:@"-p"] || [a isEqualToString:@"--prune"]) { prune = GIT_FETCH_PRUNE; continue; }
        if ([a isEqualToString:@"--no-prune"]) { prune = GIT_FETCH_NO_PRUNE; continue; }
        if ([a isEqualToString:@"-t"] || [a isEqualToString:@"--tags"]) { tags = GIT_REMOTE_DOWNLOAD_TAGS_ALL; continue; }
        if ([a isEqualToString:@"-n"] || [a isEqualToString:@"--no-tags"]) { tags = GIT_REMOTE_DOWNLOAD_TAGS_NONE; continue; }
        if ([a isEqualToString:@"-v"] || [a isEqualToString:@"--verbose"] || [a isEqualToString:@"-q"] ||
            [a isEqualToString:@"--quiet"] || [a isEqualToString:@"--progress"] ||
            [a isEqualToString:@"--no-progress"] || [a isEqualToString:@"-f"] ||
            [a isEqualToString:@"--force"] || [a isEqualToString:@"--update-head-ok"] ||
            [a isEqualToString:@"--auto-gc"] || [a isEqualToString:@"--no-auto-gc"] ||
            [a isEqualToString:@"--no-recurse-submodules"]) {
            continue;
        }
        if ([a isEqualToString:@"--depth"] || [a hasPrefix:@"--depth="] || [a isEqualToString:@"--unshallow"] ||
            [a isEqualToString:@"--deepen"] || [a hasPrefix:@"--deepen="] || [a hasPrefix:@"--shallow-"]) {
            errorLine(out, @"shallow fetch (--depth) is not supported by the embedded git library; omit it for a full fetch");
            return;
        }
        if ([a isEqualToString:@"--recursive"] || [a isEqualToString:@"--recurse-submodules"]) {
            errorLine(out, @"submodules are not supported on iOS");
            return;
        }
        if ([a hasPrefix:@"-"]) { unsupported(out, a); return; }
        if (!remoteName) remoteName = a;
        else [refspecs addObject:a];
    }
    git_remote *remote = lookupRemote(repo, remoteName ?: @"origin", out);
    if (!remote) return;
    OCMGitTransferContext *transfer = [[OCMGitTransferContext alloc] init];
    transfer.out = out;
    transfer.token = storedToken();
    fetchFromRemote(remote, refspecs.count ? fetchSpecs(remote, refspecs) : nil, prune, tags, @"fetch", transfer);
    git_remote_free(remote);
}

// `git pull [remote] [branch]`: fetch, then fast-forward the current branch. A real merge is
// refused: rebase and merge are not supported on iOS.
static void runPull(git_repository *repo, NSArray<NSString *> *args, NSMutableString *out) {
    NSString *remoteArg = nil, *branchArg = nil;
    BOOL noStat = NO;
    for (NSString *a in args) {
        if ([a isEqualToString:@"--ff-only"] || [a isEqualToString:@"--ff"] || [a isEqualToString:@"-q"] ||
            [a isEqualToString:@"--quiet"] || [a isEqualToString:@"--no-rebase"] || [a isEqualToString:@"--no-edit"] ||
            [a isEqualToString:@"-v"] || [a isEqualToString:@"--verbose"] || [a isEqualToString:@"--progress"] ||
            [a isEqualToString:@"--no-progress"] || [a isEqualToString:@"--stat"] ||
            [a isEqualToString:@"--no-autostash"] || [a isEqualToString:@"--no-verify-signatures"]) {
            continue;
        }
        if ([a isEqualToString:@"--no-stat"]) { noStat = YES; continue; }
        if ([a isEqualToString:@"--no-ff"] || [a isEqualToString:@"--squash"] || [a isEqualToString:@"-s"] ||
            [a hasPrefix:@"--strategy"]) {
            unsupported(out, [NSString stringWithFormat:@"%@ (merge commits are not supported on iOS; pull is fast-forward only)", a]);
            return;
        }
        if ([a isEqualToString:@"-r"] || [a isEqualToString:@"--rebase"] || [a hasPrefix:@"--rebase="]) {
            unsupported(out, [NSString stringWithFormat:@"%@ (rebase is not supported on iOS; pull is fast-forward only)", a]);
            return;
        }
        if ([a isEqualToString:@"--autostash"]) { unsupported(out, @"--autostash (stash is not supported on iOS)"); return; }
        if ([a isEqualToString:@"--depth"] || [a hasPrefix:@"--depth="] || [a isEqualToString:@"--unshallow"] ||
            [a isEqualToString:@"--deepen"] || [a hasPrefix:@"--deepen="] || [a hasPrefix:@"--shallow-"]) {
            errorLine(out, @"shallow fetch (--depth) is not supported by the embedded git library; omit it for a full fetch");
            return;
        }
        if ([a isEqualToString:@"--recursive"] || [a isEqualToString:@"--recurse-submodules"]) {
            errorLine(out, @"submodules are not supported on iOS");
            return;
        }
        if ([a hasPrefix:@"-"]) { unsupported(out, a); return; }
        if (!remoteArg) remoteArg = a;
        else if (!branchArg) branchArg = a;
        else { errorLine(out, [NSString stringWithFormat:@"too many arguments: %@", a]); return; }
    }

    NSString *currentBranch = nil;
    git_reference *branch = headBranch(repo, &currentBranch);
    git_buf text;
    memset(&text, 0, sizeof(text));
    NSString *remoteName = remoteArg;
    // git2/branch.h: GIT_EXTERN(int) git_branch_upstream_remote(git_buf *buf, git_repository *repo, const char *refname); GIT_EXTERN(const char *) git_reference_name(const git_reference *ref);
    if (!remoteName && branch &&
        git_branch_upstream_remote(&text, repo, git_reference_name(branch)) == 0 && text.ptr) {
        remoteName = [NSString stringWithUTF8String:text.ptr];
    }
    git_buf_dispose(&text);
    if (!remoteName) remoteName = @"origin";
    git_remote *remote = lookupRemote(repo, remoteName, out);
    if (!remote) {
        if (branch) git_reference_free(branch);
        return;
    }
    NSString *branchName = branchArg;
    if (!branchName && branch) {
        git_reference *upstream = NULL;
        if (git_branch_upstream(&upstream, branch) == 0 && upstream) {
            // git2/refs.h: GIT_EXTERN(const char *) git_reference_shorthand(const git_reference *ref);
            const char *shorthand = git_reference_shorthand(upstream);
            NSString *name = shorthand ? [NSString stringWithUTF8String:shorthand] : @"";
            NSString *prefix = [remoteName stringByAppendingString:@"/"];
            branchName = [name hasPrefix:prefix] ? [name substringFromIndex:prefix.length] : name;
        }
        if (upstream) git_reference_free(upstream);
    }
    if (!branchName) branchName = currentBranch;  // may or may not exist on the remote

    OCMGitTransferContext *transfer = [[OCMGitTransferContext alloc] init];
    transfer.out = out;
    transfer.token = storedToken();
    if (fetchFromRemote(remote, nil, GIT_FETCH_PRUNE_UNSPECIFIED, GIT_REMOTE_DOWNLOAD_TAGS_UNSPECIFIED, @"pull", transfer) != 0) {
        git_remote_free(remote);
        if (branch) git_reference_free(branch);
        return;
    }
    if (git_repository_state(repo) != GIT_REPOSITORY_STATE_NONE) {
        // git2/repository.h: GIT_EXTERN(int) git_repository_state(git_repository *repo);
        fail(out, [NSString stringWithFormat:@"You have not concluded your merge (MERGE_HEAD exists) or another operation is still in progress (repository state %d); finish it on another machine before pulling", git_repository_state(repo)]);
        git_remote_free(remote);
        if (branch) git_reference_free(branch);
        return;
    }

    NSString *trackingName = branchName ? [NSString stringWithFormat:@"refs/remotes/%@/%@", remoteName, branchName] : nil;
    git_reference *theirRef = NULL;
    if (trackingName) git_reference_lookup(&theirRef, repo, trackingName.UTF8String);
    if (!theirRef && !branchArg) {
        // Nothing of ours on the remote by that name (or a detached HEAD): take the branch the
        // remote treats as its default. Only the fetch that just ran can tell.
        // git2/remote.h: GIT_EXTERN(int) git_remote_default_branch(git_buf *out, git_remote *remote);
        git_buf defaultName;
        memset(&defaultName, 0, sizeof(defaultName));
        if (git_remote_default_branch(&defaultName, remote) == 0 && defaultName.ptr) {
            branchName = shortRefName([NSString stringWithUTF8String:defaultName.ptr]);
            git_reference_lookup(&theirRef, repo, [NSString stringWithFormat:@"refs/remotes/%@/%@", remoteName, branchName].UTF8String);
        }
        git_buf_dispose(&defaultName);
    }
    if (!theirRef) {
        fail(out, [NSString stringWithFormat:@"couldn't find remote ref %@", branchName ?: @"(none)"]);
        if (!branchArg) {
            [out appendFormat:@"hint: there is no tracking information for branch %@; name the remote and the branch: git pull <remote> <branch>\n", currentBranch ?: @"HEAD"];
        }
        git_remote_free(remote);
        if (branch) git_reference_free(branch);
        return;
    }
    // git2/annotated_commit.h: GIT_EXTERN(int) git_annotated_commit_from_ref(git_annotated_commit **out, git_repository *repo, const git_reference *ref);
    git_annotated_commit *their = NULL;
    if (git_annotated_commit_from_ref(&their, repo, theirRef) != 0 || !their) {
        fail(out, lastGitError());
    } else {
        const git_annotated_commit *theirHeads[1] = { their };
        git_merge_analysis_t analysis = GIT_MERGE_ANALYSIS_NONE;
        git_merge_preference_t preference = GIT_MERGE_PREFERENCE_NONE;
        // git2/merge.h: GIT_EXTERN(int) git_merge_analysis(git_merge_analysis_t *analysis_out, git_merge_preference_t *preference_out, git_repository *repo, const git_annotated_commit **their_heads, size_t their_heads_len);
        if (git_merge_analysis(&analysis, &preference, repo, theirHeads, 1) != 0) {
            fail(out, lastGitError());
        } else if (analysis & GIT_MERGE_ANALYSIS_UP_TO_DATE) {
            [out appendString:@"Already up to date.\n"];
        } else if (analysis & (GIT_MERGE_ANALYSIS_FASTFORWARD | GIT_MERGE_ANALYSIS_UNBORN)) {
            if (preference & GIT_MERGE_PREFERENCE_NO_FASTFORWARD) {
                fail(out, @"Not possible to fast-forward, aborting.");
                [out appendString:@"hint: merge.ff=false asks for a merge commit and merge is not supported on iOS; drop the setting or pull on another machine\n"];
            } else {
                fastForward(repo, their, (analysis & GIT_MERGE_ANALYSIS_UNBORN) != 0, noStat, transfer, out);
            }
        } else {
            // Diverged (or unrelated) histories: only a merge or a rebase could reconcile them.
            git_oid ours;
            long ahead = -1, behind = -1;
            if (git_reference_name_to_id(&ours, repo, "HEAD") == 0) {
                ahead = countUnique(repo, &ours, git_annotated_commit_id(their));
                behind = countUnique(repo, git_annotated_commit_id(their), &ours);
            }
            fail(out, @"diverged: rebase and merge are not supported on iOS");
            if (ahead >= 0 && behind >= 0) {
                [out appendFormat:@"hint: %@ is %ld commit(s) ahead of and %ld behind %@/%@\n",
                 currentBranch ?: @"HEAD", ahead, behind, remoteName, branchName ?: @""];
                [out appendFormat:@"hint: reconcile the branches on another machine (git pull --rebase), or run git reset --hard %@/%@ to discard the %ld local commit(s)\n",
                 remoteName, branchName ?: @"", ahead];
            }
        }
    }
    if (their) git_annotated_commit_free(their);
    git_reference_free(theirRef);
    git_remote_free(remote);
    if (branch) git_reference_free(branch);
}

// True for a path or file:// URL, which never asks for credentials.
static BOOL isLocalURL(NSString *url) {
    NSRange scheme = [url rangeOfString:@"://"];
    if (scheme.location == NSNotFound) return YES;
    return [[url substringToIndex:scheme.location] caseInsensitiveCompare:@"file"] == NSOrderedSame;
}

// `git push [-u] [remote] [branch]`: sends one local branch to the branch of the same name.
static void runPush(git_repository *repo, NSArray<NSString *> *args, NSMutableString *out) {
    BOOL setUpstream = NO, verbose = NO;
    NSString *remoteArg = nil, *branchArg = nil;
    for (NSString *a in args) {
        if ([a isEqualToString:@"-u"] || [a isEqualToString:@"--set-upstream"]) { setUpstream = YES; continue; }
        if ([a isEqualToString:@"-v"] || [a isEqualToString:@"--verbose"]) { verbose = YES; continue; }
        if ([a isEqualToString:@"-q"] || [a isEqualToString:@"--quiet"] ||
            [a isEqualToString:@"--progress"] ||
            [a isEqualToString:@"--no-progress"] || [a isEqualToString:@"--no-verify"] ||
            [a isEqualToString:@"--verify"] || [a isEqualToString:@"--thin"] ||
            [a isEqualToString:@"--no-thin"]) {
            continue;
        }
        if ([a isEqualToString:@"-f"] || [a isEqualToString:@"--force"] || [a hasPrefix:@"--force-"]) {
            unsupported(out, [NSString stringWithFormat:@"%@ (rewriting the remote history is not supported)", a]);
            return;
        }
        if ([a isEqualToString:@"-d"] || [a isEqualToString:@"--delete"]) {
            unsupported(out, @"--delete (removing remote branches is not supported)");
            return;
        }
        if ([a hasPrefix:@"-"]) { unsupported(out, a); return; }
        if ([a containsString:@":"]) {
            unsupported(out, [NSString stringWithFormat:@"refspec %@ (push the branch under its own name)", a]);
            return;
        }
        if (!remoteArg) remoteArg = a;
        else if (!branchArg) branchArg = a;
        else { errorLine(out, [NSString stringWithFormat:@"too many arguments: %@", a]); return; }
    }

    NSString *currentBranch = nil;
    git_reference *head = headBranch(repo, &currentBranch);
    git_reference *branch = NULL;  // the local branch that goes out
    git_remote *remote = NULL;
    NSString *remoteName = remoteArg, *branchName = branchArg;
    if (remoteName && (git_remote_lookup(&remote, repo, remoteName.UTF8String) != 0 || !remote)) {
        // Not a remote: `git push feature` sends that branch to the default remote.
        remote = NULL;
        if (branchName || git_branch_lookup(&branch, repo, remoteName.UTF8String, GIT_BRANCH_LOCAL) != 0 || !branch) {
            fail(out, [NSString stringWithFormat:@"'%@' does not appear to be a git repository", remoteName]);
            if (branch) git_reference_free(branch);
            if (head) git_reference_free(head);
            return;
        }
        branchName = remoteName;
        remoteName = nil;
    }
    if (!remote) {
        git_buf text;
        memset(&text, 0, sizeof(text));
        if (!remoteName && head &&
            git_branch_upstream_remote(&text, repo, git_reference_name(head)) == 0 && text.ptr) {
            remoteName = [NSString stringWithUTF8String:text.ptr];
        }
        git_buf_dispose(&text);
        remote = lookupRemote(repo, remoteName ?: @"origin", out);
        if (!remote) {
            if (branch) git_reference_free(branch);
            if (head) git_reference_free(head);
            return;
        }
    }
    remoteName = remoteName ?: @"origin";
    NSString *rawURL = [NSString stringWithUTF8String:(git_remote_pushurl(remote) ?: git_remote_url(remote)) ?: ""];
    NSString *url = maskedURL(rawURL);

    if (!branch && branchName) {
        if ([branchName isEqualToString:@"HEAD"] && currentBranch) branchName = currentBranch;
        if (git_branch_lookup(&branch, repo, branchName.UTF8String, GIT_BRANCH_LOCAL) != 0 || !branch || !git_reference_target(branch)) {
            if (branch) git_reference_free(branch);
            branch = NULL;
            errorLine(out, [NSString stringWithFormat:@"src refspec %@ does not match any", branchName]);
            errorLine(out, [NSString stringWithFormat:@"failed to push some refs to '%@'", url]);
            git_remote_free(remote);
            if (head) git_reference_free(head);
            return;
        }
    } else if (!branch) {
        branch = head;
        head = NULL;
        branchName = currentBranch;
        if (!branch || !git_reference_target(branch)) {
            if (branchName) {
                errorLine(out, [NSString stringWithFormat:@"src refspec %@ does not match any", branchName]);
                errorLine(out, [NSString stringWithFormat:@"failed to push some refs to '%@'", url]);
            } else {
                fail(out, @"You are not currently on a branch.");
            }
            git_remote_free(remote);
            if (branch) git_reference_free(branch);
            return;
        }
        // push.default=simple: a branch without an upstream goes out only with -u.
        if (!remoteArg && !branchArg && !setUpstream && !branchIsTracked(repo, branch, remoteName, branchName)) {
            fail(out, [NSString stringWithFormat:@"The current branch %@ has no upstream branch.\nTo push the current branch and set the remote as upstream, use\n\n    git push --set-upstream %@ %@\n", branchName, remoteName, branchName]);
            git_remote_free(remote);
            git_reference_free(branch);
            return;
        }
    }

    // A local path needs no credentials; everything else is a token from the Keychain, and
    // nothing else: no prompt, nothing read from the URL.
    NSString *token = storedToken();
    if (token.length == 0 && !isLocalURL(rawURL)) {
        fail(out, @"push needs a token: add one in Настройки → Git");
        git_remote_free(remote);
        git_reference_free(branch);
        return;
    }

    const git_oid *localOid = git_reference_target(branch);

    OCMGitTransferContext *transfer = [[OCMGitTransferContext alloc] init];
    transfer.out = out;
    transfer.token = token;
    // git2/remote.h: GIT_EXTERN(int) git_remote_push(git_remote *remote, const git_strarray *refspecs, const git_push_options *opts);
    git_push_options opts = GIT_PUSH_OPTIONS_INIT;
    setupCallbacks(&opts.callbacks, transfer);
    git_strarray specs;
    NSString *remoteRef = [NSString stringWithFormat:@"refs/heads/%@", branchName];
    if (!makePathspec(&specs, @[[NSString stringWithFormat:@"%@:%@", remoteRef, remoteRef]])) {
        fail(out, @"out of memory");
    } else {
        int rc = git_remote_push(remote, &specs, &opts);
        freePathspec(&specs);
        if (gCancel || rc == GIT_EUSER) {
            errorLine(out, @"push cancelled");
        } else if (rc == GIT_ENONFASTFORWARD) {
            // Refused here, before anything was sent. The two cases get git's own words.
            BOOL unknown = [lastGitError() containsString:@"not present locally"];
            [out appendFormat:@"To %@\n ! [rejected]        %@ -> %@ (%@)\n", url, branchName, branchName,
             unknown ? @"fetch first" : @"non-fast-forward"];
            errorLine(out, [NSString stringWithFormat:@"failed to push some refs to '%@'", url]);
            if (unknown) {
                [out appendString:@"hint: Updates were rejected because the remote contains work that you do not have locally. This is usually caused by another repository pushing to the same ref. If you want to integrate the remote changes, use 'git pull' before pushing again.\n"];
            } else {
                [out appendString:@"hint: Updates were rejected because the tip of your current branch is behind its remote counterpart. Integrate the remote changes (e.g. 'git pull') before pushing again. Rebase and merge commits are not supported on iOS.\n"];
            }
        } else if (rc != 0) {
            transferFailed(@"push", rc, transfer, url);
        } else {
            // The server's tip before the push tells an update from a new branch, and from
            // nothing to send.
            git_oid before = transfer.remoteBefore;
            BOOL hadBefore = transfer.negotiated && !git_oid_is_zero(&before);
            BOOL same = (transfer.negotiated && localOid && git_oid_equal(&before, localOid));
            if (transfer.rejectedRefs > 0) {
                [out appendFormat:@"To %@\n ! [rejected]        %@ -> %@ (%@)\n", url, branchName, branchName, transfer.rejectReason ?: @""];
                errorLine(out, [NSString stringWithFormat:@"failed to push some refs to '%@'", url]);
            } else if (transfer.negotiated && !same) {
                if (hadBefore) {
                    [out appendFormat:@"To %@\n   %@..%@  %@ -> %@\n", url, shortOID(&before), shortOID(localOid), branchName, branchName];
                } else {
                    [out appendFormat:@"To %@\n * [new branch]      %@ -> %@\n", url, branchName, branchName];
                }
            } else if (verbose) {
                [out appendFormat:@"To %@\n = [up to date]      %@ -> %@\n", url, branchName, branchName];
            } else {
                [out appendString:@"Everything up-to-date\n"];
            }
            if (setUpstream && transfer.rejectedRefs == 0) {
                // The tracking ref exists now: libgit2 updated it with the push (or it was already there).
                // git2/branch.h: GIT_EXTERN(int) git_branch_set_upstream(git_reference *branch, const char *branch_name);
                NSString *upstreamName = [NSString stringWithFormat:@"%@/%@", remoteName, branchName];
                if (git_branch_set_upstream(branch, upstreamName.UTF8String) != 0) {
                    errorLine(out, [NSString stringWithFormat:@"the push went through but %@ could not be set as the upstream of %@: %@", upstreamName, branchName, lastGitError()]);
                } else {
                    [out appendFormat:@"branch '%@' set up to track '%@'.\n", branchName, upstreamName];
                }
            }
        }
    }
    git_remote_free(remote);
    if (branch) git_reference_free(branch);
}

// MARK: - config (shared by the repository and --global forms)

// The value of a string variable of the live configuration `cfg`, nil when there is none.
// git_config_get_string "can only be used on snapshot config objects" (git2/config.h) and
// answers -1 on the live object that git_repository_config hands out, so the read goes
// through a snapshot.
// git2/config.h: GIT_EXTERN(int) git_config_snapshot(git_config **out, git_config *config); GIT_EXTERN(int) git_config_get_string(const char **out, const git_config *cfg, const char *name);
static NSString *configValue(git_config *cfg, NSString *key) {
    git_config *view = NULL;
    const char *value = NULL;
    if (!cfg || git_config_snapshot(&view, cfg) != 0 || !view) return nil;
    git_config_get_string(&value, view, key.UTF8String);
    NSString *result = value ? [NSString stringWithUTF8String:value] : nil;
    git_config_free(view);
    return result;
}

static void runConfig(git_config *cfg, NSArray<NSString *> *args, NSMutableString *out) {
    NSMutableArray<NSString *> *pos = [NSMutableArray array];
    BOOL list = NO, unset = NO;
    for (NSString *a in args) {
        if ([a isEqualToString:@"--global"] || [a isEqualToString:@"--local"] ||
            [a isEqualToString:@"--get"] || [a isEqualToString:@"--get-all"] ||
            [a isEqualToString:@"--get-regexp"]) {
            continue;
        }
        if ([a isEqualToString:@"--list"] || [a isEqualToString:@"-l"]) { list = YES; continue; }
        if ([a isEqualToString:@"--unset"] || [a isEqualToString:@"--unset-all"]) { unset = YES; continue; }
        if ([a hasPrefix:@"-"]) { unsupported(out, a); return; }
        [pos addObject:a];
    }
    if (list) {
        git_config_iterator *it = NULL;
        if (git_config_iterator_new(&it, cfg) != 0) { fail(out, lastGitError()); return; }
        git_config_entry *entry = NULL;
        while (git_config_next(&entry, it) == 0) {
            [out appendFormat:@"%s=%s\n", entry->name ? entry->name : "", entry->value ? entry->value : ""];
        }
        git_config_iterator_free(it);
        return;
    }
    if (unset) {
        if (pos.count == 0) { errorLine(out, @"--unset requires a key"); return; }
        for (NSString *key in pos) {
            if (git_config_delete_entry(cfg, key.UTF8String) != 0) fail(out, lastGitError());
        }
        return;
    }
    if (pos.count >= 2) {
        if (pos.count > 2) { errorLine(out, @"too many arguments"); return; }
        if (git_config_set_string(cfg, pos[0].UTF8String, pos[1].UTF8String) != 0) {
            fail(out, lastGitError());
        } else {
            [out appendFormat:@"%@=%@\n", pos[0], pos[1]];
        }
    } else if (pos.count == 1) {
        NSString *value = configValue(cfg, pos[0]);
        if (value) {
            [out appendFormat:@"%@\n", value];
        } else {
            fail(out, [NSString stringWithFormat:@"config key not found: %@", pos[0]]);
        }
    } else {
        [out appendString:@"usage: git config [--global] (--list | --unset <key> | <key> [<value>])\n"];
        gExit = 1;
    }
}

// MARK: - entry point

BOOL OCMGitIsCommand(NSString *command) {
    NSArray *args = splitArgs(command);
    if (args.count == 0) return NO;
    return [args[0] isEqualToString:@"git"];
}

int OCMGitLastExit(void) { return gExit; }

// Every command ends here, whatever it did: a non-zero exit goes to the log with the command
// and the start of its output, which carries the error line.
static NSString *OCMGitRunCommand(NSString *command, NSString *cwd);

NSString *OCMGitRun(NSString *command, NSString *cwd) {
    NSString *out = OCMGitRunCommand(command, cwd);
    if (gExit != 0) {
        OCMLog(@"git", [NSString stringWithFormat:@"exit %d: %@ -> %@",
                        gExit, OCMLogClip(command, 200), OCMLogClip(out, 200)]);
    }
    return out;
}

static NSString *OCMGitRunCommand(NSString *command, NSString *cwd) {
    ensureGit();
    gExit = 0;
    gCancel = 0;
    // `git -c` pairs are good for one command, as in git.
    [gConfigOverrides removeAllObjects];
    NSMutableString *out = [NSMutableString string];
    if (gInitError) {
        fail(out, gInitError);
        return out;
    }
    NSArray<NSString *> *tokens = splitArgs(command);
    if (tokens.count == 0) return @"";
    NSString *workDir = cwd;
    NSUInteger idx = [tokens[0] isEqualToString:@"git"] ? 1 : 0;

    // Global options an agent is likely to pass before the subcommand.
    while (idx < tokens.count && [tokens[idx] hasPrefix:@"-"] && ![tokens[idx] isEqualToString:@"--version"]) {
        NSString *flag = tokens[idx];
        if (([flag isEqualToString:@"-C"] || [flag isEqualToString:@"-c"]) && idx + 1 >= tokens.count) {
            errorLine(out, [NSString stringWithFormat:@"switch `%@' requires a value", flag]);
            return out;
        }
        if ([flag isEqualToString:@"-C"]) {
            NSString *dir = tokens[idx + 1];
            workDir = dir.isAbsolutePath ? dir : [cwd stringByAppendingPathComponent:dir];
            idx += 2;
        } else if ([flag isEqualToString:@"-c"]) {
            // `git -c key=value`, kept for this command only (see gConfigOverrides).
            NSString *pair = tokens[idx + 1];
            NSRange eq = [pair rangeOfString:@"="];
            if (!gConfigOverrides) gConfigOverrides = [NSMutableDictionary dictionary];
            if (eq.location == NSNotFound) {
                gConfigOverrides[canonicalConfigKey(pair)] = NSNull.null;
            } else {
                gConfigOverrides[canonicalConfigKey([pair substringToIndex:eq.location])] = [pair substringFromIndex:NSMaxRange(eq)];
            }
            idx += 2;
        } else if ([flag isEqualToString:@"--no-pager"] || [flag isEqualToString:@"--no-optional-locks"] ||
                   [flag isEqualToString:@"--literal-pathspecs"]) {
            idx += 1;
        } else {
            break;
        }
    }
    if (idx >= tokens.count) {
        [out appendString:@"usage: git <command> [<args>]\n"];
        gExit = 1;
        return out;
    }
    NSString *sub = tokens[idx++];
    NSArray<NSString *> *args = idx < tokens.count ? [tokens subarrayWithRange:NSMakeRange(idx, tokens.count - idx)] : @[];

    if ([sub isEqualToString:@"version"] || [sub isEqualToString:@"--version"]) {
        int major = 0, minor = 0, rev = 0;
        git_libgit2_version(&major, &minor, &rev);
        [out appendFormat:@"git version (libgit2 %d.%d.%d)\n", major, minor, rev];
        return out;
    }

    if ([sub isEqualToString:@"init"]) {
        NSString *path = nil, *branch = nil;
        for (NSUInteger i = 0; i < args.count; i++) {
            NSString *a = args[i];
            if ([a isEqualToString:@"-b"] || [a isEqualToString:@"--initial-branch"]) {
                if (i + 1 >= args.count) {
                    errorLine(out, [NSString stringWithFormat:@"switch `%@' requires a value", a]);
                    return out;
                }
                branch = args[++i];
            } else if ([a hasPrefix:@"--initial-branch="]) {
                branch = [a substringFromIndex:17];
            } else if ([a isEqualToString:@"-q"] || [a isEqualToString:@"--quiet"]) {
                continue;
            } else if ([a hasPrefix:@"-"]) {
                unsupported(out, a);
                return out;
            } else if (!path) {
                path = a;
            } else {
                errorLine(out, [NSString stringWithFormat:@"too many arguments: %@", a]);
                return out;
            }
        }
        if (!path) path = workDir;
        if (![path isAbsolutePath]) path = [workDir stringByAppendingPathComponent:path];
        git_repository_init_options iopts = GIT_REPOSITORY_INIT_OPTIONS_INIT;
        if (branch) iopts.initial_head = branch.UTF8String;
        git_repository *repo = NULL;
        if (git_repository_init_ext(&repo, path.fileSystemRepresentation, &iopts) != 0) {
            fail(out, lastGitError());
        } else {
            [out appendFormat:@"Initialized empty Git repository in %@/.git/\n", path];
            git_repository_free(repo);
        }
        return out;
    }

    // clone works outside any repository, like real git
    if ([sub isEqualToString:@"clone"]) {
        NSString *url = nil, *dest = nil;
        BOOL dashDash = NO, noCheckout = NO;
        for (NSUInteger i = 0; i < args.count; i++) {
            NSString *a = args[i];
            if (dashDash) {
                if (!url) url = a;
                else if (!dest) dest = a;
                else { errorLine(out, [NSString stringWithFormat:@"too many arguments: %@", a]); return out; }
                continue;
            }
            if ([a isEqualToString:@"--"]) { dashDash = YES; continue; }
            if ([a isEqualToString:@"--depth"] || [a hasPrefix:@"--depth="]) {
                errorLine(out, @"shallow clone (--depth) is not supported by the embedded git library; omit it for a full clone");
                return out;
            }
            if ([a isEqualToString:@"--single-branch"]) {
                errorLine(out, @"--single-branch is not supported by the embedded git library; all branches are fetched");
                return out;
            }
            if ([a isEqualToString:@"--recursive"] || [a isEqualToString:@"--recurse-submodules"]) {
                errorLine(out, @"submodules are not supported on iOS");
                return out;
            }
            if ([a isEqualToString:@"--no-checkout"]) { noCheckout = YES; continue; }
            if ([a isEqualToString:@"-q"] || [a isEqualToString:@"--quiet"] || [a isEqualToString:@"--progress"] ||
                [a isEqualToString:@"-l"] || [a isEqualToString:@"--no-hardlinks"]) {
                continue;
            }
            if ([a hasPrefix:@"-"]) { unsupported(out, a); return out; }
            if (!url) url = a;
            else if (!dest) dest = a;
            else { errorLine(out, [NSString stringWithFormat:@"too many arguments: %@", a]); return out; }
        }
        if (!url) {
            fail(out, @"you must specify a repository to clone. usage: git clone <url> [dir]");
            return out;
        }
        if (!dest) dest = [[url lastPathComponent] stringByDeletingPathExtension];
        if (dest.length == 0) {
            fail(out, [NSString stringWithFormat:@"repository '%@' does not specify a directory to clone into; pass one", maskedURL(url)]);
            return out;
        }
        if (![dest isAbsolutePath]) dest = [workDir stringByAppendingPathComponent:dest];
        NSArray *existing = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dest error:nil];
        if (existing.count) {
            errorLine(out, [NSString stringWithFormat:@"destination path '%@' already exists and is not an empty directory.", dest]);
            return out;
        }
        git_clone_options opts = GIT_CLONE_OPTIONS_INIT;
        opts.checkout_opts.checkout_strategy = noCheckout ? GIT_CHECKOUT_NONE : GIT_CHECKOUT_SAFE;
        opts.fetch_opts.callbacks.sideband_progress = cloneProgress;
        opts.fetch_opts.callbacks.payload = (__bridge void *)out;
        git_repository *cloned = NULL;
        int rc = git_clone(&cloned, url.UTF8String, dest.fileSystemRepresentation, &opts);
        if (rc != 0) {
            if (gCancel || rc == GIT_EUSER) {
                errorLine(out, @"clone cancelled");
            } else {
                NSString *message = lastGitError();
                fail(out, message);
                NSString *lower = message.lowercaseString;
                if ([lower containsString:@"auth"] || [lower containsString:@"401"] ||
                    [lower containsString:@"403"] || [lower containsString:@"credential"] ||
                    [lower containsString:@"permission denied"]) {
                    [out appendString:@"hint: only public repositories over HTTPS can be cloned; authentication and SSH are not supported\n"];
                }
            }
        } else {
            [out appendFormat:@"Cloned %@ into %@\n", maskedURL(url), dest];
            git_repository_free(cloned);
        }
        return out;
    }

    if ([sub isEqualToString:@"config"] && [args containsObject:@"--global"]) {
        git_config *cfg = NULL;
        if (git_config_open_default(&cfg) != 0 || !cfg) {
            fail(out, lastGitError());
            return out;
        }
        runConfig(cfg, args, out);
        git_config_free(cfg);
        return out;
    }

    git_repository *repo = openRepo(workDir);
    if (!repo) {
        fail(out, [NSString stringWithFormat:@"not a git repository (or any parent): %@", workDir]);
        return out;
    }

    if ([sub isEqualToString:@"status"]) {
        BOOL shortMode = NO, porcelain = NO;
        for (NSString *a in args) {
            if ([a isEqualToString:@"-s"] || [a isEqualToString:@"--short"]) { shortMode = YES; continue; }
            if ([a isEqualToString:@"--porcelain"]) { porcelain = YES; shortMode = YES; continue; }
            if ([a isEqualToString:@"-b"] || [a isEqualToString:@"--branch"] || [a isEqualToString:@"-u"] ||
                [a hasPrefix:@"--untracked-files"] || [a isEqualToString:@"--no-renames"] ||
                [a isEqualToString:@"--find-renames"]) {
                continue;
            }
            unsupported(out, a);
            git_repository_free(repo);
            return out;
        }
        git_status_options opts = GIT_STATUS_OPTIONS_INIT;
        opts.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS;
        git_status_list *list = NULL;
        if (git_status_list_new(&list, repo, &opts) != 0) {
            fail(out, lastGitError());
        } else {
            size_t n = git_status_list_entrycount(list);
            BOOL unborn = headUnborn(repo);
            NSString *head = headDescription(repo);
            NSString *label = [head hasPrefix:@"HEAD detached"] ? head : [NSString stringWithFormat:@"On branch %@", head];
            if (porcelain) {
                [out appendFormat:@"## %@%@\n", head, unborn ? @" (no commits)" : @""];
            } else if (shortMode) {
                // short format prints entries only
            } else if (n == 0) {
                [out appendFormat:@"%@\nnothing to commit, working tree clean\n", label];
            } else if (unborn) {
                [out appendFormat:@"%@\n\nNo commits yet\n\n", label];
            } else {
                [out appendFormat:@"%@\n", label];
            }
            // Paths are relative to the current directory (status.relativePaths); the
            // porcelain format is read by scripts and keeps repository-relative ones.
            NSString *prefix = porcelain ? @"" : cwdPrefix(repo, workDir);
            for (size_t i = 0; i < n; i++) {
                const git_status_entry *e = git_status_byindex(list, i);
                if (!e) continue;
                NSString *path = @"";
                if (e->index_to_workdir && e->index_to_workdir->new_file.path) {
                    path = [NSString stringWithUTF8String:e->index_to_workdir->new_file.path];
                } else if (e->head_to_index && e->head_to_index->old_file.path) {
                    path = [NSString stringWithUTF8String:e->head_to_index->old_file.path];
                }
                char x = statusChar(e->status, YES);
                char y = statusChar(e->status, NO);
                if (e->status & GIT_STATUS_WT_NEW) { x = '?'; y = '?'; }
                [out appendFormat:@"%c%c %@\n", x, y, pathRelativeToCwd(path, prefix)];
            }
            git_status_list_free(list);
        }
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"add"]) {
        NSMutableArray<NSString *> *specs = [NSMutableArray array];
        BOOL all = NO, update = NO, dashDash = NO;
        for (NSString *a in args) {
            if (dashDash) { [specs addObject:a]; continue; }
            if ([a isEqualToString:@"--"]) { dashDash = YES; continue; }
            if ([a isEqualToString:@"-A"] || [a isEqualToString:@"--all"] || [a isEqualToString:@"--no-ignore-removal"]) { all = YES; continue; }
            if ([a isEqualToString:@"-u"] || [a isEqualToString:@"--update"]) { update = YES; continue; }
            if ([a isEqualToString:@"-v"] || [a isEqualToString:@"--verbose"]) { continue; }
            if ([a hasPrefix:@"-"]) {
                unsupported(out, a);
                git_repository_free(repo);
                return out;
            }
            [specs addObject:a];
        }

        // Explicit pathspecs are translated to workdir-relative ones first.
        NSMutableArray<NSString *> *rel = [NSMutableArray array];
        NSMutableArray<NSString *> *missing = [NSMutableArray array];
        NSCharacterSet *wildcards = [NSCharacterSet characterSetWithCharactersInString:@"*?["];
        BOOL allFiles = specs.count > 0;
        for (NSString *p in specs) {
            // A path outside the work tree ends the command, in git's words, before
            // anything is staged.
            NSString *relative = repoRelative(repo, workDir, p);
            if (!relative) {
                failWithStatus(out, [NSString stringWithFormat:@"%@: '%@' is outside repository at '%@'",
                                      p, p, repoRoot(repo)], 128);
                git_repository_free(repo);
                return out;
            }
            if ([p rangeOfCharacterFromSet:wildcards].location == NSNotFound) {
                NSString *typed = p.isAbsolutePath ? p : [workDir stringByAppendingPathComponent:p];
                BOOL isDir = NO;
                if (![[NSFileManager defaultManager] fileExistsAtPath:typed isDirectory:&isDir]) {
                    [missing addObject:p];
                    continue;
                }
                if (isDir) allFiles = NO;
            } else {
                allFiles = NO;
            }
            [rel addObject:relative];
        }
        for (NSString *p in missing) {
            errorLine(out, [NSString stringWithFormat:@"pathspec '%@' did not match any files", p]);
        }
        if (gExit != 0) {
            git_repository_free(repo);
            return out;
        }
        if (rel.count == 0 && !all && !update) {
            [out appendString:@"Nothing specified, nothing added.\nhint: Maybe you wanted to say 'git add .'?\n"];
            git_repository_free(repo);
            return out;
        }
        git_index *index = NULL;
        if (git_repository_index(&index, repo) != 0) {
            fail(out, lastGitError());
            git_repository_free(repo);
            return out;
        }
        git_strarray sa;
        if (!makePathspec(&sa, rel)) {
            fail(out, @"out of memory");
        } else {
            NSUInteger count = 0;
            int rc;
            if (all) {
                rc = git_index_add_all(index, rel.count ? &sa : NULL, GIT_INDEX_ADD_DEFAULT, countMatch, &count);
            } else if (update) {
                rc = git_index_update_all(index, rel.count ? &sa : NULL, countMatch, &count);
            } else {
                // No CHECK_PATHSPEC: libgit2 gives up on the whole list with an error as soon
                // as one path is ignored. git stages the rest and names the ignored ones below.
                rc = git_index_add_all(index, &sa, GIT_INDEX_ADD_DEFAULT, countMatch, &count);
            }
            if (rc != 0) {
                fail(out, lastGitError());
            } else {
                if (git_index_write(index) != 0) fail(out, lastGitError());
                // A tracked file that is already up to date is simply not counted (git says
                // nothing for it); a path that is neither tracked nor ignored does not exist
                // here. What matches .gitignore is named the way git names it, status 1.
                NSMutableArray<NSString *> *ignored = [NSMutableArray array];
                if (!all && !update) {
                    for (NSString *p in specs) {
                        NSString *relative = repoRelative(repo, workDir, p);
                        if (!relative || git_index_get_bypath(index, relative.UTF8String, 0) != NULL) continue;
                        int isIgnored = 0;
                        if (git_ignore_path_is_ignored(&isIgnored, repo, relative.UTF8String) == 0 && isIgnored) {
                            [ignored addObject:p];
                        }
                    }
                }
                if (ignored.count) {
                    [out appendString:@"The following paths are ignored by one of your .gitignore files:\n"];
                    for (NSString *p in ignored) [out appendFormat:@"%@\n", p];
                    [out appendString:@"hint: Use -f if you really want to add them (git add -f is not supported here)\n"];
                    gExit = 1;
                }
                if (gExit == 0 && count > 0) [out appendFormat:@"added %lu path(s)\n", (unsigned long)count];
            }
            freePathspec(&sa);
        }
        git_index_free(index);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"reset"]) {
        NSString *mode = nil;
        NSMutableArray<NSString *> *revs = [NSMutableArray array];
        NSMutableArray<NSString *> *paths = nil;
        for (NSString *a in args) {
            if (paths) { [paths addObject:a]; continue; }
            if ([a isEqualToString:@"--"]) { paths = [NSMutableArray array]; continue; }
            if ([a isEqualToString:@"--hard"] || [a isEqualToString:@"--mixed"] || [a isEqualToString:@"--soft"]) { mode = a; continue; }
            if ([a isEqualToString:@"-q"] || [a isEqualToString:@"--quiet"] || [a isEqualToString:@"--no-refresh"]) continue;
            // A revision (`git reset <rev>`) or a path (`git reset <path>`): which one it is
            // is sorted out below.
            [revs addObject:a];
            continue;
        }
        git_object *target = NULL;
        BOOL pathForm = (paths != nil);
        if (pathForm) {
            if (revs.count > 1) {
                errorLine(out, @"too many arguments before `--`");
            } else if (revs.count == 1 && git_revparse_single(&target, repo, revs[0].UTF8String) != 0) {
                fail(out, [NSString stringWithFormat:@"ambiguous argument: unknown revision or path not in the working tree: '%@'", revs[0]]);
            }
        } else if (revs.count == 0) {
            if (git_revparse_single(&target, repo, "HEAD") != 0) {
                fail(out, @"ambiguous argument 'HEAD': unknown revision");
            }
        } else {
            BOOL isRev = (git_revparse_single(&target, repo, revs[0].UTF8String) == 0);
            if (mode || (isRev && revs.count == 1)) {
                if (revs.count > 1) {
                    errorLine(out, @"too many arguments");
                } else if (!isRev) {
                    fail(out, [NSString stringWithFormat:@"ambiguous argument: unknown revision or path not in the working tree: '%@'", revs[0]]);
                }
            } else if (isRev) {
                // `git reset <rev> <paths>` (without `--`) restores those paths in the index to the revision.
                pathForm = YES;
                paths = [[revs subarrayWithRange:NSMakeRange(1, revs.count - 1)] mutableCopy];
            } else {
                // Not a revision: `git reset <paths>` unstages those paths.
                pathForm = YES;
                paths = revs;
            }
        }
        if (gExit == 0 && pathForm) {
            // Without a revision the paths go back to HEAD, as in git. A NULL target would
            // remove them from the index (git2/reset.h), which is only right for a path HEAD
            // does not have, and for an unborn HEAD.
            if (!target && git_revparse_single(&target, repo, "HEAD") != 0) {
                target = NULL;
            }
            NSMutableArray<NSString *> *rel = [NSMutableArray array];
            for (NSString *p in paths) {
                NSString *r = repoRelative(repo, workDir, p);
                if (!r) {
                    errorLine(out, [NSString stringWithFormat:@"'%@' is outside repository", p]);
                    break;
                }
                [rel addObject:r];
            }
            if (gExit == 0) {
                git_strarray sa;
                if (!makePathspec(&sa, rel)) {
                    fail(out, @"out of memory");
                } else {
                    if (git_reset_default(repo, target, &sa) != 0) fail(out, lastGitError());
                    freePathspec(&sa);
                }
            }
        } else if (gExit == 0) {
            git_checkout_options copts = GIT_CHECKOUT_OPTIONS_INIT;
            copts.checkout_strategy = GIT_CHECKOUT_SAFE;
            git_reset_t kind = [mode isEqualToString:@"--hard"] ? GIT_RESET_HARD
                : ([mode isEqualToString:@"--soft"] ? GIT_RESET_SOFT : GIT_RESET_MIXED);
            if (git_reset(repo, target, kind, kind == GIT_RESET_HARD ? &copts : NULL) != 0) {
                fail(out, lastGitError());
            } else if (kind == GIT_RESET_HARD) {
                git_commit *c = NULL;
                if (git_commit_lookup(&c, repo, git_object_id(target)) == 0) {
                    [out appendFormat:@"HEAD is now at %@ %s\n", shortOID(git_commit_id(c)), git_commit_summary(c) ?: ""];
                    git_commit_free(c);
                }
            }
        }
        if (target) git_object_free(target);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"commit"]) {
        BOOL addAll = NO, amend = NO, allowEmpty = NO, dashDash = NO, bad = NO;
        NSMutableArray<NSString *> *messages = [NSMutableArray array];
        NSMutableArray<NSString *> *paths = nil;
        for (NSUInteger i = 0; i < args.count && !bad; i++) {
            NSString *a = args[i];
            if (dashDash) { [paths addObject:a]; continue; }
            if ([a isEqualToString:@"--"]) { dashDash = YES; paths = [NSMutableArray array]; continue; }
            if ([a isEqualToString:@"-m"] || [a isEqualToString:@"--message"]) {
                if (i + 1 >= args.count) {
                    errorLine(out, [NSString stringWithFormat:@"switch `%@' requires a value", a]);
                    bad = YES; break;
                }
                [messages addObject:args[++i]];
                continue;
            }
            if ([a hasPrefix:@"--message="]) { [messages addObject:[a substringFromIndex:10]]; continue; }
            if ([a isEqualToString:@"--all"]) { addAll = YES; continue; }
            if ([a isEqualToString:@"--amend"]) { amend = YES; continue; }
            if ([a isEqualToString:@"--allow-empty"]) { allowEmpty = YES; continue; }
            if ([a isEqualToString:@"--allow-empty-message"] || [a isEqualToString:@"--no-verify"] ||
                [a isEqualToString:@"-n"] || [a isEqualToString:@"--no-status"] || [a isEqualToString:@"--no-edit"] ||
                [a isEqualToString:@"-q"] || [a isEqualToString:@"--quiet"] || [a isEqualToString:@"-v"] ||
                [a isEqualToString:@"--verbose"] || [a isEqualToString:@"--no-gpg-sign"] ||
                [a isEqualToString:@"--no-sign"]) {
                continue;
            }
            if ([a isEqualToString:@"-e"] || [a isEqualToString:@"--edit"] || [a isEqualToString:@"-s"] ||
                [a isEqualToString:@"--signoff"]) {
                unsupported(out, [NSString stringWithFormat:@"%@ (no editor or signing on iOS)", a]);
                bad = YES; break;
            }
            if ([a hasPrefix:@"--"]) { unsupported(out, a); bad = YES; break; }
            if (a.length > 1 && [a hasPrefix:@"-"]) {
                for (NSUInteger k = 1; k < a.length; k++) {
                    unichar c = [a characterAtIndex:k];
                    if (c == 'a') {
                        addAll = YES;
                    } else if (c == 'm') {
                        if (k + 1 < a.length) { [messages addObject:[a substringFromIndex:k + 1]]; break; }
                        if (i + 1 >= args.count) {
                            errorLine(out, @"switch `m' requires a value");
                            bad = YES; break;
                        }
                        [messages addObject:args[++i]];
                        break;
                    } else if (c == 'q' || c == 'n' || c == 'v') {
                        // accepted, nothing to do
                    } else {
                        unsupported(out, [NSString stringWithFormat:@"-%C", c]);
                        bad = YES; break;
                    }
                }
                continue;
            }
            if (!paths) paths = [NSMutableArray array];
            [paths addObject:a];
        }
        if (bad || paths) {
            if (paths) errorLine(out, @"committing specific paths is not supported; stage them with git add first");
            git_repository_free(repo);
            return out;
        }
        NSString *msg = [messages componentsJoinedByString:@"\n\n"];
        if (msg.length == 0) {
            fail(out, @"interactive commit is not supported on iOS; use git commit -m \"message\"");
            git_repository_free(repo);
            return out;
        }
        git_index *index = NULL;
        if (git_repository_index(&index, repo) != 0) {
            fail(out, lastGitError());
            git_repository_free(repo);
            return out;
        }
        NSUInteger staged = 0;
        if (addAll && (git_index_add_all(index, NULL, GIT_INDEX_ADD_DEFAULT, countMatch, &staged) != 0 ||
                       git_index_write(index) != 0)) {
            fail(out, lastGitError());
            git_index_free(index);
            git_repository_free(repo);
            return out;
        }
        git_oid treeOid;
        git_tree *tree = NULL;
        if (git_index_write_tree(&treeOid, index) != 0 || git_tree_lookup(&tree, repo, &treeOid) != 0) {
            fail(out, lastGitError());
            git_index_free(index);
            git_repository_free(repo);
            return out;
        }
        git_commit *parent = NULL;
        if (!headUnborn(repo)) {
            git_reference *headRef = NULL;
            if (git_repository_head(&headRef, repo) == 0 && headRef) {
                const git_oid *parentOid = git_reference_target(headRef);
                if (parentOid) git_commit_lookup(&parent, repo, parentOid);
                git_reference_free(headRef);
            }
        }
        git_tree *parentTree = NULL;
        if (parent) git_commit_tree(&parentTree, parent);
        // The author of the new commit: a `git -c user.name=... -c user.email=...` pair of
        // this command first, then the repository and global configuration, then the
        // fallback identity with its hint. A key given without `=` is a boolean to git:
        // read as a string, that is git's "missing value" error, and nothing is committed.
        const char *givenName = NULL, *givenEmail = NULL;
        int hasName = configOverrideString(@"user.name", &givenName);
        int hasEmail = configOverrideString(@"user.email", &givenEmail);
        if (amend && !parent) {
            fail(out, @"you have nothing to amend");
        } else if (hasName < 0 || hasEmail < 0) {
            fail(out, [NSString stringWithFormat:@"missing value for '%@'", hasName < 0 ? @"user.name" : @"user.email"]);
        } else if (!amend && !allowEmpty && parentTree && git_oid_equal(git_tree_id(tree), git_tree_id(parentTree))) {
            [out appendString:@"nothing to commit (use \"git add\" and/or \"git commit -a\")\n"];
            gExit = 1;
        } else {
            git_config *cfg = NULL;
            git_repository_config(&cfg, repo);
            NSString *configuredName = configValue(cfg, @"user.name");
            NSString *configuredEmail = configValue(cfg, @"user.email");
            const char *name = configuredName.UTF8String, *email = configuredEmail.UTF8String;
            // `-c` wins over the configuration; the fallback only fills what neither has.
            if (hasName > 0) name = givenName;
            if (hasEmail > 0) email = givenEmail;
            // Both halves came from `-c` or the configuration: no hint is needed.
            BOOL identified = (name != NULL && email != NULL);
            git_signature *sig = NULL;
            if (git_signature_now(&sig, name ?: "OpenCode", email ?: "opencode@ios.local") != 0) {
                fail(out, lastGitError());
            } else {
                const git_commit *parents[1] = { NULL };
                if (parent) parents[0] = parent;
                git_oid commitOid;
                int rc = amend
                    ? git_commit_amend(&commitOid, parent, "HEAD", NULL, sig, NULL, msg.UTF8String, tree)
                    : git_commit_create(&commitOid, repo, "HEAD", sig, sig, NULL, msg.UTF8String, tree,
                                        parent ? 1 : 0, parent ? parents : NULL);
                if (rc != 0) {
                    fail(out, lastGitError());
                } else {
                    NSString *firstLine = [msg componentsSeparatedByString:@"\n"].firstObject ?: msg;
                    [out appendFormat:@"[%@ %@] %@\n", headDescription(repo) ?: @"HEAD", shortOID(&commitOid), firstLine];
                    if (!identified) {
                        [out appendString:@"hint: no user.name/user.email configured; committed as 'OpenCode <opencode@ios.local>'. Set your own with git config user.name \"Name\" and git config user.email \"you@example.com\"\n"];
                    }
                }
                git_signature_free(sig);
            }
            if (cfg) git_config_free(cfg);
        }
        if (parentTree) git_tree_free(parentTree);
        if (parent) git_commit_free(parent);
        git_tree_free(tree);
        git_index_free(index);
        git_repository_free(repo);
        return out;
    }

    // `git show` is `git log -p -1` of HEAD, or of the one revision it names.
    const BOOL show = [sub isEqualToString:@"show"];
    if (show || [sub isEqualToString:@"log"]) {
        NSUInteger limit = show ? 1 : 20;
        BOOL oneLine = NO, patch = show, stat = NO, all = NO, noMerges = NO, dashDash = NO, bad = NO;
        NSUInteger statWidth = 80;
        NSString *rev = nil;
        for (NSUInteger i = 0; i < args.count && !bad; i++) {
            NSString *a = args[i];
            if (dashDash) { unsupported(out, @"pathspec (git log -- <path>)"); bad = YES; break; }
            if ([a isEqualToString:@"--"]) { dashDash = YES; continue; }
            if ([a isEqualToString:@"-n"] || [a isEqualToString:@"--max-count"]) {
                if (i + 1 >= args.count) {
                    errorLine(out, [NSString stringWithFormat:@"switch `%@' requires a value", a]);
                    bad = YES; break;
                }
                // Read before MAX: a macro may evaluate its argument twice.
                NSInteger count = [args[++i] integerValue];
                limit = (NSUInteger)MAX(1, count);
                continue;
            }
            if ([a hasPrefix:@"--max-count="]) { limit = (NSUInteger)MAX(1, [[a substringFromIndex:12] integerValue]); continue; }
            if (a.length > 1 && [a hasPrefix:@"-"] && isDigits([a substringFromIndex:1])) {
                limit = (NSUInteger)MAX(1, [[a substringFromIndex:1] integerValue]);
                continue;
            }
            if ([a isEqualToString:@"--oneline"] || [a isEqualToString:@"--pretty=oneline"] ||
                [a isEqualToString:@"--format=oneline"]) { oneLine = YES; continue; }
            if ([a isEqualToString:@"-p"] || [a isEqualToString:@"-u"] || [a isEqualToString:@"--patch"]) { patch = YES; continue; }
            if ([a isEqualToString:@"--stat"]) { stat = YES; continue; }
            if ([a hasPrefix:@"--stat="]) {
                if (!parseStatWidth(a, &statWidth)) { unsupported(out, a); bad = YES; break; }
                stat = YES;
                continue;
            }
            if ([a isEqualToString:@"--all"]) { all = YES; continue; }
            if ([a isEqualToString:@"--no-merges"]) { noMerges = YES; continue; }
            if ([a isEqualToString:@"--decorate"] || [a isEqualToString:@"--no-decorate"] ||
                [a isEqualToString:@"--no-color"] || [a isEqualToString:@"--color=never"] ||
                [a isEqualToString:@"--abbrev-commit"] || [a isEqualToString:@"--no-abbrev"]) {
                continue;
            }
            if ([a hasPrefix:@"-"]) { unsupported(out, a); bad = YES; break; }
            if (rev) { unsupported(out, a); bad = YES; break; }
            rev = a;
        }
        if (bad) {
            git_repository_free(repo);
            return out;
        }
        if (!all && !rev && headUnborn(repo)) {
            fail(out, [NSString stringWithFormat:@"your current branch '%@' does not have any commits yet", headDescription(repo)]);
            git_repository_free(repo);
            return out;
        }
        git_revwalk *walk = NULL;
        if (git_revwalk_new(&walk, repo) != 0 || !walk) {
            fail(out, lastGitError());
            git_repository_free(repo);
            return out;
        }
        git_revwalk_sorting(walk, GIT_SORT_TIME);
        if (all) {
            git_revwalk_push_glob(walk, "refs/heads/*");
        } else if (rev) {
            git_commit *start = NULL;
            if (lookupCommit(&start, repo, rev) != 0) {
                fail(out, [NSString stringWithFormat:@"ambiguous argument '%@': unknown revision or path not in the working tree", rev]);
            } else {
                git_revwalk_push(walk, git_commit_id(start));
                git_commit_free(start);
            }
        } else {
            git_revwalk_push_head(walk);
        }
        if (gExit == 0) {
            git_oid oid;
            NSUInteger shown = 0;
            while (shown < limit && git_revwalk_next(&oid, walk) == 0) {
                git_commit *c = NULL;
                if (git_commit_lookup(&c, repo, &oid) != 0) {
                    errorLine(out, lastGitError());
                    break;
                }
                if (noMerges && git_commit_parentcount(c) > 1) {
                    git_commit_free(c);
                    continue;
                }
                const char *summary = git_commit_summary(c);
                const git_signature *author = git_commit_author(c);
                if (oneLine) {
                    [out appendFormat:@"%@ %s\n", shortOID(&oid), summary ?: ""];
                } else {
                    [out appendFormat:@"commit %@\nAuthor: %s <%s>\n\n    %s\n\n", shortOID(&oid),
                     author && author->name ? author->name : "unknown",
                     author && author->email ? author->email : "",
                     summary ?: ""];
                }
                if (patch || stat) printCommitDiff(repo, c, patch, stat, statWidth, out);
                git_commit_free(c);
                shown++;
            }
        }
        git_revwalk_free(walk);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"diff"]) {
        BOOL cached = NO, dashDash = NO, bad = NO, stat = NO;
        NSUInteger statWidth = 80;
        NSMutableArray<NSString *> *pos = [NSMutableArray array];
        for (NSString *a in args) {
            if (dashDash) { unsupported(out, @"pathspec (git diff -- <path>)"); bad = YES; break; }
            if ([a isEqualToString:@"--"]) { dashDash = YES; continue; }
            if ([a isEqualToString:@"--cached"] || [a isEqualToString:@"--staged"]) { cached = YES; continue; }
            if ([a isEqualToString:@"--stat"]) { stat = YES; continue; }
            if ([a hasPrefix:@"--stat="]) {
                if (!parseStatWidth(a, &statWidth)) { unsupported(out, a); bad = YES; break; }
                stat = YES;
                continue;
            }
            if ([a isEqualToString:@"--no-color"] || [a isEqualToString:@"--color=never"] ||
                [a isEqualToString:@"--minimal"] || [a isEqualToString:@"--patience"] ||
                [a isEqualToString:@"--no-ext-diff"]) {
                continue;
            }
            if ([a hasPrefix:@"-"]) { unsupported(out, a); bad = YES; break; }
            NSRange range = [a rangeOfString:@".."];
            if (range.location != NSNotFound && range.location > 0 && range.location + 2 < a.length) {
                [pos addObject:[a substringToIndex:range.location]];
                [pos addObject:[a substringFromIndex:range.location + 2]];
                continue;
            }
            [pos addObject:a];
        }
        if (bad || pos.count > 2) {
            if (!bad) errorLine(out, @"too many revisions");
            git_repository_free(repo);
            return out;
        }
        git_diff *diff = NULL;
        git_diff_options opts = GIT_DIFF_OPTIONS_INIT;
        git_tree *oldTree = NULL, *newTree = NULL;
        int rc = 0;
        if (pos.count == 0) {
            if (cached) {
                git_reference *head = NULL;
                git_commit *commit = NULL;
                if (git_repository_head(&head, repo) == 0 && head) {
                    const git_oid *oid = git_reference_target(head);
                    if (oid && git_commit_lookup(&commit, repo, oid) == 0) {
                        git_commit_tree(&oldTree, commit);
                    }
                    git_reference_free(head);
                }
                if (commit) git_commit_free(commit);
                rc = git_diff_tree_to_index(&diff, repo, oldTree, NULL, &opts);
            } else {
                rc = git_diff_index_to_workdir(&diff, repo, NULL, &opts);
            }
        } else if (treeOfRev(&oldTree, repo, pos[0]) != 0) {
            fail(out, [NSString stringWithFormat:@"ambiguous argument '%@': unknown revision or path not in the working tree", pos[0]]);
        } else if (pos.count == 2) {
            if (treeOfRev(&newTree, repo, pos[1]) != 0) {
                fail(out, [NSString stringWithFormat:@"ambiguous argument '%@': unknown revision or path not in the working tree", pos[1]]);
            } else {
                rc = git_diff_tree_to_tree(&diff, repo, oldTree, newTree, &opts);
            }
        } else if (cached) {
            rc = git_diff_tree_to_index(&diff, repo, oldTree, NULL, &opts);
        } else {
            rc = git_diff_tree_to_workdir(&diff, repo, oldTree, &opts);
        }
        if (rc != 0 && gExit == 0) {
            fail(out, lastGitError());
        }
        if (diff) {
            if (stat) {
                // The paths of a diffstat are relative to the repository, as in git
                // (diff.relative is off by default): the current directory plays no part.
                printStat(diff, statWidth, out);
            } else {
                int prc = git_diff_print(diff, GIT_DIFF_FORMAT_PATCH, diffLineCallback, (__bridge void *)out);
                if (prc != 0 && prc != GIT_EUSER && gExit == 0) fail(out, lastGitError());
            }
            git_diff_free(diff);
        }
        if (oldTree) git_tree_free(oldTree);
        if (newTree) git_tree_free(newTree);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"branch"]) {
        BOOL delete = NO, move = NO, all = NO, bad = NO;
        NSMutableArray<NSString *> *pos = [NSMutableArray array];
        for (NSString *a in args) {
            if ([a isEqualToString:@"-d"] || [a isEqualToString:@"-D"] || [a isEqualToString:@"--delete"]) { delete = YES; continue; }
            if ([a isEqualToString:@"-m"] || [a isEqualToString:@"-M"] || [a isEqualToString:@"--move"]) { move = YES; continue; }
            if ([a isEqualToString:@"-a"] || [a isEqualToString:@"--all"] || [a isEqualToString:@"-r"] ||
                [a isEqualToString:@"-v"] || [a isEqualToString:@"--verbose"] || [a isEqualToString:@"--list"]) {
                if (![a isEqualToString:@"-v"] && ![a isEqualToString:@"--verbose"] && ![a isEqualToString:@"--list"]) all = YES;
                continue;
            }
            if ([a hasPrefix:@"-"]) { unsupported(out, a); bad = YES; break; }
            [pos addObject:a];
        }
        if (bad) {
            git_repository_free(repo);
            return out;
        }
        if (delete) {
            if (pos.count == 0) errorLine(out, @"branch name required");
            for (NSString *name in pos) {
                git_reference *ref = NULL;
                if (git_branch_lookup(&ref, repo, name.UTF8String, GIT_BRANCH_LOCAL) != 0 || !ref) {
                    errorLine(out, [NSString stringWithFormat:@"branch '%@' not found", name]);
                    continue;
                }
                const git_oid *tip = git_reference_target(ref);
                NSString *tipText = tip ? shortOID(tip) : @"?";
                // After a successful delete the reference is invalid, but it still has to be freed.
                int rc = git_branch_delete(ref);
                git_reference_free(ref);
                if (rc != 0) errorLine(out, lastGitError());
                else [out appendFormat:@"Deleted branch %@ (was %@).\n", name, tipText];
            }
        } else if (move) {
            if (pos.count == 0 || pos.count > 2) {
                errorLine(out, @"usage: git branch -m [<old>] <new>");
            } else {
                NSString *oldName = pos.count == 2 ? pos[0] : headDescription(repo);
                NSString *newName = pos.count == 2 ? pos[1] : pos[0];
                git_reference *ref = NULL;
                if (git_branch_lookup(&ref, repo, oldName.UTF8String, GIT_BRANCH_LOCAL) != 0 || !ref) {
                    errorLine(out, [NSString stringWithFormat:@"branch '%@' not found", oldName]);
                } else {
                    git_reference *moved = NULL;
                    int rc = git_branch_move(&moved, ref, newName.UTF8String, 1);
                    if (moved) git_reference_free(moved);
                    git_reference_free(ref);
                    if (rc != 0) errorLine(out, lastGitError());
                }
            }
        } else if (pos.count == 0) {
            git_branch_iterator *it = NULL;
            if (git_branch_iterator_new(&it, repo, all ? GIT_BRANCH_ALL : GIT_BRANCH_LOCAL) != 0) {
                fail(out, lastGitError());
            } else {
                git_reference *ref = NULL;
                git_branch_t type;
                while (git_branch_next(&ref, &type, it) == 0) {
                    const char *name = NULL;
                    if (git_branch_name(&name, ref) == 0 && name) {
                        NSString *prefix = type == GIT_BRANCH_LOCAL ? @"" : @"remotes/";
                        [out appendFormat:@"%@%@%s\n", git_branch_is_head(ref) ? @"* " : @"  ", prefix, name];
                    }
                    git_reference_free(ref);
                }
                git_branch_iterator_free(it);
            }
        } else if (pos.count == 1) {
            if (headUnborn(repo)) {
                errorLine(out, [NSString stringWithFormat:@"not a valid object name: '%@'", headDescription(repo)]);
            } else {
                git_reference *headRef = NULL;
                git_commit *headCommit = NULL;
                git_reference *newRef = NULL;
                if (git_repository_head(&headRef, repo) == 0 && headRef) {
                    const git_oid *oid = git_reference_target(headRef);
                    if (oid) git_commit_lookup(&headCommit, repo, oid);
                    git_reference_free(headRef);
                }
                if (!headCommit) {
                    errorLine(out, lastGitError());
                } else if (git_branch_create(&newRef, repo, pos[0].UTF8String, headCommit, 0) != 0) {
                    errorLine(out, lastGitError());
                }
                if (newRef) git_reference_free(newRef);
                if (headCommit) git_commit_free(headCommit);
            }
        } else {
            errorLine(out, @"too many arguments");
        }
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"checkout"] || [sub isEqualToString:@"switch"]) {
        BOOL create = NO, force = NO, bad = NO;
        NSMutableArray<NSString *> *pos = [NSMutableArray array];
        for (NSString *a in args) {
            if ([a isEqualToString:@"-b"] || [a isEqualToString:@"-c"]) { create = YES; continue; }
            if ([a isEqualToString:@"-B"] || [a isEqualToString:@"-C"]) { create = YES; force = YES; continue; }
            if ([a isEqualToString:@"-f"] || [a isEqualToString:@"--force"] || [a isEqualToString:@"-d"] ||
                [a isEqualToString:@"--discard-changes"]) { force = YES; continue; }
            if ([a isEqualToString:@"-q"] || [a isEqualToString:@"--quiet"] || [a isEqualToString:@"--progress"] ||
                [a isEqualToString:@"--no-progress"]) { continue; }
            if ([a isEqualToString:@"--"]) { unsupported(out, @"checking out individual paths"); bad = YES; break; }
            if ([a hasPrefix:@"-"]) { unsupported(out, a); bad = YES; break; }
            [pos addObject:a];
        }
        if (bad || pos.count == 0 || pos.count > (create ? 2u : 1u)) {
            if (!bad) errorLine(out, @"usage: git checkout [-b] <branch> [start-point]");
            git_repository_free(repo);
            return out;
        }
        NSString *name = pos[0];
        NSString *start = pos.count == 2 ? pos[1] : nil;
        NSString *refname = [NSString stringWithFormat:@"refs/heads/%@", name];
        BOOL unborn = headUnborn(repo);
        if (create) {
            git_commit *base = NULL;
            if (start) {
                if (lookupCommit(&base, repo, start) != 0) {
                    fail(out, [NSString stringWithFormat:@"invalid reference: %@", start]);
                    git_repository_free(repo);
                    return out;
                }
            } else if (!unborn) {
                git_reference *headRef = NULL;
                if (git_repository_head(&headRef, repo) == 0 && headRef) {
                    const git_oid *oid = git_reference_target(headRef);
                    if (oid) git_commit_lookup(&base, repo, oid);
                    git_reference_free(headRef);
                }
            }
            if (!base && !start && unborn) {
                // No commits yet: point HEAD at a branch that is born with the first commit.
                if (git_repository_set_head(repo, refname.UTF8String) != 0) fail(out, lastGitError());
                else [out appendFormat:@"Switched to a new branch '%@'\n", name];
                git_repository_free(repo);
                return out;
            }
            git_reference *newRef = NULL;
            if (!base) {
                errorLine(out, lastGitError());
            } else if (git_branch_create(&newRef, repo, name.UTF8String, base, force) != 0) {
                errorLine(out, lastGitError());
            }
            if (newRef) git_reference_free(newRef);
            if (base) git_commit_free(base);
            if (gExit != 0) {
                git_repository_free(repo);
                return out;
            }
        }
        git_object *target = NULL;
        if (git_revparse_single(&target, repo, refname.UTF8String) != 0) {
            errorLine(out, [NSString stringWithFormat:@"pathspec '%@' did not match any file(s) known to git", name]);
            git_repository_free(repo);
            return out;
        }
        git_checkout_options copts = GIT_CHECKOUT_OPTIONS_INIT;
        copts.checkout_strategy = force ? GIT_CHECKOUT_FORCE : GIT_CHECKOUT_SAFE;
        copts.notify_flags = GIT_CHECKOUT_NOTIFY_CONFLICT;
        copts.notify_cb = checkoutNotify;
        copts.notify_payload = (__bridge void *)out;
        int rc = git_checkout_tree(repo, target, &copts);
        if (rc != 0) {
            fail(out, lastGitError());
        } else if (git_repository_set_head(repo, refname.UTF8String) != 0) {
            fail(out, lastGitError());
        } else if (create) {
            [out appendFormat:@"Switched to a new branch '%@'\n", name];
        } else {
            [out appendFormat:@"Switched to branch '%@'\n", name];
        }
        git_object_free(target);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"rev-parse"]) {
        BOOL shortOut = NO, bad = NO, toplevel = NO, gitDir = NO, abbrev = NO;
        NSMutableArray<NSString *> *pos = [NSMutableArray array];
        for (NSString *a in args) {
            if ([a isEqualToString:@"--show-toplevel"]) { toplevel = YES; continue; }
            if ([a isEqualToString:@"--abbrev-ref"]) { abbrev = YES; continue; }
            if ([a isEqualToString:@"--short"] || [a hasPrefix:@"--short="]) { shortOut = YES; continue; }
            if ([a isEqualToString:@"--git-dir"]) { gitDir = YES; continue; }
            if ([a isEqualToString:@"--verify"] || [a isEqualToString:@"-q"] || [a isEqualToString:@"--quiet"]) continue;
            if ([a hasPrefix:@"-"]) { unsupported(out, a); bad = YES; break; }
            [pos addObject:a];
        }
        if (bad) {
            git_repository_free(repo);
            return out;
        }
        const char *wd = git_repository_workdir(repo);
        NSString *workdir = wd ? [NSString stringWithUTF8String:wd] : @"";
        if (gitDir) [out appendFormat:@"%@.git\n", workdir];
        if (toplevel) [out appendFormat:@"%@\n", normalizedPath(workdir)];
        if (abbrev) [out appendFormat:@"%@\n", headDescription(repo)];
        if (!toplevel && !gitDir && !abbrev) {
            if (pos.count == 0) [pos addObject:@"HEAD"];
            for (NSString *rev in pos) {
                git_object *obj = NULL;
                if (git_revparse_single(&obj, repo, rev.UTF8String) != 0) {
                    fail(out, [NSString stringWithFormat:@"ambiguous argument '%@': unknown revision or path not in the working tree", rev]);
                    break;
                }
                const git_oid *oid = git_object_id(obj);
                if (oid) [out appendFormat:@"%@\n", shortOut ? shortOID(oid) : oidString(oid)];
                git_object_free(obj);
            }
        }
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"remote"]) {
        NSString *action = args.count > 0 ? args[0] : nil;
        NSArray<NSString *> *rest = args.count > 1 ? [args subarrayWithRange:NSMakeRange(1, args.count - 1)] : @[];
        BOOL listOnly = (args.count == 0 || [action isEqualToString:@"-v"] || [action isEqualToString:@"--verbose"] ||
                         [action isEqualToString:@"show"] || [action isEqualToString:@"list"]);
        if (listOnly) {
            git_strarray remotes = {0};
            if (git_remote_list(&remotes, repo) != 0) {
                fail(out, lastGitError());
            } else {
                for (size_t i = 0; i < remotes.count; i++) {
                    git_remote *r = NULL;
                    if (git_remote_lookup(&r, repo, remotes.strings[i]) == 0) {
                        const char *url = git_remote_url(r);
                        const char *push = git_remote_pushurl(r);
                        NSString *name = [NSString stringWithUTF8String:remotes.strings[i]];
                        NSString *fetchURL = url ? maskedURL([NSString stringWithUTF8String:url]) : @"";
                        NSString *pushURL = push ? maskedURL([NSString stringWithUTF8String:push]) : fetchURL;
                        [out appendFormat:@"%@\t%@ (fetch)\n", name, fetchURL];
                        [out appendFormat:@"%@\t%@ (push)\n", name, pushURL];
                        git_remote_free(r);
                    } else {
                        [out appendFormat:@"warning: ignoring broken remote '%s'\n", remotes.strings[i]];
                    }
                }
                git_strarray_dispose(&remotes);
            }
        } else if ([action isEqualToString:@"add"]) {
            git_remote *r = NULL;
            if (rest.count < 2) {
                errorLine(out, @"usage: git remote add <name> <url>");
            } else if (git_remote_create(&r, repo, rest[0].UTF8String, rest[1].UTF8String) != 0) {
                fail(out, lastGitError());
            } else {
                git_remote_free(r);
            }
        } else if ([action isEqualToString:@"set-url"]) {
            git_config *cfg = NULL;
            NSString *key = rest.count > 0 ? [NSString stringWithFormat:@"remote.%@.url", rest[0]] : nil;
            if (rest.count < 2) {
                errorLine(out, @"usage: git remote set-url <name> <url>");
            } else if (git_repository_config(&cfg, repo) != 0 || !cfg) {
                fail(out, lastGitError());
            } else {
                if (git_config_set_string(cfg, key.UTF8String, rest[1].UTF8String) != 0) fail(out, lastGitError());
                git_config_free(cfg);
            }
        } else if ([action isEqualToString:@"remove"] || [action isEqualToString:@"rm"]) {
            if (rest.count == 0) {
                errorLine(out, @"usage: git remote remove <name>");
            } else if (git_remote_delete(repo, rest[0].UTF8String) != 0) {
                fail(out, lastGitError());
            }
        } else if ([action isEqualToString:@"get-url"]) {
            git_remote *r = NULL;
            if (rest.count == 0) {
                errorLine(out, @"usage: git remote get-url <name>");
            } else if (git_remote_lookup(&r, repo, rest[0].UTF8String) != 0 || !r) {
                errorLine(out, [NSString stringWithFormat:@"No such remote '%@'", rest[0]]);
            } else {
                const char *url = git_remote_url(r);
                [out appendFormat:@"%@\n", url ? maskedURL([NSString stringWithUTF8String:url]) : @""];
                git_remote_free(r);
            }
        } else {
            unsupported(out, [NSString stringWithFormat:@"remote %@", action]);
        }
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"fetch"]) {
        runFetch(repo, args, out);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"pull"]) {
        runPull(repo, args, out);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"push"]) {
        runPush(repo, args, out);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"config"]) {
        git_config *cfg = NULL;
        if (git_repository_config(&cfg, repo) != 0 || !cfg) {
            fail(out, lastGitError());
        } else {
            runConfig(cfg, args, out);
            git_config_free(cfg);
        }
        git_repository_free(repo);
        return out;
    }

    [out appendFormat:@"git: '%@' is not supported on iOS (available: init, clone, fetch, pull, push, status, add, reset, commit, log, show, diff, branch, checkout, switch, rev-parse, remote, config, version)\n", sub];
    gExit = 1;
    git_repository_free(repo);
    return out;
}

// MARK: - project facts

// The lexically first root commit of HEAD's history, as `git rev-list --max-parents=0 HEAD`
// names it. Reverse topological order yields every root before any commit that has a parent,
// so the walk stops at the first one that does.
static NSString *firstRootCommit(git_repository *repo) {
    git_revwalk *walk = NULL;
    // git2/revwalk.h: GIT_EXTERN(int) git_revwalk_new(git_revwalk **walker, git_repository *repo); GIT_EXTERN(void) git_revwalk_sorting(git_revwalk *walk, unsigned int sort_mode);
    if (git_revwalk_new(&walk, repo) != 0 || !walk) return nil;
    git_revwalk_sorting(walk, GIT_SORT_TOPOLOGICAL | GIT_SORT_REVERSE);
    NSString *root = nil;
    // An unborn HEAD has no history: that is not an error, there is simply no root.
    // git2/revwalk.h: GIT_EXTERN(int) git_revwalk_push_head(git_revwalk *walk);
    if (git_revwalk_push_head(walk) == 0) {
        git_oid oid;
        // git2/revwalk.h: GIT_EXTERN(int) git_revwalk_next(git_oid *out, git_revwalk *walk);
        while (git_revwalk_next(&oid, walk) == 0) {
            // git2/commit.h: GIT_EXTERN(int) git_commit_lookup(git_commit **out, git_repository *repo, const git_oid *id); GIT_EXTERN(unsigned int) git_commit_parentcount(git_commit *commit); GIT_EXTERN(void) git_commit_free(git_commit *commit);
            git_commit *commit = NULL;
            if (git_commit_lookup(&commit, repo, &oid) != 0 || !commit) break;
            unsigned int parents = git_commit_parentcount(commit);
            git_commit_free(commit);
            if (parents > 0) break;
            NSString *hex = oidString(&oid);
            if (!root || [hex compare:root] == NSOrderedAscending) root = hex;
        }
    }
    // git2/revwalk.h: GIT_EXTERN(void) git_revwalk_free(git_revwalk *walk);
    git_revwalk_free(walk);
    return root;
}

NSDictionary<NSString *, NSString *> *OCMGitProjectFacts(NSString *cwd) {
    ensureGit();
    NSMutableDictionary<NSString *, NSString *> *facts = [NSMutableDictionary dictionary];
    if (gInitError) return facts;
    git_repository *repo = openRepo(cwd);
    if (!repo) return facts;

    // git2/remote.h: GIT_EXTERN(int) git_remote_lookup(git_remote **out, git_repository *repo, const char *name); GIT_EXTERN(const char *) git_remote_url(const git_remote *remote); GIT_EXTERN(void) git_remote_free(git_remote *remote);
    git_remote *origin = NULL;
    if (git_remote_lookup(&origin, repo, "origin") == 0 && origin) {
        const char *url = git_remote_url(origin);
        if (url) facts[@"origin"] = [NSString stringWithUTF8String:url];
        git_remote_free(origin);
    }

    // The id the official client stored next to the repository's shared metadata.
    // git2/repository.h: GIT_EXTERN(int) git_repository_item_path(git_buf *out, git_repository *repo, git_repository_item_t item); GIT_EXTERN(void) git_buf_dispose(git_buf *buffer);
    git_buf common;
    memset(&common, 0, sizeof(common));
    if (git_repository_item_path(&common, repo, GIT_REPOSITORY_ITEM_COMMONDIR) == 0 && common.ptr) {
        NSString *file = [[NSString stringWithUTF8String:common.ptr] stringByAppendingPathComponent:@"opencode"];
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:file];
        NSData *data = handle ? [handle readDataOfLength:256] : nil;
        if (handle) [handle closeFile];
        if (data.length > 0) {
            NSString *stored = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            stored = [stored stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (stored.length > 0) facts[@"cached"] = stored;
        }
        git_buf_dispose(&common);
    }

    NSString *root = firstRootCommit(repo);
    if (root) facts[@"root"] = root;

    git_repository_free(repo);
    return facts;
}
