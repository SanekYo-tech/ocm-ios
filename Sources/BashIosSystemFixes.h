#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Corrections to two behaviours of ios_system 3.0.6, applied at runtime by rewriting the
/// symbol pointers of its frameworks (their code is not ours to rebuild). Installed once,
/// before the first command is spawned.
///
/// 1. The WebAssembly layer maps descriptors 0, 1 and 2 of a wasm command onto the command's
///    own streams for every WASI call except `fd_tell` and `fd_sync`, which use the raw
///    numbers: the app's own stdin, stdout and stderr. Tools built on gnulib (all wasm
///    coreutils) call `fd_tell(0)` when they close a standard input they read, and end with
///    "Bad file descriptor" when that call reaches a descriptor the app cannot seek. The two
///    libc calls the layer makes for those WASI functions are routed through wrappers that
///    apply the same mapping.
///
/// 2. `ios_system()` ends on the spawning thread with `fflush()` of the command's three
///    streams. A command holds the lock of a stream it is blocked on -- a reader waiting for
///    its input -- so the spawner waits for that lock while holding the locks under which the
///    producer of that input has to be spawned: `python3 -c ... | head -1` could deadlock for
///    good. The spawner has written nothing into these buffers itself, and the streams are
///    flushed and closed by its own wait, so on a spawning thread that final flush is skipped.
///
/// 3. `ios_fork()` records the process directory with `getwd()`, and the cleanup of every
///    command ends with `chdir()` back to the directory recorded by its fork. A pipeline runs
///    its stages at the same time, so that reset lands in the middle of a stage that changed
///    the directory itself: in `gzip -dc a.tgz | tar -x -C out` the end of gzip moved tar out
///    of `out` again and the files were extracted into the job directory. The fork of a spawn
///    records a directory that does not exist, which leaves that reset with nothing to change;
///    the spawner sets the directory of every command itself.
void OCMIosSystemFixesInstall(void);

/// Marks the calling thread as inside the `ios_system()` call of a spawn, for the duration of
/// that call: the final flush of the command's streams is skipped on this thread meanwhile.
void OCMIosSystemFixesBeginSpawn(void);
void OCMIosSystemFixesEndSpawn(void);

/// Marks the calling thread as inside the `ios_fork()` call of a spawn, for the duration of
/// that call: the directory the fork records for the end-of-command reset is one that does not
/// exist, so the reset changes nothing.
void OCMIosSystemFixesBeginFork(void);
void OCMIosSystemFixesEndFork(void);

NS_ASSUME_NONNULL_END
