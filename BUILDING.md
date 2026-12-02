# Building XNU with the portable build adapter

`./build.sh` is a **build orchestration adapter** for the XNU source tree.  It
does not replace XNU's build system: it discovers the host, resolves a
toolchain, validates a target configuration and then invokes XNU's existing
make-based build (`Makefile` + `makedefs/MakeInc.*`) with explicit inputs.

```text
                OSBuild (future)
                      |
                      v
             XNU Build Interface      <- ./build.sh configure|build|doctor ...
                      |
                      v
             Portable Build Script    <- build.sh
                      |
           +----------+----------+
           |          |          |
           v          v          v
        Toolchain  Configuration  Environment
           |          |          |
           +----------+----------+
                      |
                      v
              Existing XNU Build      <- Makefile, makedefs/*, SETUP/*, config/*
                      |
                      v
                 Kernel Image
```

XNU remains responsible for compilation, linking and every build rule.  The
adapter is responsible for making those rules reachable with a non-Apple
toolchain, a documented configuration, and predictable inputs and outputs.

---

## 1. Status

| Component | State |
| --- | --- |
| Adapter (`build.sh`) | Complete: `configure`, `build`, `clean`, `distclean`, `doctor`, `help`, JSON output, `build-info.json`. |
| XNU makefiles | Two minimal portability hooks (see §12). No build rules were rewritten. |
| Configuration / tool discovery on Linux | Verified (see `doc/building/portable-build-testing.md`). |
| Full kernel build from Linux | **Not yet possible.** The `SETUP/` host tools now build and run natively (they were the previous blocker); the build now proceeds through setup and `exporthdrs` and stops at the system `install(1)` invocation in `libkern/libkern/Makefile`. See §11. |
| Full kernel build from macOS with a public SDK | Expected to work exactly as before (the adapter falls back to `xcrun` and Apple's own tool discovery). Not exercised in this workspace. |

Do not read "the script exited 0" as "the kernel built": §11 and the testing
report state exactly which stages have been reached.

---

## 2. Supported hosts and targets

### Hosts

| Host | `configure`/`doctor`/`clean` | Kernel build |
| --- | --- | --- |
| macOS (Darwin) | Yes | Yes, using the system `xcrun`/Xcode toolchain (unchanged behaviour) |
| Linux x86\_64 | Yes | Builds and runs all of XNU's `SETUP/` host tools natively, then stops at the system `install(1)` call in `libkern/libkern/Makefile` (§11.2) |
| Other Unix | Best effort | Unverified |

The adapter is Bash (arrays and `PIPESTATUS`), needs `sed`, `awk`, `grep`,
`find`, `git` (optional, for metadata) and `python3` (optional, for binary/JSON
plist reading).  It avoids GNU-specific flags where a POSIX form exists so that
macOS's Bash 3.2 can run it.

### Target architectures, platforms, configurations

Values are validated before make is started; an unsupported combination is
rejected with exit code 3 rather than passed through.

* Architectures (`--arch`): `X86_64`, `X86_64H`, `ARM64`
  (from `SUPPORTED_ARCH_CONFIGS` in `makedefs/MakeInc.def`).
* Kernel configurations (`--config`/`--variant`, comma or space separated):
  `RELEASE`, `DEVELOPMENT`, `DEBUG`, `PROFILE`, `KASAN`, `SPTM`
  (from `SUPPORTED_KERNEL_CONFIGS`).
* Platform (`--platform`): default `MacOSX`; the other values XNU knows
  (`DriverKit`, `ExclaveKit`, `ExclaveCore`, the embedded and simulator
  platforms) are accepted but need an Apple SDK/KDK and are untested here.
* Machine (SoC) configuration (`--machine-config`): x86 defaults to `NONE`;
  **arm64 defaults to `VMAPPLE`** because `makedefs/MakeInc.def` only allows
  `NONE` for arm64 in the simulator/host variants (`RC_ProjectName` containing
  `_Sim`/`_host`).  `--machine-config NONE --arch ARM64` is therefore rejected
  with an explanatory error.

### SDK/KDK

* `--sdk PATH` (or `RAVYNOS_SDK` / `XNU_SDK` / `SDKROOT`): the Darwin-targeting
  sysroot.  The preferred environment is the ravynOS SDK.
* `--kdk PATH` (or `RAVYNOS_KDK` / `XNU_KDK` / `KDKROOT`): optional kernel
  development resources.  A KDK is only used by XNU for include/library paths
  and version metadata; prebuilt kernels inside it are never used as a build
  output (the adapter says so when it sees them).
* `--sdk-version V`: overrides the deployment target (XNU's `SDKVERSION`, used
  for `-mmacosx-version-min`/`-mtvos-version-min`/...).
* `--host-cc PATH` (or `XNU_HOST_CC`): compiler for the `SETUP/` host
  generators.  It must produce binaries that run on the host.  With a Darwin
  cross-toolchain on Linux, point this at a native compiler.

Nothing assumes an Xcode installation path.  `xcrun` is only consulted when the
adapter is running on Darwin and no explicit tool was supplied.

---

## 3. Quick start

### macOS, existing behaviour

```sh
./build.sh doctor
./build.sh build --arch X86_64 --config DEVELOPMENT
```

Uses `xcrun` to find the SDK and tools exactly like XNU does today.

### Linux with the ravynOS SDK + ravynOS Linux toolchain

The ravynOS project publishes both (see §4):

```sh
export RAVYNOS_SDK=/path/to/ravynOS.platform/Developer/SDKs/ravynOS.sdk
export XNU_TOOLCHAIN=/path/to/Default.xctoolchain
export XNU_HOST_CC=/path/to/native/clang

./build.sh doctor --arch X86_64
./build.sh build  --arch X86_64 --config DEVELOPMENT
```

### With an arbitrary LLVM + SDK

```sh
./build.sh configure \
    --toolchain /opt/llvm-18/bin \
    --sdk       /opt/MySDK.sdk \
    --kdk       /opt/MyKDK \
    --arch      ARM64 \
    --config    DEVELOPMENT \
    --out-dir   build
```

---

## 4. Toolchain setup

### ravynOS SDK and KDK (preferred)

* SDK/KDK release: <https://github.com/ravynsoft/ravynos/releases> (asset
  `SDK_<version>.tar.xz`).  It unpacks to
  `ravynOS.platform/Developer/SDKs/ravynOS.sdk` (with `MacOSX.sdk` as a
  symlink), and contains `usr/include`, `usr/local/include/kernel`,
  `Kernel.framework`, `usr/local/lib/kernel` and the framework/IOKit private
  headers used by kernel extensions.
