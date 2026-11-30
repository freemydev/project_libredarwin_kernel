/*
 * Copyright (c) 2026 The LibreDarwin project. All rights reserved.
 *
 * <stdlib.h> wrapper for non-Darwin hosts.
 *
 * Darwin's <stdlib.h> also declares getprogname(), setmode() and getmode(),
 * which SETUP/installfile and SETUP/replacecontents call without including
 * <libc.h>.  On other hosts this wrapper is found first on the include path,
 * pulls in the real <stdlib.h>, and adds those declarations.
 *
 * On Darwin this header is not on the include path.
 */

#ifndef XNU_SETUP_PORTABLE_STDLIB_H
#define XNU_SETUP_PORTABLE_STDLIB_H

#include_next <stdlib.h>

#include "portable_compat.h"

#endif /* XNU_SETUP_PORTABLE_STDLIB_H */
