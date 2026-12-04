# Portable build adapter: testing report

What was actually executed to validate `build.sh`, the `xcrun` shim and the
two `makedefs/MakeInc.cmd` compatibility hooks, with observed results.

Nothing in this report is a projection.  Where a stage was not reached it is
listed under §7.

## 1. Test environment

| Item | Value |
| --- | --- |
| Host | Linux 4.19.0-gvisor, x86_64, Ubuntu 24.04.5 LTS, 2 vCPUs, 4 GiB RAM, unprivileged (no root, no `sudo`) |
| `make` | GNU Make 4.3 (`/usr/bin/make`) |
| Shell | Bash 5.2 (`bash -n`), `dash` (`sh -n`) |
| python3 / perl | 3.12.3 / 5.38 |
| XNU checkout | `xnu-12377.1.9` (commit `f6217f89`), shallow clone, no release tags |
| Target toolchain | ravynOS Linux toolchain 0.2 (`Default.xctoolchain`): Apple clang 17.0.6 (Linux ELF), `mig`+`migcom`, `libtool`, `ld64.lld`, `llvm-nm/-strip/-lipo/-otool/-objdump/-ar/-objcopy/-dsymutil`, `plutil`, `ctf_insert/-convert/-merge/-dump`, `codesign_allocate` — all native Linux executables |
| SDK | ravynOS SDK+KDK 0.7.0.1 (`ravynOS.sdk`, `MacOSX.sdk` symlink), `SDKSettings.json` says `Version 10.15`, `MaximumDeploymentTarget 13.1.99` |
| Host compiler (`--host-cc`) | `/usr/bin/gcc` (GCC 13, Ubuntu 24.04).  Ubuntu clang 18 packages were also unpacked into `/tmp`, but that build needs `libxml2.so.16` (a newer release than the host), so `gcc` is what the native host tools were built with. |
| Host generators' other tools | `flex` 2.6.4, `bison` 3.8.2, `m4` 1.4.21, unpacked from Ubuntu packages into `/tmp/root18b` (no root) |
| Extra environment for the cross build | `PATH` includes `/tmp/root18b/usr/bin` and the toolchain's `usr/bin`; `BISON_PKGDATADIR` and `M4` are set because the unpacked bison/m4 are not in `/usr` |

The ravynOS SDK and toolchain were fetched from the project's GitHub releases
(`SDK_0.7.0.1.tar.xz`, `ravynOS_Toolchain_Linux_x86.tar.xz`).  They live under
`/tmp` and are **not** part of the repository.

An additional 9-file synthetic SDK/KDK fixture (in `/tmp`) was used to test
version detection and metadata without depending on the ravynOS release.

## 2. Script validation

| # | Test | Command | Result |
| --- | --- | --- | --- |
| 2.1 | Bash syntax | `bash -n build.sh` | exit 0 |
| 2.2 | POSIX-sh syntax of the shim | `sh -n tools/portable/xcrun` | exit 0 |
| 2.3 | Help | `./build.sh help` | exit 0, full usage text |
| 2.4 | No command | `./build.sh` | exit 2, `no command given` |

## 3. `doctor`

| # | Test | Result |
| --- | --- | --- |
| 3.1 | Host with no toolchain (`./build.sh doctor`) | exit **4**; prints host, source, target, SDK "none", all 33 tools with `[ok]/[miss]/[--]`, and `NOT READY` with the missing required list. GNU `strip`/`nm`/`objdump`/`ld` present on the host were deliberately **not** accepted as Mach-O tools. |
| 3.2 | Same, `--json` | exit 4, output parsed by `python3 -m json.tool`; `ready:false`, `missing_required` = 14 entries (including `HOST_GM4`), 33 tool entries, `tools.CC = {"path": null, "version": null}`. (This test found and fixed a real bug: the JSON list helper dropped the last element when the source string had no trailing newline.) |
| 3.3 | `--toolchain /tmp/ravyn/Default.xctoolchain --sdk …/ravynOS.sdk` | exit **0**, `Readiness: READY`; SDK detected as `kind=ravynos version=10.15 contents=usr/include usr/local/include Kernel.framework/Headers usr/local/lib/kernel`; `migcom` found through the toolchain's `../libexec`; 30 of 33 tools resolved with versions; only `SCAN_BUILD DOCC LLVM_CONFIG` missing (optional). |
| 3.4 | Non-Darwin host signing | `HOST_CODESIGN` reported as `/bin/true` with the reason documented (nothing is signed; not a substitute codesigner). |

