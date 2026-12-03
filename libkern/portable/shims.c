/*
 * Copyright (C) 2026 the XNU portable build adapter contributors.
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * Symbols the portable (Linux-hosted) build has to provide because the
 * ravynOS SDK differs from a full Darwin kernel build environment.
 *
 * This file is only compiled into the kernel by the portable build adapter;
 * it does not replace any XNU source.  Everything here is a stub: it exists
 * so the kernel links, and it is deliberately loud about what does not work.
 */

int ulock_wait(unsigned int operation, void *addr, unsigned long long value,
    unsigned long long timeout);
unsigned long long __llvm_profile_get_size_for_buffer_internal(
    const char *DataBegin, const char *DataEnd, const char *CountersBegin,
    const char *CountersEnd, const char *BitmapBegin, const char *BitmapEnd,
    const char *NamesBegin, const char *NamesEnd, const char *VTableBegin,
    const char *VTableEnd, const char *VNamesBegin, const char *VNamesEnd);
int __llvm_profile_write_buffer_internal(char *Buffer, const char *DataBegin,
    const char *DataEnd, const char *CountersBegin, const char *CountersEnd,
    const char *BitmapBegin, const char *BitmapEnd, const char *NamesBegin,
    const char *NamesEnd);

/*
 * libfirehose_kernel.a(hack.o) is built from the user-space-flavoured
 * firehose sources: its __ulock_wait() entry point calls the libsyscall
 * function ulock_wait(), which a kernel image does not contain.  A Darwin
 * build normally resolves this inside the SDK's kernel library.
 *
 * Without libsyscall there is no way to implement the wait here, so the
 * stub fails the wait instead of blocking.  This only affects firehose
 * buffering through that prebuilt library, not os_log itself.
 */
__attribute__((visibility("default")))
int
ulock_wait(unsigned int operation, void *addr, unsigned long long value,
    unsigned long long timeout)
{
	(void)operation;
	(void)addr;
	(void)value;
	(void)timeout;
	return -1;
}

/*
 * libkern/c++/OSKext.cpp calls the LLVM profiling runtime to collect PGO
 * data for a kext being unloaded.  That runtime (compiler-rt's
 * InstrProfiling) is not part of a kernel link and the SDK does not ship a
 * Darwin-target copy, so provide the two entry points it needs.
 *
 * get_size() reporting 0 makes OSKextGrabPgoDataLocked() report that there
 * is no PGO data; write_buffer() then fails.  Kext PGO collection is
 * therefore unavailable in this build.
 */
unsigned long long
__llvm_profile_get_size_for_buffer_internal(const char *DataBegin,
    const char *DataEnd, const char *CountersBegin, const char *CountersEnd,
    const char *BitmapBegin, const char *BitmapEnd, const char *NamesBegin,
    const char *NamesEnd, const char *VTableBegin, const char *VTableEnd,
    const char *VNamesBegin, const char *VNamesEnd)
{
	(void)DataBegin;
	(void)DataEnd;
	(void)CountersBegin;
	(void)CountersEnd;
	(void)BitmapBegin;
	(void)BitmapEnd;
	(void)NamesBegin;
	(void)NamesEnd;
	(void)VTableBegin;
	(void)VTableEnd;
	(void)VNamesBegin;
	(void)VNamesEnd;
	return 0;
}

int
__llvm_profile_write_buffer_internal(char *Buffer, const char *DataBegin,
    const char *DataEnd, const char *CountersBegin, const char *CountersEnd,
    const char *BitmapBegin, const char *BitmapEnd, const char *NamesBegin,
    const char *NamesEnd)
{
	(void)Buffer;
	(void)DataBegin;
	(void)DataEnd;
	(void)CountersBegin;
	(void)CountersEnd;
	(void)BitmapBegin;
	(void)BitmapEnd;
	(void)NamesBegin;
	(void)NamesEnd;
	return -1;
}
