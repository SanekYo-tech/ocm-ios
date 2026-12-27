/*
 * Stub of the SDK's <MacTypes.h> for the Linux compile check (dev/check-objc.ps1).
 * Only the scalar types are here; the declarations are the ones of MacTypes.h for a
 * 64-bit iOS target (CoreFoundation's CFBase.h includes <MacTypes.h> and so gets
 * Boolean, OSStatus and the UInt32 / SInt32 / UInt16 ... types).
 *
 * Keep the types identical: a wrong type here would hide a real error in the sources.
 */
#ifndef __MACTYPES__
#define __MACTYPES__

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Base integer types for all target OS's and CPU's */
typedef unsigned char                   UInt8;
typedef signed char                     SInt8;
typedef unsigned short                  UInt16;
typedef signed short                    SInt16;

#if __LP64__
typedef unsigned int                    UInt32;
typedef signed int                      SInt32;
#else
typedef unsigned long                   UInt32;
typedef signed long                     SInt32;
#endif

typedef signed long long                SInt64;
typedef unsigned long long              UInt64;

typedef float                           Float32;
typedef double                          Float64;

/* Common types */
typedef SInt16                          OSErr;
typedef SInt32                          OSStatus;
typedef UInt8 *                         BytePtr;
typedef unsigned long                   ByteCount;
typedef unsigned long                   ByteOffset;
typedef SInt32                          Duration;
typedef UInt32                          OptionBits;
typedef unsigned long                   ItemCount;
typedef UInt32                          FourCharCode;
typedef FourCharCode                    OSType;
typedef FourCharCode                    ResType;
typedef OSType *                        OSTypePtr;
typedef ResType *                       ResTypePtr;

/* Boolean types and values
        Boolean         Mac OS historic type, sizeof(Boolean)==1
        bool            Defined in stdbool.h, ISO C/C++ standard type
        false           Now defined in stdbool.h
        true            Now defined in stdbool.h
*/
typedef unsigned char                   Boolean;

typedef UInt32                          UnicodeScalarValue;
typedef UInt32                          UTF32Char;
typedef UInt16                          UniChar;
typedef UInt16                          UTF16Char;
typedef UInt8                           UTF8Char;
typedef UniChar *                       UniCharPtr;
typedef unsigned long                   UniCharCount;
typedef UniCharCount *                  UniCharCountPtr;

/* Old names for types */
typedef UInt8                           Byte;
typedef SInt8                           SignedByte;

enum {
  noErr                         = 0
};

enum {
  kNilOptions                   = 0
};

#ifdef __cplusplus
}
#endif

#endif /* __MACTYPES__ */
