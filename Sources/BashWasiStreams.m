#import "BashWasiStreams.h"

#import <Foundation/Foundation.h>
#import <ios_system/ios_system.h>

// Only the iOS build has Mach-O images to walk; the Linux syntax check sees an empty file.
#if __APPLE__

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <sys/mman.h>
#include <unistd.h>

// Older SDK headers leave this flag out.
#ifndef INDIRECT_SYMBOL_ABSOLUTE
#define INDIRECT_SYMBOL_ABSOLUTE 0x40000000
#endif

static off_t (*gWasiRealLseek)(int, off_t, int);
static int (*gWasiRealFsync)(int);

// The descriptor a WASI call of the WebAssembly layer names: 0, 1 and 2 are the streams of the
// command running on this thread -- the mapping ios_system applies for its other calls -- and
// anything else, or a thread without a command, keeps the number it was given.
static int OCMWasiDescriptor(int descriptor) {
    FILE *stream = NULL;
    switch (descriptor) {
        case STDIN_FILENO: stream = thread_stdin; break;
        case STDOUT_FILENO: stream = thread_stdout; break;
        case STDERR_FILENO: stream = thread_stderr; break;
        default: return descriptor;
    }
    if (stream == NULL) return descriptor;
    int mapped = fileno(stream);
    return mapped >= 0 ? mapped : descriptor;
}

// fd_tell: a pipe answers ESPIPE, which is what a WASI host says and what the tools handle; a
// file answers its position. Without the mapping this reached the app's own descriptor 0, which
// cannot be sought, and a tool closing its standard input ended with "Bad file descriptor".
static off_t OCMWasiLseek(int descriptor, off_t offset, int whence) {
    return gWasiRealLseek(OCMWasiDescriptor(descriptor), offset, whence);
}

// fd_sync.
static int OCMWasiFsync(int descriptor) {
    return gWasiRealFsync(OCMWasiDescriptor(descriptor));
}

typedef struct {
    const char *name;
    void *replacement;
} OCMWasiRebind;

static const OCMWasiRebind kWasiRebinds[] = {
    {"lseek", (void *)OCMWasiLseek},
    {"fsync", (void *)OCMWasiFsync},
};

static void OCMWasiWritePointer(void **slot, void *value, BOOL readOnly) {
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

// Called by dyld for every image already loaded and for each one loaded later; ios_system loads
// shell.framework when the first WebAssembly command runs.
static void OCMWasiRebindImage(const struct mach_header *header, intptr_t slide) {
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
    if (path == NULL || strstr(path, "/shell.framework/") == NULL) return;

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

    // The symbol tables live in __LINKEDIT, mapped wherever the image's slide puts the segment.
    uintptr_t linkeditBase = (uintptr_t)slide + linkedit->vmaddr - linkedit->fileoff;
    const struct nlist_64 *symbols = (const struct nlist_64 *)(linkeditBase + symtab->symoff);
    const char *strings = (const char *)(linkeditBase + symtab->stroff);
    const uint32_t *indirect = (const uint32_t *)(linkeditBase + dysymtab->indirectsymoff);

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
                    for (size_t r = 0; r < sizeof(kWasiRebinds) / sizeof(kWasiRebinds[0]); r++) {
                        if (strcmp(name + 1, kWasiRebinds[r].name) != 0) continue;
                        void **slot = (void **)((uintptr_t)slide + section->addr + index * sizeof(void *));
                        if (*slot != kWasiRebinds[r].replacement) {
                            OCMWasiWritePointer(slot, kWasiRebinds[r].replacement, readOnly);
                        }
                    }
                }
            }
        }
        cursor += command->cmdsize;
    }
}

void OCMWasiStreamsInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gWasiRealLseek = (off_t (*)(int, off_t, int))dlsym(RTLD_NEXT, "lseek");
        gWasiRealFsync = (int (*)(int))dlsym(RTLD_NEXT, "fsync");
        if (gWasiRealLseek == NULL || gWasiRealFsync == NULL) return;
        _dyld_register_func_for_add_image(OCMWasiRebindImage);
    });
}

#else

void OCMWasiStreamsInstall(void) {}

#endif
