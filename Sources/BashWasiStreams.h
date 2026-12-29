#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Completes ios_system's mapping of the standard descriptors for its WebAssembly layer.
///
/// ios_system maps descriptors 0, 1 and 2 of a wasm command onto the command's own streams for
/// every WASI call except `fd_tell` and `fd_sync`, which use the raw numbers: the app's own
/// stdin, stdout and stderr. Tools built on gnulib (all wasm coreutils) call `fd_tell(0)` when
/// they close a standard input they read, and end with "Bad file descriptor" when that call
/// reaches a descriptor the app cannot seek. This rewrites the two libc calls the layer makes
/// for those WASI functions so that they see the same descriptors as the other calls do.
void OCMWasiStreamsInstall(void);

NS_ASSUME_NONNULL_END
