/*
 * Copyright (c) 2026 The LibreDarwin project. All rights reserved.
 *
 * Host compatibility layer for XNU's SETUP build tools.
 *
 * SETUP/kextsymboltool and SETUP/setsegname read and write Mach-O files but
 * are build-time *host* programs: they must run on the machine doing the
 * build.  On Darwin they include <libc.h> and the system's Mach-O headers.
 * Those headers do not exist outside Darwin, and the Darwin SDK cannot be
 * used instead because its declarations conflict with the host C library
 * (see doc/building/portable-build-dependency-audit.md).
 *
 * This header supplies exactly the declarations those two tools use:
 * the Mach scalar types, getprogname(), a random uuid_generate(), and the
 * subset of the Mach-O file format (loader.h, nlist.h) they read or emit.
 * The structures and constants below are the Mach-O ABI; the sizes and field
 * layouts are checked with static assertions at the bottom of this file.
 *
 * Only the non-Darwin branch is compiled here; on Darwin the tools keep using
 * the original system headers, so behaviour there is unchanged.
 */

#ifndef XNU_SETUP_PORTABLE_HOST_H
#define XNU_SETUP_PORTABLE_HOST_H

#if defined(__APPLE__)
#error "portable_host.h is for non-Darwin hosts; Darwin uses <libc.h> and the system Mach-O headers"
#endif

/* The <libc.h> surface (standard headers, getprogname, __private_extern__). */
#include <libc.h>

#include <sys/mman.h>

/* Mach scalar types ------------------------------------------------------ */

typedef unsigned int boolean_t;
typedef unsigned long vm_offset_t;
typedef unsigned long vm_size_t;
typedef int vm_prot_t;
typedef char *caddr_t;

/* Page rounding as used by libkern's mach_vm_round_page(). */
static inline uint64_t
mach_vm_round_page(uint64_t x)
{
	return (x + 4095) & ~(uint64_t)4095;
}

/* Architecture types (mach/machine.h) ------------------------------------ */

#define CPU_ARCH_ABI64          0x01000000
#define CPU_TYPE_X86            7
#define CPU_TYPE_ARM            12
#define CPU_TYPE_X86_64         (CPU_TYPE_X86 | CPU_ARCH_ABI64)
#define CPU_TYPE_ARM64          (CPU_TYPE_ARM | CPU_ARCH_ABI64)

#define CPU_SUBTYPE_X86_64_ALL  3
#define CPU_SUBTYPE_X86_64_H    8
#define CPU_SUBTYPE_ARM64_ALL   0
#define CPU_SUBTYPE_ARM64_E     2
#define CPU_SUBTYPE_ARM_V7      9
#define CPU_SUBTYPE_ARM_V7S     11
#define CPU_SUBTYPE_ARM_V7K     12

typedef int cpu_type_t;
typedef int cpu_subtype_t;

/* mach-o/arch.h ---------------------------------------------------------- */

enum NXByteOrder {
	NX_UnknownByteOrder,
	NX_LittleEndian,
	NX_BigEndian,
};

typedef struct {
	const char     *name;
	cpu_type_t      cputype;
	cpu_subtype_t   cpusubtype;
	enum NXByteOrder byteorder;
	const char     *description;
} NXArchInfo;

/*
 * The local architecture only matters for the byte order comparison: the
 * tools write host-order structures and swap them when the target differs.
 * Every architecture the tools accept is little endian, as are Linux hosts.
 */
#if defined(__x86_64__)
static const NXArchInfo xnu_portable_host_arch =
    { "x86_64", CPU_TYPE_X86_64, CPU_SUBTYPE_X86_64_ALL, NX_LittleEndian, "host" };
#elif defined(__aarch64__)
static const NXArchInfo xnu_portable_host_arch =
    { "arm64", CPU_TYPE_ARM64, CPU_SUBTYPE_ARM64_ALL, NX_LittleEndian, "host" };
#elif defined(__i386__) || defined(__arm__)
static const NXArchInfo xnu_portable_host_arch =
    { "x86", CPU_TYPE_X86, 3, NX_LittleEndian, "host" };