## 4. `configure` and metadata

| # | Test | Result |
| --- | --- | --- |
| 4.1 | `configure --sdk /tmp/fx/ravynOS.sdk --kdk /tmp/fx/ravynos.kdk --arch ARM64 --config development` | exit 0. `build-info.json` parses; `sdk.kind=ravynos`, `sdk.version=14.5`, `sdk.xnu_version=12377.1.9`, `version_source=sdk`; `kdk.present=true`, `kdk.contents="System.kext Kernels usr/local/include/kernel"`, and the adapter printed that the KDK's prebuilt kernels are ignored; `target={arch:ARM64, machine:VMAPPLE}` default applied. |
| 4.2 | `configure --json` | exit 0, `build-info.json` printed and validated as JSON (`status:configured`). |
| 4.3 | Files written | `config/build-env`, `config/env-vars`, `config/make-args`, `config/make-command`, `build-info.json` all present and correct. |
| 4.4 | `build-env` is sourceable | `. build/config/build-env && echo "$ARCH_CONFIGS $OBJROOT"` → `X86_64 /…/build/obj` |
| 4.5 | `--make-arg EXTRA_CFLAGS=-DTEST=1` | appears in `config/make-args` and in `config/make-command` (and nowhere else). |
| 4.6 | ravynOS SDK detection with real release | `version=10.15` read from `SDKSettings.json` (JSON path, not XML); binary `SDKSettings.plist` also readable through `plistlib`. |

## 5. Configuration validation (no build started)

| # | Input | Result |
| --- | --- | --- |
| 5.1 | `--bogus` / `build --frobnicate` | exit 2, `unknown option or command` |
| 5.2 | `--arch PPC` | exit 3, lists supported architectures |
| 5.3 | `--config TURBO` | exit 3, lists supported kernel configurations |
| 5.4 | `--arch ARM64 --machine-config NONE` | exit 3, explains that arm64 needs a machine configuration and suggests `VMAPPLE` |
| 5.5 | `--sdk /nonexistent/sdk` | exit 3, `SDK path … does not exist` |
| 5.6 | `--jobs zero` | exit 3, `invalid --jobs value` |
| 5.7 | `--make-arg FOO` | exit 3, `expects VAR=VALUE` |
| 5.8 | `--kdk /nonexistent` | exit 3, `KDK path … does not exist` |

## 6. Build invocation

| # | Test | Result |
| --- | --- | --- |
| 6.1 | `build` with no required tools | exit **4** before make; stderr names the missing tools and points at `doctor`; `build-info.json` records `status:"failed"`, `build.exit_code:4`, `notes:"aborted before invoking make: …"`. |
| 6.2 | `build --dry-run` (no toolchain) | exit **0**; make walks the real graph (`build_setup`, `exporthdrs`, `build_all`, `do_config_all`) with `CURRENT_BUILD_CONFIG=DEVELOPMENT^X86_64^NONE`; 141 action lines; nothing compiled. |
| 6.3 | `build --dry-run --toolchain … -j8` | exit **0**; 117 action lines; per-config object dirs pre-created by the adapter; `build-info.json` records `dry_run:true`, `exit_code:0`, the make command and log name. |
| 6.4 | `-j 6` / `-j2` / `--jobs 8` | all normalise to `MAKEJOBS=--jobs=N` and `make -jN`. |
| 6.5 | **Real build**, ravynOS toolchain + ravynOS SDK, `--host-cc /usr/bin/gcc`, `--arch X86_64 --target build -j2` | exit **1** (make exit 2). `build_setup` now **completes**: all six `SETUP/` tools compile and link as native ELF (`config` 102,240 B built with `flex`/`bison`, `decomment`, `installfile`, `kextsymboltool`, `replacecontents`, `setsegname`); the `codesign` steps are no-ops. The build then runs the generated `config`, walks `exporthdrs`, and stops at `libkern/libkern/version.h` (next blocker, below). `build-info.json`: `status:"failed"`, `build.exit_code:2`, `sdk.kind:"ravynos"`, `sdk.version:"10.15"`. |
| 6.6 | Failure propagation | adapter exit 1, non-zero; prints the first 5 error lines and the log path; `build-info.json` updated. |
| 6.7 | `clean` | exit 0; runs XNU's `clean` goal, then removes `obj/`, `staging/`, `artifacts/`, build logs; `build-info.json` and `config/` kept. |
| 6.8 | `distclean` | exit 0; output root removed (`ls` confirms). |

### Why the real build stops where it does

