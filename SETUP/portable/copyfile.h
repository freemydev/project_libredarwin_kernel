/*
 * Copyright (c) 2026 The LibreDarwin project. All rights reserved.
 *
 * <copyfile.h> for non-Darwin hosts.
 *
 * SETUP/installfile uses fcopyfile() with COPYFILE_DATA, which copies file
 * contents only: no metadata, ACLs or resource forks.  That is exactly a
 * read/write loop on any POSIX system, so it is implemented that way here.
 * Hosts that need the other copyfile modes are Darwin hosts, where the real
 * <copyfile.h> is used instead.
 */

#ifndef XNU_SETUP_PORTABLE_COPYFILE_H
#define XNU_SETUP_PORTABLE_COPYFILE_H

#if defined(__APPLE__)
#error "SETUP/portable/copyfile.h shadows Darwin's <copyfile.h>; it must not be on the include path on Darwin"
#endif

#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

typedef unsigned int copyfile_flags_t;
typedef void *copyfile_state_t;

#define COPYFILE_DATA 0x00000008

/* Copy the remaining contents of src_fd to dst_fd, as COPYFILE_DATA does. */
static inline int
fcopyfile(int src_fd, int dst_fd, copyfile_state_t state, copyfile_flags_t flags)
{
	char buf[64 * 1024];
	ssize_t nread;
	size_t written;

	(void)state;

	if (flags != COPYFILE_DATA) {
		errno = EINVAL;
		return -1;
	}

	for (;;) {
		nread = read(src_fd, buf, sizeof(buf));
		if (nread < 0) {
			if (errno == EINTR) {
				continue;
			}
			return -1;
		}
		if (nread == 0) {
			return 0;
		}
		written = 0;
		while (written < (size_t)nread) {
			ssize_t nwritten = write(dst_fd, buf + written, (size_t)nread - written);
			if (nwritten < 0) {
				if (errno == EINTR) {
					continue;
				}
				return -1;
			}
			written += (size_t)nwritten;
		}
	}
}

#endif /* XNU_SETUP_PORTABLE_COPYFILE_H */