#else
#error "unsupported host architecture for SETUP/portable/portable_host.h"
#endif

static inline const NXArchInfo *
NXGetLocalArchInfo(void)
{
	return &xnu_portable_host_arch;
}

/* mach-o/loader.h -------------------------------------------------------- */

#define MH_MAGIC        0xfeedface
#define MH_CIGAM        0xcefaedfe
#define MH_MAGIC_64     0xfeedfacf
#define MH_CIGAM_64     0xcffaedfe

#define MH_INCRLINK     0x2
#define MH_KEXT_BUNDLE  0xb

#define LC_SEGMENT      0x1
#define LC_SYMTAB       0x2
#define LC_SEGMENT_64   0x19
#define LC_UUID         0x1b

#define SG_NORELOC      0x4

#define SEG_LINKEDIT    "__LINKEDIT"

#define S_ATTR_DEBUG    0x02000000

struct mach_header {
	uint32_t        magic;
	cpu_type_t      cputype;
	cpu_subtype_t   cpusubtype;
	uint32_t        filetype;
	uint32_t        ncmds;
	uint32_t        sizeofcmds;
	uint32_t        flags;
};

struct mach_header_64 {
	uint32_t        magic;
	cpu_type_t      cputype;
	cpu_subtype_t   cpusubtype;
	uint32_t        filetype;
	uint32_t        ncmds;
	uint32_t        sizeofcmds;
	uint32_t        flags;
	uint32_t        reserved;
};

struct load_command {
	uint32_t        cmd;
	uint32_t        cmdsize;
};

struct segment_command {
	uint32_t        cmd;
	uint32_t        cmdsize;
	char            segname[16];
	uint32_t        vmaddr;
	uint32_t        vmsize;
	uint32_t        fileoff;
	uint32_t        filesize;
	vm_prot_t       maxprot;
	vm_prot_t       initprot;
	uint32_t        nsects;
	uint32_t        flags;
};

struct segment_command_64 {
	uint32_t        cmd;
	uint32_t        cmdsize;
	char            segname[16];
	uint64_t        vmaddr;
	uint64_t        vmsize;
	uint64_t        fileoff;
	uint64_t        filesize;
	vm_prot_t       maxprot;
	vm_prot_t       initprot;
	uint32_t        nsects;
	uint32_t        flags;
};

struct section {
	char            sectname[16];
	char            segname[16];
	uint32_t        addr;
	uint32_t        size;
	uint32_t        offset;
	uint32_t        align;
	uint32_t        reloff;
	uint32_t        nreloc;
	uint32_t        flags;
	uint32_t        reserved1;
	uint32_t        reserved2;
};

struct section_64 {
	char            sectname[16];
	char            segname[16];
	uint64_t        addr;
	uint64_t        size;
	uint32_t        offset;
	uint32_t        align;
	uint32_t        reloff;
	uint32_t        nreloc;
	uint32_t        flags;
	uint32_t        reserved1;
	uint32_t        reserved2;
	uint32_t        reserved3;
};

struct symtab_command {
	uint32_t        cmd;
	uint32_t        cmdsize;
	uint32_t        symoff;
	uint32_t        nsyms;
	uint32_t        stroff;
	uint32_t        strsize;
};

struct uuid_command {
	uint32_t        cmd;
	uint32_t        cmdsize;
	uint8_t         uuid[16];
};

/* mach-o/nlist.h --------------------------------------------------------- */

#define N_UNDF          0x0
#define N_EXT           0x01
#define N_INDR          0xa
#define N_DESC_DISCARDED 0x0020

struct nlist {
	union {
		uint32_t n_strx;
	} n_un;
	uint8_t         n_type;
	uint8_t         n_sect;
	int16_t         n_desc;
	uint32_t        n_value;
};

struct nlist_64 {
	union {
		uint32_t n_strx;
	} n_un;
	uint8_t         n_type;
	uint8_t         n_sect;
	uint16_t        n_desc;
	uint64_t        n_value;
};