* Toolchain release: asset `ravynOS_Toolchain_Linux_x86.tar.xz`.  It unpacks to
  `Default.xctoolchain`, whose `usr/bin` holds a Linux-hosted Apple clang 17
  plus `mig`/`migcom`, `libtool`, `ld64.lld`, `llvm-*`, `plutil`, `ctf*`,
  `dsymutil` and `codesign_allocate` — all native Linux executables.  Point
  `--toolchain` at the `.xctoolchain` directory: the adapter looks in `bin`,
  `usr/bin` and a sibling `libexec` (where `migcom` lives).

#### Bootstrapping it all on Linux

`tools/portable/bootstrap-deps.sh` provisions everything described above on a
Debian/Ubuntu host without root, into one prefix (default
`${TMPDIR:-/tmp}/xnu-portable-deps`):

```sh
tools/portable/bootstrap-deps.sh --prefix /tmp/xnu-deps --jobs 2
. /tmp/xnu-deps/env.sh
./build.sh build --arch X86_64 --config DEVELOPMENT --out-dir build-osxcross
```

It downloads the ravynOS SDK and Linux toolchain, extracts the host tools it
needs (`bison`, `flex`, `m4`, `tcsh`, `patch`, and the libxml2/libssl/zlib/icu
and lzma/bz2 development files) out of the distribution's packages with
`apt-get download` + `dpkg-deb -x`, installs `cmake` into a private
virtualenv, builds osxcross (cctools + ld64, stable flavour) and installs the
ravynOS SDK into it as `MacOSX10.15.sdk`.

Two details there are load-bearing, not cosmetic:

* the SDK is installed under a macOS SDK name because clang takes the sysroot
  platform from the directory name — pointed at `ravynOS.sdk` it infers
  platform `ravynOS` and fails with `-Werror,-Wincompatible-sysroot`;
* `<prefix>/xnutc/bin` is a wrapper directory, not a toolchain: `clang`
  forwards to osxcross with `-B` pointing there so the Darwin `ld` and
  `libtool` are found, and `mig` exports the `MIGCOM` that `build.sh`
  requires.  That directory, not the ravynOS `.xctoolchain`, is what
  `--toolchain`/`XNU_TOOLCHAIN` should name for a kernel build.

Stages are stamped and resumable (`--phase NAME`, `--force`), so an
interrupted run continues where it stopped.  The prefix is build output: keep
it out of the repository.

The adapter detects:

| Value | Source |
| --- | --- |
| SDK deployment target (`SDKVERSION`) | `SDKSettings.json` (`DefaultDeploymentTarget`, then `Version`), else `SDKSettings.plist` `Version`, else `SystemVersion.plist` |
| Kernel version stamp (`RC_DARWIN_KERNEL_VERSION`) | `System/Library/Extensions/System.kext/Info.plist` `CFBundleVersion` in the SDK or KDK, else the `xnu-<version>` tag/commit subject of the checkout |
| SDK kind | path heuristics (`ravynos`, `apple`, `custom`) |
| SDK/KDK contents | presence of `usr/include`, `Kernel.framework`, `usr/local/lib/kernel`, `System.kext`, `System/Library/Kernels`, … |

