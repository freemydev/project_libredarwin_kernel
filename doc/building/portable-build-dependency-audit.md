# XNU portable build: dependency audit

Audit of the dependencies that the XNU build (this checkout, `xnu-12377.1.9`)
places on Apple's build environment, and of what the portable build adapter
(`build.sh`) removes, replaces, keeps or cannot yet avoid.

Scope: everything reachable from a kernel build (`make all` / `make build`) —
`Makefile`, `makedefs/MakeInc.*`, `SETUP/`, `config/`, the component
`Makefile`s and the tools they invoke.  Not in scope: `tools/`, `tests/`,
`libkdd`, `libsyscall` and the Xcode project files, which are not used to
produce a kernel image.

## Classification key

| # | Class | Meaning |
| --- | --- | --- |
| 1 | Publicly available and reusable | Works as-is from public sources. |
| 2 | Apple-specific but publicly available | Apple's own open-source component or shipped in the public SDK/CLT. |
| 3 | Apple-internal or unavailable externally | Requires Apple-internal infrastructure; not obtainable publicly. |
| 4 | Replaceable with a standard tool | A standard/LLVM equivalent exists. |
| 5 | Unnecessary for the selected target | Not reached when building a kernel with the adapter's configuration. |
| 6 | Requires further investigation | Understood only partially. |

## 1. Build entry points

| Dependency | Where | Class | Status under `build.sh` |
| --- | --- | --- | --- |
| GNU make ≥ 3.81 | `Makefile`, `makedefs/*` | 1 | Used unchanged. Adapter supplies `-r`, `-j`, and the variables make would otherwise read from the host. |
| `makedefs/MakeInc.top` | entry, per-config bootstrap | 1 | Used unchanged; `-f` is invoked by XNU itself, the adapter only picks the goal. |
| `makedefs/MakeInc.cmd` | tool/SDK resolution | 2 | Two compatibility hooks added (see §6). |
| `makedefs/MakeInc.def` | flags, configs, layout | 1 | Unchanged. |
| `makedefs/MakeInc.rule`, `MakeInc.dir`, `MakeInc.kernel`, `MakeInc.color`, `MakeInc.san` | rules, recursion, link | 1 | Unchanged. |
| `SETUP/config` (the `config(8)` port) | kernel configuration generation from `config/MASTER*` and `conf/` files | 1 | **Built and run natively on Linux by the adapter** (verified). |
| Bison, Flex, m4 | `SETUP/config/parser.y`, `lexer.l` | 1 | Required; found on `PATH`/`--toolchain`. |
| Perl (`config/newvers.pl`) | kernel version stamping | 1 | Required (`perl` on `PATH`); used unchanged. |
| `sysctl` (`/usr/sbin/sysctl`) | `Makefile:213`, `makedefs/MakeInc.top:302` (CPU counts, memory size) | 2 (Darwin-only binary) | Neutralised: adapter passes `MEMORY_SIZE`, `SYSCTL_HW_PHYSICALCPU`, `SYSCTL_HW_LOGICALCPU` on the make command line. The `$(shell …)` calls still run and print harmless errors. |
| `sw_vers` | `MakeInc.cmd:348` (`HOST_OS_VERSION`) | 2 | Neutralised: `2>/dev/null` added; adapter supplies `HOST_OS_VERSION`. |
| `pax` | `make installsrc` / `installsrc` targets | 2 | Class 5 for kernel builds; absent on most Linux systems (documented limitation). |

## 2. Toolchain utilities (from `makedefs/MakeInc.cmd`)

`MakeInc.cmd` resolves each of these through `xcrun -find` unless the variable
is already defined.  The adapter defines/permits all of them explicitly.

