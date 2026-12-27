/*
 * Replacement for gnulib's getlocalename_l-unsafe.c on WASI.
 *
 * gnulib's localename module has per-platform implementations and refuses to
 * compile on unknown ones ("Please port gnulib getlocalename_l-unsafe.c to
 * your platform!"). Only the C/POSIX locale exists in WASI, so the answer is
 * simple. This file is compiled inside each package's build tree (with its
 * config.h and headers) by tools/wasi/common.sh and linked in place of
 * gnulib's object; the interface is the internal one from gnulib's
 * getlocalename_l-unsafe.h. Same approach as a-Shell-commands' gnu-env build.
 */

#include <config.h>
#include <langinfo.h>
#include <limits.h>
#include <locale.h>
#include <stdlib.h>

#include "getlocalename_l-unsafe.h"

struct string_with_storage
getlocalename_l_unsafe(int category, locale_t locale)
{
    if (category == LC_ALL)
        abort();
    if (locale != LC_GLOBAL_LOCALE) {
        const char *name = nl_langinfo_l(NL_LOCALE_NAME(category), locale);
        return (struct string_with_storage){name, STORAGE_OBJECT};
    }
    const char *name = setlocale(category, NULL);
    if (name)
        return (struct string_with_storage){name, STORAGE_GLOBAL};
    return (struct string_with_storage){"C", STORAGE_INDEFINITE};
}