Anything missing is reported by `doctor`, never silently replaced.  If no
SDK/KDK version metadata exists, the adapter warns and stamps the source
revision's `xnu-<version>` instead; pass `--make-arg
RC_DARWIN_KERNEL_VERSION=<ver>` or set `RC_DARWIN_KERNEL_VERSION` to override.

### Generic LLVM

Tools are searched in this order: an explicit flag/environment value, then
`<toolchain>/bin`, `<toolchain>/usr/bin`, `<toolchain>/../libexec`, then `PATH`,
then (Darwin only) `xcrun --find`.  LLVM's prefixed names are preferred
(`llvm-nm`, `llvm-strip`, `llvm-lipo`, `llvm-otool`, `llvm-dsymutil`,
`llvm-objdump`, `llvm-ar`, `ld64.lld`/`ld.lld`).  Bare Mach-O tool names
(`nm`, `strip`, `otool`, …) are only accepted on Darwin or inside an explicit
`--toolchain`, so a distro's GNU tools are never mistaken for Apple's.

The required set for a normal kernel build is: `clang`, `clang++`, `mig`,
`migcom`, `libtool`, `nm`, `strip`, `dsymutil`, `unifdef`, `plutil`, plus the
host generators' compiler and `flex`, `bison`, `m4`.  `iig`, `lipo`,
`llvm-config`, `scan-build`, `docc` and the CTF tools are optional.

---

## 5. Commands and options

```text
./build.sh configure     Validate the configuration; write build metadata.
./build.sh build         Configure implicitly, then run XNU's make build.
./build.sh clean         Remove obj/staging/artifacts/logs, keep metadata.
./build.sh distclean     Remove the whole output directory.
./build.sh doctor        Report host, tools, SDK/KDK and readiness.
./build.sh help          Usage.
```

Options: `--arch`, `--platform`, `--config`/`--variant`, `--machine-config`,
`--toolchain`, `--sdk`, `--kdk`, `--sdk-version`, `--jobs` (`-jN` also works),
`--out-dir`, `--target`, `--make-arg VAR=VALUE` (repeatable), `--host-cc`,
`--cc`, `--cxx`, `--ld`, `--ar`, `--nm`, `--strip`, `--objcopy`, `--objdump`,
`--llvm-config`, `--xcrun`, `--verbose`, `--dry-run`, `--json`, `-h`.

Environment variables (all overridden by flags): `XNU_ARCH`, `XNU_PLATFORM`,
`XNU_KERNEL_CONFIG`, `XNU_MACHINE_CONFIG`, `XNU_TOOLCHAIN`, `XNU_SDK`,
`XNU_KDK`, `XNU_SDK_VERSION`, `XNU_DEPLOYMENT_TARGET`, `XNU_JOBS`,
`XNU_OUT_DIR`, `XNU_TARGET`, `XNU_MAKE_ARGS`, `XNU_HOST_CC`, `XNU_XCRUN`,
`XNU_VERBOSE`, `RAVYNOS_SDK`, `RAVYNOS_KDK`, `SDKROOT`, `KDKROOT`, `CC`, `CXX`,
`LD`, `AR`, `NM`, `STRIP`, `OBJCOPY`, `OBJDUMP`, `LLVM_CONFIG`, `XCRUN`,
`MAKE`.

Exit codes: `0` success, `1` build failed (make returned nonzero), `2` usage
error, `3` configuration validation error, `4` missing required toolchain or
build dependency.  `doctor` exits 4 when the target cannot be built and 0
otherwise (optional tools missing do not fail it).

`--json` makes `configure` print its `build-info.json` document and `doctor`
print a JSON report — both stable enough to parse.

`--dry-run` passes `-n` to make, so the whole XNU action graph is printed
without compiling.  It does not require the full toolchain (it warns instead),
and it pre-creates the per-configuration object directories that `make -n`
cannot create itself.

---

## 6. How the configuration reaches XNU

No makefile rewrite was needed.  XNU's fragments already honour values that
appear in the environment (they test `$(origin VAR)`) and a few values must win
over the makefiles' own unconditional assignments.  The adapter therefore uses
two channels:

| Channel | Variables | Why |
| --- | --- | --- |
| `env(1)` for the make process | `SRCROOT`, `OBJROOT`, `SYMROOT`, `DSTROOT`, `SDKROOT(_RESOLVED)`, `SDKVERSION`, `PLATFORM`, `PLATFORMPATH`, `KDKROOT`, `RC_DARWIN_KERNEL_VERSION`, `ARCH_CONFIGS`, `KERNEL_CONFIGS`, `MACHINE_CONFIGS`, `HOST_SDKROOT(_RESOLVED)`, `HOST_OS_VERSION`, `CC`, `CXX`, `MIG`, `MIGCOM`, …, `XCRUN` | `makedefs/MakeInc.cmd` reads these with `origin` checks, so an explicit value suppresses tool discovery without patching the fragment |
| make command line | `MAKEJOBS`, `MEMORY_SIZE`, `SYSCTL_HW_LOGICALCPU`, `SYSCTL_HW_PHYSICALCPU`, plus `--make-arg` values | XNU assigns these unconditionally (`:=`) and reads two of them from `sysctl`, which does not exist outside Darwin |

The resulting command is, in essence:

```sh
env <resolved configuration and tools> \
  make -C <srcroot> -r -j<jobs> MAKEJOBS=--jobs=<jobs> MEMORY_SIZE=... \
       SYSCTL_HW_LOGICALCPU=... SYSCTL_HW_PHYSICALCPU=... <target>
