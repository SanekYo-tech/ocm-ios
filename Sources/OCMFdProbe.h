#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Temporary diagnostics (remove with the other [fd] probes): routes the libc functions that
/// ios_system's WebAssembly layer calls through logging hooks installed by rewriting the
/// symbol pointers of the loaded images, so the command thread's own view of its descriptors
/// is in the log.
void OCMFdProbeInstall(void);

NS_ASSUME_NONNULL_END