/* mach-o/swap.h ---------------------------------------------------------- */

static inline uint32_t
OSSwapInt32(uint32_t v)
{
	return __builtin_bswap32(v);
}

static inline uint64_t
OSSwapInt64(uint64_t v)
{
	return __builtin_bswap64(v);
}

static inline void
swap_mach_header(struct mach_header *mh, enum NXByteOrder target_byte_order)
{
	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	mh->magic      = OSSwapInt32(mh->magic);
	mh->cputype    = (cpu_type_t)OSSwapInt32((uint32_t)mh->cputype);
	mh->cpusubtype = (cpu_subtype_t)OSSwapInt32((uint32_t)mh->cpusubtype);
	mh->filetype   = OSSwapInt32(mh->filetype);
	mh->ncmds      = OSSwapInt32(mh->ncmds);
	mh->sizeofcmds = OSSwapInt32(mh->sizeofcmds);
	mh->flags      = OSSwapInt32(mh->flags);
}

static inline void
swap_mach_header_64(struct mach_header_64 *mh, enum NXByteOrder target_byte_order)
{
	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	mh->magic      = OSSwapInt32(mh->magic);
	mh->cputype    = (cpu_type_t)OSSwapInt32((uint32_t)mh->cputype);
	mh->cpusubtype = (cpu_subtype_t)OSSwapInt32((uint32_t)mh->cpusubtype);
	mh->filetype   = OSSwapInt32(mh->filetype);
	mh->ncmds      = OSSwapInt32(mh->ncmds);
	mh->sizeofcmds = OSSwapInt32(mh->sizeofcmds);
	mh->flags      = OSSwapInt32(mh->flags);
	mh->reserved   = OSSwapInt32(mh->reserved);
}

static inline void
swap_segment_command(struct segment_command *sg, enum NXByteOrder target_byte_order)
{
	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	sg->cmd      = OSSwapInt32(sg->cmd);
	sg->cmdsize  = OSSwapInt32(sg->cmdsize);
	sg->vmaddr   = OSSwapInt32(sg->vmaddr);
	sg->vmsize   = OSSwapInt32(sg->vmsize);
	sg->fileoff  = OSSwapInt32(sg->fileoff);
	sg->filesize = OSSwapInt32(sg->filesize);
	sg->maxprot  = (vm_prot_t)OSSwapInt32((uint32_t)sg->maxprot);
	sg->initprot = (vm_prot_t)OSSwapInt32((uint32_t)sg->initprot);
	sg->nsects   = OSSwapInt32(sg->nsects);
	sg->flags    = OSSwapInt32(sg->flags);
}

static inline void
swap_segment_command_64(struct segment_command_64 *sg, enum NXByteOrder target_byte_order)
{
	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	sg->cmd      = OSSwapInt32(sg->cmd);
	sg->cmdsize  = OSSwapInt32(sg->cmdsize);
	sg->vmaddr   = OSSwapInt64(sg->vmaddr);
	sg->vmsize   = OSSwapInt64(sg->vmsize);
	sg->fileoff  = OSSwapInt64(sg->fileoff);
	sg->filesize = OSSwapInt64(sg->filesize);
	sg->maxprot  = (vm_prot_t)OSSwapInt32((uint32_t)sg->maxprot);
	sg->initprot = (vm_prot_t)OSSwapInt32((uint32_t)sg->initprot);
	sg->nsects   = OSSwapInt32(sg->nsects);
	sg->flags    = OSSwapInt32(sg->flags);
}

static inline void
swap_symtab_command(struct symtab_command *st, enum NXByteOrder target_byte_order)
{
	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	st->cmd     = OSSwapInt32(st->cmd);
	st->cmdsize = OSSwapInt32(st->cmdsize);
	st->symoff  = OSSwapInt32(st->symoff);
	st->nsyms   = OSSwapInt32(st->nsyms);
	st->stroff  = OSSwapInt32(st->stroff);
	st->strsize = OSSwapInt32(st->strsize);
}

