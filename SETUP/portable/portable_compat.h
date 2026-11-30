/*
 * Copyright (c) 2026 The LibreDarwin project. All rights reserved.
 *
 * Declarations XNU's SETUP host tools get from Darwin's C library headers but
 * that a Linux/BSD host does not provide in the same place.
 *
 * Included by SETUP/portable/libc.h (the <libc.h> replacement) and by
 * SETUP/portable/stdlib.h (which Darwin's <stdlib.h> is also expected to
 * provide getprogname, setmode and getmode from).  Never used on Darwin.
 */

#ifndef XNU_SETUP_PORTABLE_COMPAT_H
#define XNU_SETUP_PORTABLE_COMPAT_H

#if defined(__APPLE__)
#error "SETUP/portable headers must not be on the include path on Darwin"
#endif

#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif

#include <ctype.h>
#include <err.h>
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sysexits.h>
#include <time.h>
#include <unistd.h>

/* Darwin's __private_extern__ is a hidden external symbol. */
#ifndef __private_extern__
#define __private_extern__ extern __attribute__((visibility("hidden")))
#endif

#ifndef TRUE
#define TRUE 1
#endif
#ifndef FALSE
#define FALSE 0
#endif

#ifndef MAP_FILE
#define MAP_FILE 0
#endif

/* Program name, as Darwin's <libc.h> and <stdlib.h> provide it. */
extern char *program_invocation_short_name;
static inline const char *
getprogname(void)
{
	return program_invocation_short_name ? program_invocation_short_name : "unknown";
}

/*
 * BSD mode-string helpers, also declared by Darwin's <stdlib.h> and provided
 * by the C library (glibc >= 2.36) on the hosts XNU is built on.
 */
void *setmode(const char *mode_string);
mode_t getmode(const void *bbox, mode_t omode);

#endif /* XNU_SETUP_PORTABLE_COMPAT_H */