```

`<target>` defaults to `all` (XNU's kernel + post-processing target) and can be
any XNU goal (`build`, `setup`, `exporthdrs`, `install_kernels`, …) via
`--target`.

`LD` is *not* exported unless you name it: XNU defines `LD = $(KC++) -nostdlib`
and linking goes through the C++ driver, so exporting an auto-detected linker
would change behaviour.  It is still reported by `doctor`.

On non-Darwin hosts the adapter also points `XCRUN` at
`tools/portable/xcrun`, a small POSIX-sh shim implementing the subset of
`xcrun`'s interface that the makefiles use (`-sdk … -show-sdk-path`,
`-show-sdk-version`, `-show-sdk-platform-path`, `-find TOOL`).  It answers from
`XNU_SHIM_*` variables and never invents a tool: an unfindable tool produces no
output and a nonzero exit, exactly like `xcrun`.

---

## 7. Output layout

`--out-dir` (default `<src>/build`) is the single output root:

```text
build/
├── build-info.json        machine-readable build description (§8)
├── config/
│   ├── build-env          sourceable resolved environment
│   ├── env-vars           VAR=VALUE list passed to make's environment
│   ├── make-args          VAR=VALUE list passed on the make command line
│   └── make-command       the make command, for inspection
├── obj/                   OBJROOT (XNU's per-configuration object trees)
├── staging/
│   ├── dst/               DSTROOT (install layout)
│   └── sym/               SYMROOT (.dSYM bundles, installer metadata)
├── logs/                  timestamped build logs (stdout+stderr)
└── artifacts/             kernel images copied out of the build
```

XNU's own object layout inside `obj/` is preserved, e.g.
`obj/DEVELOPMENT_X86_64/...` or `obj/DEVELOPMENT_ARM64_VMAPPLE/...`
(`<KERNEL>_<ARCH>[_<MACHINE>]`).  The adapter pre-creates these directories,
which is harmless for a real build and required for `--dry-run`.

`clean` runs XNU's own `clean` goal (best effort) and then removes
`obj/`, `staging/`, `artifacts/` and build logs; `build-info.json` and
`config/` are kept.  `distclean` removes the output root.

---

## 8. Build metadata (`build-info.json`)

Written by `configure`, `build` and `clean`.  Selected fields:

```json
{
  "schema_version": 1,
  "status": "configured | built | failed",
  "adapter":  { "name": "xnu-build-adapter", "version": "1.0.0" },
  "source":   { "root": "...", "revision": "f6217f89", "tag": "xnu-12377.1.9",
                "dirty": false, "xnu_version": "12377.1.9" },
  "host":     { "os": "Linux", "distro": "Ubuntu 24.04.5 LTS", "arch": "x86_64",
                "cpu_count": 2, "memory_bytes": 4294967296, "make": "/usr/bin/make" },
  "target":   { "arch": "X86_64", "platform": "MacOSX",
                "kernel_configs": "DEVELOPMENT", "machine_configs": "NONE",
                "make_target": "all" },
  "sdk":      { "present": true, "kind": "ravynos", "root": "...",
                "version": "10.15", "xnu_version": null, "contents": "usr/include ..." },
  "kdk":      { "present": false, "root": null, "version": null, "contents": "" },
  "version_source": "source",
  "toolchain":{ "directory": "...", "xcrun": "...",
                "missing_required": [], "missing_optional": ["SCAN_BUILD"],
                "tools": { "CC": { "path": "...", "version": "Apple clang version 17.0.6" }, ... } },
  "output":   { "root": "...", "obj": "...", "sym": "...", "dst": "...",
                "logs": "...", "artifacts": "...", "config": "..." },
  "build":    { "command": "make MAKEJOBS=... all", "log": "...",
                "exit_code": 0, "dry_run": false, "artifacts": ["..."] },
  "notes":    ""
}
```

`status` is `configured` (no build attempted), `built` (make returned 0) or
`failed` (with `build.exit_code`).  It is a description of what the adapter
did, not a claim that a kernel works.

---

## 9. Determinism and automation

* No interactive prompts; no `read`; no dependence on a TTY.
* Every input comes from flags or documented environment variables, and the
  resolved set is written to `config/` for reproducibility.
* Host-specific values (`MEMORY_SIZE`, CPU counts, host OS version) are passed
  explicitly instead of being read by make, so a given invocation produces the
  same make command line on any host.
* `doctor --json` and `configure --json` are machine-readable; exit codes are
  stable.

---

## 10. OSBuild integration contract

```text
XNU Build Adapter
├── Source tree        --srcroot (implicit: script location)
├── Toolchain          --toolchain / XNU_TOOLCHAIN (+ --cc, --cxx, --host-cc, …)
├── SDK                --sdk / RAVYNOS_SDK
├── KDK                --kdk / RAVYNOS_KDK (optional)
├── Target configuration --arch, --platform, --config, --machine-config
└── Output directory   --out-dir
```

For OSBuild, the intended usage is:

1. `./build.sh doctor --json` — capability probe; `ready`, missing tools,
   resolved paths.
2. `./build.sh configure --json` — resolve and record a configuration without
   building; compare `build-info.json` across runs for reproducibility.
3. `./build.sh build --target <xnu goal>` — one blocking child process; stdout
   is human-readable, the full log path and `build-info.json` are the machine
   interface, and the exit code distinguishes failure (1) from configuration
   (3) and missing toolchain (4).
4. `./build.sh clean` / `distclean`.

Boundaries: the adapter exposes only XNU's own goals.  Dependency resolution,
caching, build graphs, scheduling across configurations and remote execution
stay with OSBuild.  `--make-arg` and `--target` are the escape hatches for XNU
goals that are not modelled explicitly.

---

## 11. Known limitations and remaining blockers

1. **The `SETUP/` host tools are now portable (previous blocker, resolved).**
   All six build and run natively on Linux: `config`, `decomment`,
   `installfile`, `replacecontents`, `kextsymboltool` and `setsegname`.
   `SETUP/portable/` supplies the small amount of Darwin surface they used
   (`<libc.h>`, `<copyfile.h>`, `setmode`/`getmode`, and the Mach-O structures
   and constants `kextsymboltool`/`setsegname` read and write).
   `makedefs/MakeInc.cmd` now defines `HOST_TOOL_CFLAGS`/`LDFLAGS`/`INCLUDES`
   once, so host tools compile against the *host* SDK on Darwin (unchanged) and
   as plain native programs elsewhere.  See `SETUP/portable/portable_host.h`
   and the audit §3/§5 for details; the ported tools are tested in the testing
   report (§6).
2. **Next blocker: the system `install(1)` with BSD flags.**
   `libkern/libkern/Makefile` generates `libkern/version.h` with

   ```make
   $(_v)install $(DATA_INSTALL_FLAGS) $< $@
   ```

   `DATA_INSTALL_FLAGS` is `-c -S -m 0644`, i.e. BSD `install(1)` semantics
   (Darwin and FreeBSD accept `-S`).  GNU coreutils `install` does not, and
   fails with `install: target 'version.h': No such file or directory`.
   This is the only place in the build that shells out to the system `install`
   instead of XNU's own helper: `makedefs/MakeInc.cmd` already defines
   `INSTALL = $(OBJROOT)/SETUP/installfile/installfile`, which accepts exactly
   these flags (and is what every other rule uses).  Changing that one word to
   `$(INSTALL)` would use the project's own helper and unblock this stage;
   it was **not** applied here because it changes a kernel build rule rather
   than the orchestration layer, and it should be reviewed as its own change.
3. **No full kernel build has been demonstrated from a non-Darwin host.**
   Compilation, linking and artifact generation are therefore unverified
   (§12 of the testing report).  Nothing in this repository claims otherwise.
4. **The KDK is optional and untested here.**  The ravynOS SDK release used for
   testing contains the kernel-development headers/libs; no separate KDK was
   present.  `--kdk` is wired through `KDKROOT`, which `MakeInc.def` uses only
   for `-I`/`-L` paths.
5. **Embedded/DriverKit platforms** are accepted by validation but need Apple
   SDKs and their device map (`EMBEDDED_DEVICE_MAP`); they are untested.
6. **`make analyze`** still calls `$(XCRUN) scan-build`; on non-Darwin hosts it
   needs a real `scan-build` and a working `XCRUN`.
7. **`installsrc`** uses `pax`, which most Linux distributions do not ship.
8. Cosmetic: make itself still evaluates `$(shell /usr/sbin/sysctl …)` and the
   `$(shell $(CC) -E …)` capability probes even though the adapter supplies the
   answers; on Linux those print harmless `sysctl: cannot stat …` /
   `Illegal option` lines to the build log.

Known-blocker detail and the classification of every Apple-specific dependency
are in [`doc/building/portable-build-dependency-audit.md`](doc/building/portable-build-dependency-audit.md).
Exactly what was tested is in
[`doc/building/portable-build-testing.md`](doc/building/portable-build-testing.md).

---

## 12. Changes made to the existing build system

Only two lines of behaviour changed, both compatibility hooks; everything else
is additive.

`makedefs/MakeInc.cmd`:

```diff
-XCRUN = /usr/bin/xcrun
+# XCRUN may be overridden through the environment or the make command line so
+# that portable, non-Darwin builds can supply their own SDK/tool discovery
+# (see BUILDING.md).  The default keeps Apple's behaviour unchanged.
+XCRUN ?= /usr/bin/xcrun
 ...
-	XCRUN = /usr/bin/xcrun -verbose
+	XCRUN += -verbose
 ...
-	export HOST_OS_VERSION	:= $(shell sw_vers -productVersion)
+	export HOST_OS_VERSION	:= $(shell sw_vers -productVersion 2> /dev/null)
```

Why: `xcrun` was the only hard-coded, non-overridable path in the toolchain
resolution, and `sw_vers` does not exist outside Darwin (its stderr noise is
suppressed; the value is supplied by the adapter).  The `?=` keeps Apple's
default exactly as it was.

Also in `makedefs/MakeInc.cmd`, one new block (no behaviour change on Darwin):

```diff
+ifeq ($(shell uname -s),Darwin)
+HOST_TOOL_CFLAGS	= -isysroot $(HOST_SDKROOT) -mmacosx-version-min=$(HOST_OS_VERSION)
+HOST_TOOL_LDFLAGS	= -isysroot $(HOST_SDKROOT) -mmacosx-version-min=$(HOST_OS_VERSION)
+HOST_TOOL_INCLUDES	=
+else
+HOST_TOOL_CFLAGS	=
+HOST_TOOL_LDFLAGS	=
+HOST_TOOL_INCLUDES	= -I$(SRCROOT)/SETUP/portable
+endif
```

and the six `SETUP/*/Makefile`s now spell their flags
`$(HOST_TOOL_CFLAGS)` / `$(HOST_TOOL_LDFLAGS)` instead of hard-coding
`-isysroot $(HOST_SDKROOT) -mmacosx-version-min=...`.  The only flag change on
any platform is that non-Darwin hosts no longer pass a Darwin sysroot to the
host tools.  `SETUP/installfile/Makefile` additionally links
`SETUP/portable/portable_mode.c` when `uname -s` is not Darwin (glibc has no
`setmode`/`getmode`), and `SETUP/kextsymboltool/Makefile` passes `-lstdc++`
after the objects so GNU ld resolves `__cxa_demangle`.

The two Mach-O tools now include `SETUP/portable/portable_host.h` on non-Darwin
hosts instead of `<libc.h>`/`<mach-o/*>`; on Darwin their include block is
unchanged.

Additive files:

* `build.sh` — the adapter.
* `tools/portable/xcrun` — the `xcrun`-compatible discovery shim.
* `SETUP/portable/` — `portable_host.h`, `portable_compat.h`, `libc.h`,
  `stdlib.h`, `copyfile.h`, `portable_mode.c`.
* `BUILDING.md`, `doc/building/portable-build-dependency-audit.md`,
  `doc/building/portable-build-testing.md` — documentation.

No kernel source, no compilation flag for kernel code, and no default was
changed, and no subsystem is disabled by any code path in the adapter.

---

## 13. Troubleshooting

| Symptom | Meaning / fix |
| --- | --- |
| `doctor` says NOT READY, `missing required tools: …` | Install the tool, or point `--toolchain` at a directory containing it. `doctor` prints the purpose of each tool. |
| `Could not determine xnu version from SDK or KDK!` (from make) | No `System.kext/Info.plist` in the SDK/KDK and no source tag. Pass `--make-arg RC_DARWIN_KERNEL_VERSION=<version>`. |
| `Unsupported CURRENT_MACHINE_CONFIG NONE` | arm64 builds need a machine configuration; use `--machine-config VMAPPLE`. |
| `make: *** No rule to make target ...` for a source directory | A `--make-arg` overrode an internal XNU variable (for example `SETUP_SUBDIRS`). `--make-arg` is a sharp tool; prefer `--target`. |
| `xcrun: unable to find utility "clang"` in the log | Harmless: the `xcrun` shim reporting a tool the adapter already knows is missing; supply the tool. |
| Build log mentions `/usr/sbin/sysctl: not found` | Harmless: XNU evaluates its own `sysctl`-based defaults before the adapter's values apply. |
