/*
 * Copyright (c) 2026 The LibreDarwin project. All rights reserved.
 *
 * setmode()/getmode() for hosts whose C library does not provide the BSD
 * helpers that Darwin's libc exports.
 *
 * SETUP/installfile uses them for "-m <mode>", which XNU only ever passes as
 * an octal string (0444, 0644, 0755; see INSTALL_FLAGS in MakeInc.def), so
 * that is what is implemented here.  A symbolic mode string (u+rwx) is
 * rejected with EINVAL instead of being silently mis-parsed.
 */

#include "portable_compat.h"

struct mode_bbox {
	mode_t value;
	mode_t mask;
};

void *
setmode(const char *mode_string)
{
	struct mode_bbox *bbox;
	char *end = NULL;
	unsigned long value;

	if (mode_string == NULL || mode_string[0] == '\0') {
		errno = EINVAL;
		return NULL;
	}

	value = strtoul(mode_string, &end, 8);
	if (end == mode_string || *end != '\0' || value > 07777UL) {
		/* Symbolic modes are not supported; fail loudly. */
		errno = EINVAL;
		return NULL;
	}

	bbox = malloc(sizeof(*bbox));
	if (bbox == NULL) {
		return NULL;
	}
	bbox->value = (mode_t)value;
	bbox->mask = 07777;
	return bbox;
}

mode_t
getmode(const void *bbox_in, mode_t omode)
{
	const struct mode_bbox *bbox = bbox_in;

	if (bbox == NULL) {
		return omode;
	}
	return (mode_t)((bbox->value & bbox->mask) | (omode & ~bbox->mask));
}
