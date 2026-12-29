// Temporary diagnostics, to be removed together with the other [fd] probes.
//
// ios_system's WebAssembly layer maps fd 0/1/2 to fileno(thread_stdin/out/err) before every
// readv/writev. The shell sees a "Bad file descriptor" from a wasm command whose descriptors
// are open, and nothing outside the command thread explains it. This file rewrites the symbol
// pointers of the loaded images (the way fishhook does) so that the calls made from
// shell.framework's WASI layer, and the closes made from ios_system and the app, report what
// they see from the calling thread.

#import "OCMFdProbe.h"

#import <Foundation/Foundation.h>

// Only the iOS build has Mach-O images to walk; the Linux syntax check sees an empty file.
#if __APPLE__

#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/uio.h>
#include <unistd.h>

// Older SDK headers leave this flag out.
#ifndef INDIRECT_SYMBOL_ABSOLUTE
#define INDIRECT_SYMBOL_ABSOLUTE 0x40000000
#endif

static int (*gRealFileno)(FILE *);
static ssize_t (*gRealReadv)(int, const struct iovec *, int);
static int (*gRealClose)(int);
static int (*gRealFclose)(FILE *);

static void OCMProbeLog(const char *format, ...) {
    char buffer[400];
    va_list args;
    va_start(args, format);
    int length = vsnprintf(buffer, sizeof(buffer), format, args);
    va_end(args);
    if (length <= 0) return;
    if (length > (int)sizeof(buffer) - 2) length = (int)sizeof(buffer) - 2;
    buffer[length++] = '\n';
    (void)!write(STDERR_FILENO, buffer, (size_t)length);
}

static void OCMProbeFrames(int maximum) {
    void *frames[24];
    int count = backtrace(frames, maximum < 24 ? maximum : 24);
    if (count > 1) backtrace_symbols_fd(frames + 1, count - 1, STDERR_FILENO);
}

// MARK: - Hooks

static int OCMProbeFileno(FILE *stream) {
    int raw = stream != NULL ? stream->_file : -7777;
    int result = gRealFileno(stream);
    OCMProbeLog("[fh] fileno(%p) _file=%d -> %d thr=%p", stream, raw, result, (void *)pthread_self());
    return result;
}

static ssize_t OCMProbeReadv(int fd, const struct iovec *iov, int count) {
    ssize_t result = gRealReadv(fd, iov, count);
    int saved = errno;
    OCMProbeLog("[fh] readv(%d, cnt=%d, len=%zu) -> %zd errno=%d thr=%p",
                fd, count, count > 0 ? iov[0].iov_len : 0, result, result < 0 ? saved : 0,
                (void *)pthread_self());
    if (result < 0) errno = saved;
    return result;
}

static int OCMProbeClose(int fd) {
    if (fd >= 256) {
        OCMProbeLog("[fh] close(%d) thr=%p", fd, (void *)pthread_self());
        OCMProbeFrames(10);
    }
    return gRealClose(fd);
}

static int OCMProbeFclose(FILE *stream) {
    if (stream != NULL && stream->_file >= 256) {
        OCMProbeLog("[fh] fclose(%p) _file=%d thr=%p", stream, stream->_file, (void *)pthread_self());
        OCMProbeFrames(10);
    }
    return gRealFclose(stream);
}

// MARK: - Symbol pointer rewriting

typedef struct {
    const char *name;
    void *replacement;
} OCMRebind;

static const OCMRebind kShellRebinds[] = {
    {"fileno", (void *)OCMProbeFileno},
    {"readv", (void *)OCMProbeReadv},
    {"close", (void *)OCMProbeClose},
    {"fclose", (void *)OCMProbeFclose},
};
static const OCMRebind kOtherRebinds[] = {
    {"close", (void *)OCMProbeClose},
    {"fclose", (void *)OCMProbeFclose},
};

static void OCMProbeWritePointer(void **slot, void *value, BOOL readOnly) {
    if (!readOnly) {
        *slot = value;
        return;
    }
    // __DATA_CONST is mapped read-only once dyld is done with it: open the page, write, close it.
    uintptr_t pageSize = (uintptr_t)getpagesize();
    uintptr_t page = (uintptr_t)slot & ~(pageSize - 1);
    if (mprotect((void *)page, pageSize, PROT_READ | PROT_WRITE) != 0) return;
    *slot = value;
    (void)mprotect((void *)page, pageSize, PROT_READ);
}