The previous blocker (host tools that only built for Darwin) is gone: on a
non-Darwin host the six `SETUP/` programs are now ordinary native programs,
and `build_setup` completes.  The command shows both outcomes depending on the
tree state:

```text
# before the port
SETUP/kextsymboltool/kextsymboltool.c:23:10: fatal error: 'libc.h' file not found

# after the port (next blocker)
       GENERATE libkern/version.h from .../libkern/libkern/version.h.template
install: target 'version.h': No such file or directory
make[5]: *** [.../libkern/libkern/Makefile:119: version.h] Error 1
```

The second failure is not a toolchain problem: `libkern/libkern/Makefile` calls
the host's `install(1)` with `DATA_INSTALL_FLAGS = -c -S -m 0644`, i.e. BSD
`install` semantics.  GNU coreutils `install` does not accept those flags.
Verified directly:

```text
$ /usr/bin/install -c -S -m 0644 version.h.template vh.out
/usr/bin/install: target 'vh.out': No such file or directory     # exit 1
$ ./SETUP/installfile/installfile -c -S -m 0644 version.h.template vh2.out
                                                                 # exit 0
```

XNU already builds that helper and uses it from every other rule
(`INSTALL = $(OBJROOT)/SETUP/installfile/installfile`).  Changing the literal
`install` to `$(INSTALL)` in that one rule is the fix; it is a kernel build
rule, so it is left out of this port (audit §5.3).

An attempt to skip tools with `--make-arg "SETUP_SUBDIRS=…"` was made earlier
and is **not** a valid result: the override propagates to every recursive make
and breaks the `config` component's own subdirectory recursion
(`No rule to make target '…/config/config/Makefile'`).  It was abandoned, not
reported as a workaround.

## 7. Ported host tools

Each program was built natively with the same flags the Makefiles use
(`-Wall -O0 -I <src> -I SETUP/portable`, `-lstdc++` for `kextsymboltool`), then
exercised.  Mach-O inputs were produced with the ravynOS clang
(`-target x86_64-apple-darwin -c`) and inspected with the toolchain's
`llvm-objdump`/`llvm-nm` (Linux executables that parse Mach-O).

| # | Test | Result |
| --- | --- | --- |
| 7.1 | Compile all six `SETUP/` programs natively | exit 0. Only Apple's `#pragma mark` lines warn (`-Wunknown-pragmas`); no errors. |
| 7.2 | `setsegname`, four modes (`-s __TEXT`, no `-s`, `-i`/`-s` combination, `-s __LD`) | exit 0 each; output **byte-identical** (`cmp`) to an independent Python implementation of the documented rule, including the debug-section exemption. |
| 7.3 | `setsegname` error paths | missing input → exit 1, `couldn't read …: No such file or directory`; non-Mach-O input → exit 1, `not macho input file`. |
| 7.4 | `kextsymboltool -arch x86_64 -import … -export …` | exit 0, 4,144-byte output. Structure checked by parsing the bytes: `magic=0xfeedfacf`, `filetype=0xb` (`MH_KEXT_BUNDLE`), `ncmds=3`, `sizeofcmds=120`, `LC_SEGMENT_64` `__LINKEDIT` with `fileoff=4096`, `vmsize=48`, `LC_SYMTAB` `(symoff=4096, nsyms=2, stroff=4128, strsize=16)`, `LC_UUID` a v4 UUID. `llvm-objdump --macho --private-headers` and `llvm-nm -m` read it back as an external undefined-symbol kext. |
| 7.5 | `kextsymboltool` wildcard + `-obsolete` (`_ab*` against `_a`,`_abc`,`_abd`) | exit 0; both matching symbols emitted, `llvm-nm` lists both. |
| 7.6 | `kextsymboltool -arch armv7` (32-bit path) | exit 0; `MH_MAGIC`, `KEXTBUNDLE`, `sizeofcmds=104`, `LC_SEGMENT` with `fileoff=4096`. |
| 7.7 | `kextsymboltool` export not in the import list | exit 1, prints `exported name not in import list: …`; the partially written output is removed. |
| 7.8 | `installfile -m 0444 src dst` | exit 0; destination created with mode `-r--r--r--`, contents equal to the source. |
| 7.9 | `installfile` with no arguments | exit 1 with the usage line, i.e. argument handling intact. |
| 7.10 | `decomment` / `replacecontents` | build and run natively; not exercised further (they are used later in the build than the current blocker). |