static inline void
swap_uuid_command(struct uuid_command *uc, enum NXByteOrder target_byte_order)
{
	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	/* The uuid bytes keep their order; only the command header is swapped. */
	uc->cmd     = OSSwapInt32(uc->cmd);
	uc->cmdsize = OSSwapInt32(uc->cmdsize);
}

static inline void
swap_nlist(struct nlist *symbols, unsigned int nsymbols, enum NXByteOrder target_byte_order)
{
	unsigned int i;

	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	for (i = 0; i < nsymbols; i++) {
		symbols[i].n_un.n_strx = OSSwapInt32(symbols[i].n_un.n_strx);
		symbols[i].n_desc = (int16_t)(uint16_t)__builtin_bswap16((uint16_t)symbols[i].n_desc);
		symbols[i].n_value = OSSwapInt32(symbols[i].n_value);
	}
}

static inline void
swap_nlist_64(struct nlist_64 *symbols, unsigned int nsymbols, enum NXByteOrder target_byte_order)
{
	unsigned int i;

	if (target_byte_order == NX_LittleEndian) {
		return;
	}
	for (i = 0; i < nsymbols; i++) {
		symbols[i].n_un.n_strx = OSSwapInt32(symbols[i].n_un.n_strx);
		symbols[i].n_desc = (uint16_t)__builtin_bswap16(symbols[i].n_desc);
		symbols[i].n_value = OSSwapInt64(symbols[i].n_value);
	}
}

/* uuid/uuid.h ------------------------------------------------------------ */

typedef unsigned char uuid_t[16];

/*
 * Darwin's uuid_generate() produces a random (version 4) UUID.  Do the same
 * from the host's entropy source so the tools need no libuuid dependency.
 */
static inline void
uuid_generate(uuid_t out)
{
	int fd;
	ssize_t n = -1;

	fd = open("/dev/urandom", O_RDONLY);
	if (fd >= 0) {
		do {
			n = read(fd, out, 16);
		} while (n < 0 && errno == EINTR);
		close(fd);
	}
	if (n != 16) {
		        /* /dev/urandom missing: mix the clock and pid; still a unique id. */
        unsigned long long seed = (unsigned long long)time(NULL) ^
            (unsigned long long)getpid();
		unsigned int i;
		for (i = 0; i < 16; i++) {
			seed = seed * 6364136223846793005ULL + 1442695040888963407ULL;
			out[i] = (unsigned char)(seed >> 33);
		}
	}
	out[6] = (uint8_t)((out[6] & 0x0f) | 0x40);   /* version 4 */
	out[8] = (uint8_t)((out[8] & 0x3f) | 0x80);   /* RFC 4122 variant */
}

/* ABI checks: these sizes are fixed by the Mach-O file format. */

_Static_assert(sizeof(struct mach_header) == 28, "mach_header layout");
_Static_assert(sizeof(struct mach_header_64) == 32, "mach_header_64 layout");
_Static_assert(sizeof(struct load_command) == 8, "load_command layout");
_Static_assert(sizeof(struct segment_command) == 56, "segment_command layout");
_Static_assert(sizeof(struct segment_command_64) == 72, "segment_command_64 layout");
_Static_assert(sizeof(struct section) == 68, "section layout");
_Static_assert(sizeof(struct section_64) == 80, "section_64 layout");
_Static_assert(sizeof(struct symtab_command) == 24, "symtab_command layout");
_Static_assert(sizeof(struct uuid_command) == 24, "uuid_command layout");
_Static_assert(sizeof(struct nlist) == 12, "nlist layout");
_Static_assert(sizeof(struct nlist_64) == 16, "nlist_64 layout");
_Static_assert(offsetof(struct section, flags) == 56, "section.flags offset");
_Static_assert(offsetof(struct section_64, flags) == 64, "section_64.flags offset");
_Static_assert(offsetof(struct segment_command_64, vmaddr) == 24, "segment_command_64.vmaddr offset");

#endif /* XNU_SETUP_PORTABLE_HOST_H */