static void OCMProbeRebindImage(const struct mach_header *header, intptr_t slide) {
    const struct mach_header_64 *header64 = (const struct mach_header_64 *)header;
    if (header64->magic != MH_MAGIC_64) return;
    const char *path = NULL;
    uint32_t images = _dyld_image_count();
    for (uint32_t i = 0; i < images; i++) {
        if (_dyld_get_image_header(i) == header) {
            path = _dyld_get_image_name(i);
            break;
        }
    }
    if (path == NULL) return;
    const OCMRebind *rebinds = NULL;
    size_t rebindCount = 0;
    if (strstr(path, "/shell.framework/") != NULL) {
        rebinds = kShellRebinds;
        rebindCount = sizeof(kShellRebinds) / sizeof(kShellRebinds[0]);
    } else if (strstr(path, "/ios_system.framework/") != NULL || strstr(path, "/OpenCodeMobile") != NULL) {
        rebinds = kOtherRebinds;
        rebindCount = sizeof(kOtherRebinds) / sizeof(kOtherRebinds[0]);
    } else {
        return;
    }

    const struct symtab_command *symtab = NULL;
    const struct dysymtab_command *dysymtab = NULL;
    const struct segment_command_64 *linkedit = NULL;
    uintptr_t cursor = (uintptr_t)header64 + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header64->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)command;
        } else if (command->cmd == LC_DYSYMTAB) {
            dysymtab = (const struct dysymtab_command *)command;
        } else if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            if (strcmp(segment->segname, SEG_LINKEDIT) == 0) linkedit = segment;
        }
        cursor += command->cmdsize;
    }
    if (symtab == NULL || dysymtab == NULL || linkedit == NULL) return;

    uintptr_t linkeditBase = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symbols = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
    const char *strings = (const char *)(linkeditBase + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(linkeditBase + dysymtab->indirectsymoff);

    int replaced = 0;
    cursor = (uintptr_t)header64 + sizeof(struct mach_header_64);
    for (uint32_t i = 0; i < header64->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)cursor;
        if (command->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *segment = (const struct segment_command_64 *)command;
            BOOL readOnly = strcmp(segment->segname, "__DATA_CONST") == 0;
            const struct section_64 *section = (const struct section_64 *)((uintptr_t)segment + sizeof(struct segment_command_64));
            for (uint32_t s = 0; s < segment->nsects; s++, section++) {
                uint8_t type = section->flags & SECTION_TYPE;
                if (type != S_LAZY_SYMBOL_POINTERS && type != S_NON_LAZY_SYMBOL_POINTERS) continue;
                size_t count = section->size / sizeof(void *);
                for (size_t index = 0; index < count; index++) {
                    uint32_t symbolIndex = indirect[section->reserved1 + index];
                    if (symbolIndex & (INDIRECT_SYMBOL_LOCAL | INDIRECT_SYMBOL_ABSOLUTE)) continue;
                    const char *name = strings + symbols[symbolIndex].n_un.n_strx;
                    if (name == NULL || name[0] != '_') continue;
                    for (size_t r = 0; r < rebindCount; r++) {
                        if (strcmp(name + 1, rebinds[r].name) != 0) continue;
                        void **slot = (void **)((uintptr_t)slide + section->addr + index * sizeof(void *));
                        if (*slot != rebinds[r].replacement) {
                            OCMProbeWritePointer(slot, rebinds[r].replacement, readOnly);
                            replaced++;
                        }
                    }
                }
            }
        }
        cursor += command->cmdsize;
    }
    OCMProbeLog("[fh] rebound %d pointers in %s", replaced, path);
}

void OCMFdProbeInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gRealFileno = (int (*)(FILE *))dlsym(RTLD_NEXT, "fileno");
        gRealReadv = (ssize_t (*)(int, const struct iovec *, int))dlsym(RTLD_NEXT, "readv");
        gRealClose = (int (*)(int))dlsym(RTLD_NEXT, "close");
        gRealFclose = (int (*)(FILE *))dlsym(RTLD_NEXT, "fclose");
        if (gRealFileno == NULL || gRealReadv == NULL || gRealClose == NULL || gRealFclose == NULL) {
            OCMProbeLog("[fh] not installed: dlsym failed");
            return;
        }
        _dyld_register_func_for_add_image(OCMProbeRebindImage);
    });
}

#else

void OCMFdProbeInstall(void) {}

#endif