| Tool | XNU variable | Purpose | Class | Portable status |
| --- | --- | --- | --- | --- |
| `clang`, `clang++` | `CC`, `CXX` | compile, link driver | 2 | Any Darwin-targeting Clang; ravynOS ships a Linux-hosted Apple clang 17. |
| `mig`, `migcom` | `MIG`, `MIGCOM` | Mach interface generation from `*.defs` | 2 | Present in the ravynOS Linux toolchain as native ELF (`mig` is a shell driver for `migcom`). Not exercised in a full build here. |
| `libtool` (cctools) | `LIBTOOL` | `-static -csD`, `-filelist` archives | 2 | Present in the ravynOS toolchain (native ELF). `llvm-libtool-darwin` is the LLVM equivalent but is not wired into XNU. |
| `nm` | `NM` | `all-kpi.exp`/`allsymbols` symbol lists | 2/4 | `llvm-nm` (`-gj` compatible). |
| `strip` | `STRIP` | stripped/unstripped kernel images | 2/4 | `llvm-strip`. |
| `dsymutil` | `DSYMUTIL` | `.dSYM` bundles | 2/4 | `llvm-dsymutil` / `dsymutil`. |
| `otool`, `lipo` | `OTOOL`, `LIPO` | inspection, fat binaries | 2/4 | `llvm-otool`, `llvm-lipo`. Optional for a thin build. |
| `unifdef` | `UNIFDEF` | header pre-processing for `exporthdrs` | 1 | Public tool, required. |
| `plutil` | `PLUTIL` | `System.kext` version extraction; symbolset plist conversion | 2 | Required for `all`/`install*`. The adapter removes the *version* use by passing `RC_DARWIN_KERNEL_VERSION`; symbolset plists still need a real `plutil` (the ravynOS toolchain provides one). |
| `codesign`, `codesign_allocate` | `HOST_CODESIGN`, `HOST_CODESIGN_ALLOCATE` | signs the SETUP host tools | 2 | Darwin-only. On non-Darwin the adapter substitutes `/bin/true` **only** for the signing step (nothing is signed); the files are otherwise produced normally. `codesign_allocate` exists in the ravynOS toolchain. |
| `iig` | `IIG` | DriverKit interface generation | 2 | Optional; only DriverKit builds. |
| `ctf_insert`, `ctfconvert`, `ctfmerge`, `ctfdump` | `CTF*` | CTF debug sections | 2 | Optional; absent tools simply disable CTF merging (`DO_CTFMERGE=0` is XNU's own fallback). Present in the ravynOS toolchain. |
| `scan-build`, `docc` | `SCAN_BUILD`, `DOCC` | `make analyze`, docs | 2 | Optional, not part of a kernel build. |
| `git` | `GIT` | revision metadata | 1 | Optional; also used by the adapter for `build-info.json`. |

## 3. Host generators in `SETUP/`

Built with `HOST_CC` etc. during `make setup`, then executed by the build.

| Program | Purpose | Class | Portable status |
| --- | --- | --- | --- |
| `SETUP/config` | generates per-directory `Makefile`s, `headers`, `assym` sources from `MASTER` configs | 1 | **Built and run natively** (ELF) with `flex`/`bison`/`clang` on Linux. |
| `SETUP/decomment` | detects comment-only sources | 1 | **Builds natively**; `<libc.h>` comes from `SETUP/portable/libc.h`. |
| `SETUP/installfile` | atomic install with multi-arch races | 1 | **Builds and runs natively**: `<copyfile.h>` and `setmode`/`getmode` come from `SETUP/portable/`. |
| `SETUP/replacecontents` | write-if-different helper | 1 | **Builds natively**; only needs `getprogname()`, declared by `SETUP/portable/stdlib.h`. |
| `SETUP/kextsymboltool` | builds pseudo-kext symbol set Mach-O files | 2 | **Ported and verified**; `SETUP/portable/portable_host.h` supplies `<libc.h>`, Mach-O types/constants, `NXArchInfo` and the `swap_*` helpers. Output validated with `llvm-objdump`/`llvm-nm` (testing report §6). |
| `SETUP/setsegname` | renames Mach-O segments in objects | 2 | **Ported and verified** byte-for-byte against a reference implementation (testing report §6). |

## 4. Environment variables expected by the build

| Variable | Producer | Adapter |
| --- | --- | --- |
| `SRCROOT`, `VERSDIR`, `OBJROOT`, `SYMROOT`, `DSTROOT` | Xcode/XBS or the Makefile defaults | Set explicitly, mapping to the adapter's output tree. |
| `SDKROOT`, `SDKROOT_RESOLVED`, `SDKVERSION`, `PLATFORM`, `PLATFORMPATH` | `xcrun` | Set from `--sdk`; `xcrun` is not consulted off Darwin. |
| `HOST_SDKROOT(_RESOLVED)`, `HOST_OS_VERSION` | `xcrun`, `sw_vers` | Set explicitly; host generators build against the configured SDK, host OS version supplied. |
| `KDKROOT` | XBS/KDK install | Optional `--kdk`. Only `-I`/`-L` paths in `MakeInc.def`. |
| `RC_DARWIN_KERNEL_VERSION` | B&I environment | Derived from SDK/KDK `System.kext`, else the source revision. |
| `RC_XBS`, `RC_ProjectName`, `RC_ARCHS`, `RC_NONARCH_CFLAGS`, `RC_EXPERIMENTAL_SYSTEM_VERSION_COMPAT` | Apple's build system (XBS/B&I) | Class 3/5. Not required: the adapter drives `MakeInc.top` directly, and only the non-kernel dispatch paths in `Makefile` (`Libsyscall`, `libkmod`, `libkdd`, `xnu_tests`) consult `RC_ProjectName`. |
| `EMBEDDED_DEVICE_MAP`, `EDM_DBPATH` | Apple-internal device map database | Class 3, optional. Only used for embedded/SoC product enumeration and arch-string lookup; empty by default and guarded by `ifneq` in `MakeInc.def`/`MakeInc.top`. |
| `MAKEJOBS`, `MEMORY_SIZE`, `SYSCTL_HW_*` | `sysctl` in the makefiles | Passed on the make command line so XNU's own parallel-kernel throttling still works. |
| `PDO_UNIFDEF`, `EXTERNAL_HEADERS`-related vars, `BUILD_LTO`, `BOUND_CHECKS`, `BUILD_STABS`, `LOGCOLORS`, `QUIET`, `VERBOSE` | Makefile knobs | Forwarded through `--make-arg` when needed; defaults untouched. |
| `DSTROOT`/`SYMROOT` install paths (`/System/Library/…`, `/AppleInternal/…`) | XNU defaults | Unchanged; they are install *destinations* under `DSTROOT`, nothing is written outside the output tree unless `install*` targets are used with a different `DSTROOT`. |

## 5. Remaining Apple-specific dependencies (the real blockers)

### 5.1 `xcrun` / `xcodebuild`

* `xcrun`: only a discovery helper. Class 2. Eliminated off Darwin: the adapter
  supplies every value `xcrun` would have answered, and `XCRUN` can point at
  `tools/portable/xcrun` for the remaining call sites. `MakeInc.cmd` now uses
  `XCRUN ?=` so Apple's default is unchanged.
* `xcodebuild`: used **only** by the non-kernel dispatch branches of the root
  `Makefile` (`Libsyscall`, `libkmod`, `libkdd`, `libkdd_host`, tests). Class 5
  for a kernel build; nothing in `build.sh` invokes it. Class 3 for those other
  products, which are out of scope.
* Apple SDK *discovery* (`xcrun -sdk … -show-sdk-path`): replaced by an explicit
  `--sdk` path with validation and content reporting.

### 5.2 `SETUP/kextsymboltool` and `SETUP/setsegname` (resolved by porting)

Both are host programs compiled for the build machine and then executed by the
build (`config/Makefile` invokes `kextsymboltool` to emit `*.symbolset` files;
`MakeInc.kernel`/`MakeInc.def` invoke `setsegname` to rename segments in Mach-O
objects).  They included `<libc.h>`, `<mach/mach_init.h>`,
`<mach-o/{arch,fat,loader,nlist,swap}.h>` and `<uuid/uuid.h>`, none of which
exist outside Darwin, and the Darwin SDK's copies cannot be combined with the
host C library (`i386/_types.h` vs glibc `bits/types.h` typedef clash).

They now include `SETUP/portable/portable_host.h` on non-Darwin hosts.  That
header contains exactly the Mach-O ABI they need:

| Provided | Used for |
| --- | --- |
| `mach_header(_64)`, `segment_command(_64)`, `section(_64)`, `symtab_command`, `uuid_command`, `nlist(_64)` | reading and writing the symbol-set kext / object |
| `MH_*`, `LC_*`, `SG_NORELOC`, `SEG_LINKEDIT`, `N_*`, `S_ATTR_DEBUG`, `CPU_*` | the same |
| `NXArchInfo`, `NXGetLocalArchInfo()`, `NX_LittleEndian` | `-arch` selection and byte-order comparison |
| `swap_*` helpers, `OSSwapInt32/64` | target byte-order conversion (unused for the little-endian targets the tools accept) |
| `uuid_generate()` | the `LC_UUID` of the emitted kext |
| `<libc.h>` surface, `getprogname()`, `boolean_t`, `vm_offset_t/size_t`, `MAP_FILE`, `mach_vm_round_page()` | everything else |

Layout risk is contained by `_Static_assert`s on every structure size and on
the `section.flags` / `segment_command_64.vmaddr` offsets, and by the output
tests in the testing report.  The port does not change the tools' algorithms:
`kextsymboltool.c` and `setsegname.c` differ only in their include block.

### 5.3 Next blocker: system `install(1)` with BSD flags

`libkern/libkern/Makefile` generates `libkern/version.h` with a literal
`install`:

```make
$(_v)install $(DATA_INSTALL_FLAGS) $< $@
```

`DATA_INSTALL_FLAGS` is `-c -S -m 0644` (BSD `install(1)`; `-S` is a
Darwin/FreeBSD option).  GNU coreutils `install` rejects it:

```text
install: target 'version.h': No such file or directory
```

This is the only rule in the kernel build that calls the system `install`
instead of XNU's own helper.  `makedefs/MakeInc.cmd` already defines
`INSTALL = $(OBJROOT)/SETUP/installfile/installfile`, and that helper now builds
and runs on Linux.  Replacing the literal command with `$(INSTALL)` in that one
rule would use it.  The change is deliberately **not** part of this port: it
edits a kernel build rule, so it belongs in its own reviewable change.

## 6. Eliminated or neutralised by `build.sh`

| Dependency | How |
| --- | --- |
| Hard-coded `/usr/bin/xcrun` | `XCRUN ?=` in `MakeInc.cmd`; every other value supplied by the adapter. |
| Xcode installation paths | Never referenced; toolchain comes from `--toolchain`/`PATH`, SDK from `--sdk`. |
| Apple SDK name resolution (`macosx`, `iphoneos.internal`, …) | Replaced by explicit paths; the shim maps a name only to the configured SDK. |
| `sw_vers` | `HOST_OS_VERSION` supplied; stderr of the probe suppressed. |
| `sysctl` for CPU/RAM (blocking a correct build on Linux) | Values supplied on the make command line, so XNU's parallel-kernel striping still computes. |
| `codesign` on host tools | `/bin/true` on non-Darwin (nothing is signed; no verification is skipped in the kernel build). |
| `plutil` for the kernel version | `RC_DARWIN_KERNEL_VERSION` derived by the adapter from the SDK/KDK plist or the source tag. |
| `EMBEDDED_DEVICE_MAP` | Not needed for the selected targets; XNU guards its use. |
| Hard-coded output locations (`BUILD/obj`, `BUILD/dst`, `BUILD/sym`) | Overridden through `OBJROOT`/`DSTROOT`/`SYMROOT`. |
| Interactive/implicit environment state | All inputs are explicit; resolved values are written to `build/config/`. |

## 7. Class 6 items (partially understood, kept untouched)

| Item | Note |
| --- | --- |
| `KASAN`/`SPTM`/embedded SoC product enumeration via `EMBEDDED_DEVICE_MAP` | Validated as configuration values, but the device-map queries and their outputs were not exercised. |
| `CTF` pipeline (`ctf_insert`/`ctfconvert`/`ctfmerge`) | Tools exist; not exercised. XNU already degrades when `ctfmerge` is absent. |
| `ExclaveKit`/`ExclaveCore` and DriverKit cohorts | Accepted by validation; SDK layout and cohort SDK resolution untested. |
| `libkdd`/`libsyscall` (`xcodebuild`-driven) | Out of scope; they never produce the kernel image. |
| `pax`-based `installsrc` | Not exercised; unused by `build`/`all`. |

## 8. Recommended next steps

1. Change `libkern/libkern/Makefile`'s `install $(DATA_INSTALL_FLAGS)` to
   `$(INSTALL) $(DATA_INSTALL_FLAGS)` so the host-tool layer is used there too
   (see §5.3).  That is the next stage-blocking item.
2. Then run `./build.sh build --target build` again and triage the first
   compilation errors against the SDK (the ravynOS SDK is 10.15-compatible,
   while this checkout is `xnu-12377.1.9`, so header/API drift is expected and
   must be reported honestly rather than papered over).
3. Wire `llvm-libtool-darwin` as a `LIBTOOL` alternative only if it is proven
   to produce identical archives; until then keep Apple's `libtool` from the
   ravynOS toolchain.
4. Ask upstream whether `HOST_SDKROOT` should default to the target SDK
   (XNU's current intent, since host tools `#include <libc.h>`) or to a
   dedicated host SDK, so that cross builds are unambiguous.