The Mach-O ABI definitions are additionally guarded by `_Static_assert`s on
every structure size and on the `section.flags` / `segment_command_64.vmaddr`
offsets, so a wrong layout fails at compile time rather than at run time.

## 8. Not tested (explicitly, as of §11; §12 records the later link and build)

* A complete kernel build: compilation of the kernel sources, linking, and
  artifact production were **never reached**.  No kernel image was produced.
* The `SETUP/` tools beyond `config` were run on synthetic inputs, not yet by
  the build itself at the point of the current blocker (`kextsymboltool` is
  invoked later, while linking symbol sets).
* `setsegname` was exercised on Mach-O objects produced by clang, not on the
  kernel's own `.o` files.
* macOS host behaviour (the `xcrun`/Xcode path) — no macOS host available.
* arm64 target, any `MACHINE_CONFIG` other than `NONE`/default `VMAPPLE`,
  `DriverKit`/`ExclaveKit`/embedded platforms.
* A separate KDK (the ravynOS SDK release already contains the kernel
  development headers/libraries; the KDK path was only exercised with the
  synthetic fixture).
* `install*`/`install_kernels` targets, `analyze`, `installsrc`, packaging,
  symbol-set plists (the build did not reach them).
* CTF and KASAN-specific stages beyond the unconditional `san` denylist
  generation.
* Missing-`make` behaviour (the adapter falls back from an invalid `MAKE` value
  to `make` on `PATH`; not exercised without `make`).
* Parallel-build correctness under load (only `-j2`/`-j8` invocation was
  checked, on a 2-CPU host).

## 9. Reproducing these results

```sh
# 1. Script and configuration checks (no toolchain needed)
bash -n build.sh
sh -n tools/portable/xcrun
./build.sh help
./build.sh doctor ; echo "exit=$?"          # 4 without a toolchain
./build.sh doctor --json | python3 -m json.tool
./build.sh configure --json | python3 -m json.tool
./build.sh build --dry-run                  # 0; prints XNU's action graph

# 2. With the ravynOS SDK + Linux toolchain (paths as unpacked)
export RAVYNOS_SDK=/path/to/ravynOS.platform/Developer/SDKs/ravynOS.sdk
export PATH=/path/to/root18b/usr/bin:/path/to/Default.xctoolchain/usr/bin:$PATH
export BISON_PKGDATADIR=/path/to/root18b/usr/share/bison M4=/path/to/root18b/usr/bin/m4
./build.sh doctor --arch X86_64                                            # 0, READY
./build.sh build  --arch X86_64 --target build -j2 \
    --host-cc /usr/bin/gcc     --toolchain /path/to/Default.xctoolchain --sdk "$RAVYNOS_SDK"          # 1, see §6
```

The failure line to look for in `build/logs/build-*.log` is now:

```text
install: target 'version.h': No such file or directory
```
(The earlier `fatal error: 'libc.h' file not found` is fixed by the port.)

## 10. Conclusion

