/*
 * <sys/sysmacros.h> for WASI (not in wasi-libc 34): the device-number macros.
 * WASI reports st_dev/st_rdev as opaque numbers; these only keep code that
 * uses makedev()/major()/minor() compiling.
 */
#ifndef OCM_WASI_SYSMACROS_H
#define OCM_WASI_SYSMACROS_H

#include <sys/types.h>

#define major(dev) ((int)(((dev) >> 8) & 0xfff))
#define minor(dev) ((int)((dev) & 0xff) | (((dev) >> 12) & 0xfff00))
#define makedev(ma, mi) ((dev_t)((((ma) & 0xfff) << 8) | ((mi) & 0xff) | (((mi) & 0xfff00) << 12)))

#endif /* OCM_WASI_SYSMACROS_H */
