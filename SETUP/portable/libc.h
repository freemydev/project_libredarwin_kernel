/*
 * Copyright (c) 2026 The LibreDarwin project. All rights reserved.
 *
 * <libc.h> for non-Darwin hosts.
 *
 * Darwin's <libc.h> is an umbrella header over the C library plus a few
 * BSD/POSIX conveniences.  XNU's SETUP host tools include it, but no Linux
 * system provides it.  On non-Darwin hosts this file is found first on the
 * include path (makedefs/MakeInc.cmd adds SETUP/portable for host tools) and
 * supplies the same surface the tools use.
 *
 * On Darwin the tools get the system <libc.h>; these headers are not on the
 * include path there.  Nothing here is used by kernel code.
 */

#ifndef XNU_SETUP_PORTABLE_LIBC_H
#define XNU_SETUP_PORTABLE_LIBC_H

#include "portable_compat.h"

#endif /* XNU_SETUP_PORTABLE_LIBC_H */