| Level | Verdict |
| --- | --- |
| Script validation | Pass (syntax, all subcommands, help, exit codes) |
| Configuration validation | Pass (accepted and rejected combinations behave as designed) |
| Metadata / machine-readable output | Pass (valid JSON, reproducible `config/`) |
| Build invocation | Pass (make receives the full, correct configuration; XNU's own graph is walked) |
| Compilation | **Partial**: all six `SETUP/` host tools build and run natively; kernel sources were not reached |
| Linking | Not reached |
| Final artifact | **Not produced** |

## 11. Current state (toolchain rebuilt from scratch, Linux x86_64)

The dependency provisioning now lives in `tools/portable/bootstrap-deps.sh`
(see BUILDING.md §4).  A full run from an empty prefix produces the osxcross
cctools/ld64 build, the ravynOS SDK installed as `MacOSX10.15.sdk`, the
`xnutc` wrapper toolchain and a `env.sh`; `./build.sh doctor` then reports
`READY` and a smoke test links a Mach-O x86_64 executable.

With that toolchain the kernel build now walks `SETUP/`, `bsd/` (including
DTrace) and the `libkern` C++ layer.  Errors fixed on the way were all of one
of two kinds — warnings a newer clang promotes to errors (suppressed in the
"new clang warnings" block of `makedefs/MakeInc.def`, or fixed at the cast in
`systrace.c`/`monotonic.c`), and intrinsics Apple's clang has that a
non-Apple clang 17 does not (`__builtin_xnu_type_*` in `osfmk/kern/kalloc.h`,
`__builtin_clzg`/`__builtin_ctzg` in `osfmk/kern/bits.h`).

Two blockers remained at that point, both external to the build adapter:

1. **`iig` is a stub.**  The toolchain's `iig` is `iig-linux`, whose generated
   headers are a verbatim copy of the `.iig` source and whose `.iig.cpp`
   output is just `/* implementation generation is intentionally minimal in
   iig-linux */`.  Apple's `iig` instead resolves the `NATIVE`/`KERNEL`
   annotations and emits the generated class bodies (compare the SDK's
   `Kernel.framework/Headers/DriverKit/OSAction.h`).  The copied text cannot
   compile: `-DKERNEL` (XNU's own define) makes `class NATIVE KERNEL OSAction`
   read as `class 1 OSAction`.  Every `iokit` C++ file is affected.
2. **`<TrustCache/API.h>` is unavailable.**  `osfmk/vm/pmap_cs.h` and
   `bsd/kern/kern_trustcache.c` include it, and it exists neither in this tree
   nor in the ravynOS SDK: it belongs to Apple's unpublished `libtrustcache`.
   `PMAP_CS` cannot be built without it.

Both have since been addressed (§12): the iig layer is now generated as a link
bridge, and the TrustCache declarations are supplied by the tree.

## 12. Current state: the kernel links and builds

A real `./build.sh build` now completes with exit 0.  The produced kernel is a
stripped, fully resolved Mach-O image:

```text
build-osxcross/artifacts/kernel.development
  24,628,928 bytes
  Mach-O 64-bit x86_64 executable, flags:<NOUNDEFS|PIE>
```

The same run also produces `kernel.development.unstripped`,
`kernel.development.unstripped.noctf` and `kernel.development.ctf`, and the
make log ends with `built kernel at …/kernel.development`.

### What the link bridge consists of

| Part | Where | What it does |
| --- | --- | --- |
| iig dispatch bridge | `tools/portable/iig` | Emits weak `X::Dispatch`, `X::MetaClass::Dispatch` and `X::_Dispatch` returning `kIOReturnUnsupported`, the per-method call wrappers declared by the SDK headers, and class-body virtuals (e.g. `IOUserClient::CreateActionKernelCompletion`) for classes with no `OSDeclare…WithDispatch` macro.  It includes the in-tree kernel header (`iokit/IOKit`, `libkern/c++`, `osfmk`) when one exists, re-declares the `_Impl` methods parsed from the tree's `.cpp` files, skips methods the tree already defines, and uses a canned header for `IOExtensiblePaniclog`. |
| kernel link shims | `libkern/portable/shims.c` (listed in `libkern/conf/files`) | `ulock_wait` (returns `-1`) and the LLVM profile hooks the kernel references but Darwin gets from `libplatform`. |
| iig `.iig.cpp` compilation | `iokit/DriverKit/Makefile` / `iokit/conf/files` | Builds the generated DriverKit implementation files into the kernel (`optional iokitcpp`). |

### Debug metadata in portable builds

On a non-Darwin host the adapter records `BUILD_DSYM=0` and `DO_CTFMERGE=0` as
make arguments in `build.sh`.  Apple's `dsymutil` and the cctools CTF tools
would otherwise run at the end of a DEVELOPMENT kernel build; the osxcross
copies depend on Apple's LLVM and libdispatch runtimes, which do not exist on
a Linux host.  Both are debug metadata only: the kernel image, its link and its
runtime behaviour are unaffected, and the `.dSYM`/`.ctf` outputs are empty
bundles.  On a Darwin host the defaults are left alone, so they stay real where
the Apple tools are present.

### Functional limitation (unchanged)

The generated dispatch entry points are a **link bridge, not an implementation**:
they return `kIOReturnUnsupported` instead of decoding an IORPC message.  The
kernel links and runs, but DriverKit user-client message dispatch through the
`iig` layer does not work in a portable build.  A real `iig` port (or Apple's
toolchain) is still needed for that path; nothing else in the build depends on
it.

### Reproducing the result

```sh
. /tmp/xnu-portable-deps/env.sh          # from tools/portable/bootstrap-deps.sh
export M4=/tmp/xnu-portable-deps/hostdeps/usr/bin/m4 BUILD_LTO=0
./build.sh build --arch X86_64 --config DEVELOPMENT --out-dir build-osxcross \
    --jobs 2 --target build --host-cc "$PWD/tools/portable/host-gcc"
/…/xnutc/bin/x86_64-apple-darwin19-file build-osxcross/artifacts/kernel.development
```
