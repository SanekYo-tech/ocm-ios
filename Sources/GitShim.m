#import "GitShim.h"
#import "AppLogShim.h"
#import <git2.h>
#include <stdlib.h>
#include <string.h>

static int gExit = 0;
static dispatch_once_t gOnce;
static NSString *gInitError = nil;
// Set by OCMGitCancel(); libgit2 callbacks read it and abort the command.
static volatile int gCancel = 0;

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

static git_repository *openRepo(NSString *cwd) {
    git_repository *repo = NULL;
    if (git_repository_open_ext(&repo, cwd.fileSystemRepresentation, 0, NULL) != 0) {
        return NULL;
    }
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

// Appends the patch introduced by a commit (first parent -> commit; empty tree for a root commit).
static void printCommitPatch(git_repository *repo, git_commit *commit, NSMutableString *out) {
    git_tree *newTree = NULL, *oldTree = NULL;
    git_commit *parent = NULL;
    git_diff *diff = NULL;
    if (git_commit_tree(&newTree, commit) != 0) return;
    if (git_commit_parentcount(commit) > 0 && git_commit_parent(&parent, commit, 0) == 0) {
        git_commit_tree(&oldTree, parent);
    }
    if (git_diff_tree_to_tree(&diff, repo, oldTree, newTree, NULL) == 0 && diff) {
        git_diff_print(diff, GIT_DIFF_FORMAT_PATCH, diffLineCallback, (__bridge void *)out);
        git_diff_free(diff);
    }
    if (oldTree) git_tree_free(oldTree);
    if (parent) git_commit_free(parent);
    git_tree_free(newTree);
}

// MARK: - config (shared by the repository and --global forms)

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
        const char *value = NULL;
        if (git_config_get_string(&value, cfg, pos[0].UTF8String) == 0) {
            [out appendFormat:@"%s\n", value ? value : ""];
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
    while (idx + 1 < tokens.count && [tokens[idx] hasPrefix:@"-"] && ![tokens[idx] isEqualToString:@"--version"]) {
        NSString *flag = tokens[idx];
        if ([flag isEqualToString:@"-C"]) {
            NSString *dir = tokens[idx + 1];
            workDir = dir.isAbsolutePath ? dir : [cwd stringByAppendingPathComponent:dir];
            idx += 2;
        } else if ([flag isEqualToString:@"-c"]) {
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
                [out appendFormat:@"%c%c %@\n", x, y, path];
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
            NSString *r = repoRelative(repo, workDir, p);
            if (!r) {
                errorLine(out, [NSString stringWithFormat:@"'%@' is outside repository", p]);
                continue;
            }
            [rel addObject:r];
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
                rc = git_index_add_all(index, &sa, GIT_INDEX_ADD_CHECK_PATHSPEC, countMatch, &count);
            }
            if (rc != 0) {
                fail(out, lastGitError());
            } else if (count == 0 && !all && !update && allFiles) {
                // The paths exist but nothing was staged: they are ignored.
                [out appendString:@"The following paths are ignored by one of your .gitignore files:\n"];
                for (NSString *p in specs) [out appendFormat:@"%@\n", p];
                [out appendString:@"hint: remove the pattern from .gitignore to add these files (git add -f is not supported)\n"];
                gExit = 1;
            } else if (git_index_write(index) != 0) {
                fail(out, lastGitError());
            }
            if (gExit == 0 && count > 0) [out appendFormat:@"added %lu path(s)\n", (unsigned long)count];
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
            unsupported(out, a);
            git_repository_free(repo);
            return out;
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
        if (amend && !parent) {
            fail(out, @"you have nothing to amend");
        } else if (!amend && !allowEmpty && parentTree && git_oid_equal(git_tree_id(tree), git_tree_id(parentTree))) {
            [out appendString:@"nothing to commit (use \"git add\" and/or \"git commit -a\")\n"];
            gExit = 1;
        } else {
            git_config *cfg = NULL;
            git_repository_config(&cfg, repo);
            const char *name = NULL, *email = NULL;
            if (cfg) {
                git_config_get_string(&name, cfg, "user.name");
                git_config_get_string(&email, cfg, "user.email");
            }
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
                    if (!name || !email) {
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

    if ([sub isEqualToString:@"log"]) {
        NSUInteger limit = 20;
        BOOL oneLine = NO, patch = NO, all = NO, noMerges = NO, dashDash = NO, bad = NO;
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
                limit = (NSUInteger)MAX(1, [args[++i] integerValue]);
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
                if (patch) printCommitPatch(repo, c, out);
                git_commit_free(c);
                shown++;
            }
        }
        git_revwalk_free(walk);
        git_repository_free(repo);
        return out;
    }

    if ([sub isEqualToString:@"diff"]) {
        BOOL cached = NO, dashDash = NO, bad = NO;
        NSMutableArray<NSString *> *pos = [NSMutableArray array];
        for (NSString *a in args) {
            if (dashDash) { unsupported(out, @"pathspec (git diff -- <path>)"); bad = YES; break; }
            if ([a isEqualToString:@"--"]) { dashDash = YES; continue; }
            if ([a isEqualToString:@"--cached"] || [a isEqualToString:@"--staged"]) { cached = YES; continue; }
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
            int prc = git_diff_print(diff, GIT_DIFF_FORMAT_PATCH, diffLineCallback, (__bridge void *)out);
            if (prc != 0 && prc != GIT_EUSER && gExit == 0) fail(out, lastGitError());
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

    [out appendFormat:@"git: '%@' is not supported on iOS (available: init, clone, status, add, reset, commit, log, diff, branch, checkout, switch, rev-parse, remote, config, version)\n", sub];
    gExit = 1;
    git_repository_free(repo);
    return out;
}
