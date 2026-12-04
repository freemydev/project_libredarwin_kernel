#!/usr/bin/env bash
#
# build.sh - portable build orchestration adapter for XNU.
#
# This script is an *adapter*: it discovers the host, resolves a toolchain,
# validates a target configuration and then hands the work to XNU's existing
# make-based build system (Makefile + makedefs/MakeInc.*).  It deliberately
# implements no compilation logic of its own; it exists so that XNU can be
# driven from a plain POSIX shell (or from a future orchestrator such as
# OSBuild) without Apple's internal build automation.
#
# Design notes:
#   * The commands are exactly: configure, build, clean, distclean, doctor,
#     help.  Targets inside XNU remain owned by XNU.
#   * All inputs are explicit (flags or documented environment variables) and
#     all outputs live under one output directory.
#   * Configuration is passed to make twice over: as environment variables for
#     the settings XNU reads with `origin` checks (SDKROOT_RESOLVED, CC, ...)
#     and on the make command line for the settings XNU assigns
#     unconditionally (MEMORY_SIZE, MAKEJOBS, ...).  No makefile rewrite is
#     required for either.
#   * Exit codes are stable; see usage() below and BUILDING.md.
#
# Bash is used because arrays and PIPESTATUS are needed for reliable argument
# forwarding and exit-status propagation; POSIX sh is otherwise assumed.
#
# Copyright (C) 2026 the XNU portable build adapter contributors.
# SPDX-License-Identifier: BSD-2-Clause

set -u
set -o pipefail

ADAPTER_NAME="xnu-build-adapter"
ADAPTER_VERSION="1.0.0"
BUILD_INFO_SCHEMA=1

# ---------------------------------------------------------------------------
# Locate the source tree
# ---------------------------------------------------------------------------

script_path=${BASH_SOURCE[0]}
while [ -h "$script_path" ]; do
    link_dir=$(cd -P "$(dirname "$script_path")" >/dev/null 2>&1 && pwd)
    script_path=$(readlink "$script_path")
    case $script_path in
        /*) ;;
        *) script_path="$link_dir/$script_path" ;;
    esac
done
SRCROOT_DEFAULT=$(cd -P "$(dirname "$script_path")" >/dev/null 2>&1 && pwd)

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

msg()  { printf '%s\n' "$*"; }
note() { printf '  %s\n' "$*"; }
infomsg() { printf '  %s\n' "$*" >&2; }
warn() { printf '%s: warning: %s\n' "$ADAPTER_NAME" "$*" >&2; }
err()  { printf '%s: error: %s\n' "$ADAPTER_NAME" "$*" >&2; }

die() { # die <exit-code> <message...>
    code=$1
    shift
    err "$*"
    exit "$code"
}

usage_error() { die 2 "$*"; }

json_escape() {
    sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/	/\\t/g' | tr -d '\r\n'
}

json_str() {
    printf '"%s"' "$(printf '%s' "${1:-}" | json_escape)"
}

json_str_or_null() {
    if [ -z "${1:-}" ]; then
        printf 'null'
    else
        json_str "$1"
    fi
}

json_bool() {
    if [ "${1:-}" = "1" ] || [ "${1:-}" = "true" ] || [ "${1:-}" = "yes" ]; then
        printf 'true'
    else
        printf 'false'
    fi
}

json_list() {
    # json_list "A B C" -> "A", "B", "C"  (newline-terminated so the last
    # element is not lost by `read` returning false on a partial line)
    printf '%s\n' "${1:-}" | tr ' ' '\n' | while IFS= read -r v; do
        [ -n "$v" ] && printf '%s, ' "$(json_str "$v")"
    done | sed 's/, $//'
}

usage() {
    cat <<'EOF'
XNU portable build adapter

Usage:
  ./build.sh <command> [options]

Commands:
  configure     Validate the target configuration and write build metadata.
  build         Configure (implicitly) and run the XNU build.
  clean         Remove generated objects, staging and artifacts (keeps metadata).
  distclean     Remove the entire output directory.
  doctor        Report host, toolchain, SDK/KDK and build readiness.
  help          Show this help.

Options:
  --arch ARCH            Target architecture: X86_64, X86_64H or ARM64.
  --platform PLATFORM    Target platform (default: MacOSX).
  --config CONFIG        Kernel configuration: RELEASE, DEVELOPMENT, DEBUG,
                         PROFILE, KASAN or SPTM (comma/space separated list).
  --variant VARIANT      Alias for --config.
  --machine-config CFG   Machine (SoC) configuration, e.g. NONE (x86_64) or
                         VMAPPLE (arm64, the default for that architecture).
  --toolchain PATH       Directory containing cross-toolchain binaries (bin
                         may be omitted).
  --sdk PATH             SDK/sysroot to build against (see RAVYNOS_SDK).
  --kdk PATH             Kernel Development Kit (optional; headers/libs only).
  --sdk-version VERSION  Override the SDK deployment target version.
  --jobs N               Parallel make jobs (default: number of CPUs).
  --out-dir PATH         Output directory (default: <src>/build).
  --target TARGET        XNU make target to run for `build` (default: all).
  --make-arg VAR=VALUE   Forward an additional variable to make (repeatable).
  --host-cc PATH         Compiler used for the SETUP/ host generators.  Must
                         produce host binaries; with a Darwin cross toolchain
                         this is usually a native compiler (XNU_HOST_CC).
  --cc/--cxx/--ld/--ar/--nm/--strip/--objcopy/--objdump/--llvm-config PATH
                         Explicit tool paths (also via CC, CXX, ... env vars).
  --xcrun PATH           xcrun or an xcrun-compatible discovery shim.
  --verbose, -v          Show the commands make runs and keep full output.
  --dry-run, -n          Pass -n to make (print actions, change nothing).
  --json                 Emit machine-readable output (configure, doctor).
  -h, --help             Show this help.

Environment:
  XNU_ARCH, XNU_PLATFORM, XNU_KERNEL_CONFIG, XNU_MACHINE_CONFIG,
  XNU_TOOLCHAIN, XNU_SDK, XNU_KDK, XNU_SDK_VERSION, XNU_JOBS, XNU_OUT_DIR,
  XNU_TARGET, XNU_MAKE_ARGS, XNU_VERBOSE, XNU_DEPLOYMENT_TARGET, XNU_XCRUN,
  XNU_HOST_CC
  RAVYNOS_SDK, RAVYNOS_KDK, SDKROOT, KDKROOT
  CC, CXX, LD, AR, NM, STRIP, OBJCOPY, OBJDUMP, LLVM_CONFIG, XCRUN

Exit codes:
  0  success
  1  build failed (XNU/make returned nonzero)
  2  usage error
  3  configuration validation error
  4  missing required toolchain or build dependency

See BUILDING.md for the full contract and for known limitations.
EOF
}

# ---------------------------------------------------------------------------
# Inputs (environment first, flags override later)
# ---------------------------------------------------------------------------

ARCH_IN=${XNU_ARCH:-${ARCH_CONFIGS:-}}
PLATFORM_IN=${XNU_PLATFORM:-${PLATFORM:-}}
KERNEL_CONFIG_IN=${XNU_KERNEL_CONFIG:-${KERNEL_CONFIGS:-}}
MACHINE_CONFIG_IN=${XNU_MACHINE_CONFIG:-${MACHINE_CONFIGS:-}}
TOOLCHAIN=${XNU_TOOLCHAIN:-}
SDK_IN=${XNU_SDK:-${RAVYNOS_SDK:-${SDKROOT:-}}}
KDK_IN=${XNU_KDK:-${RAVYNOS_KDK:-${KDKROOT:-}}}
SDK_VERSION_IN=${XNU_SDK_VERSION:-${SDKVERSION:-}}
DEPLOYMENT_TARGET=${XNU_DEPLOYMENT_TARGET:-}
JOBS=${XNU_JOBS:-}
OUT_DIR=${XNU_OUT_DIR:-}
TARGET=${XNU_TARGET:-all}
XCRUN_IN=${XNU_XCRUN:-${XCRUN:-}}
HOST_CC_IN=${XNU_HOST_CC:-}
DRY_RUN=0
JSON=0

VERBOSE=0
case ${XNU_VERBOSE:-0} in 1|yes|YES|true) VERBOSE=1 ;; esac

COMMAND=""
MAKE_EXTRA=()

USER_CC=${CC:-}
USER_CXX=${CXX:-}
USER_LD=${LD:-}
USER_AR=${AR:-}
USER_NM=${NM:-}
USER_STRIP=${STRIP:-}
USER_OBJCOPY=${OBJCOPY:-}
USER_OBJDUMP=${OBJDUMP:-}
USER_LLVM_CONFIG=${LLVM_CONFIG:-}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------

argv=("$@")
i=0
# Space-separated (and space-padded) so the lookup below is a simple substring
# test; the newlines are folded away on purpose.
value_opts=$(printf '%s' "--arch --platform --config --variant --machine-config
--toolchain --sdk --kdk --sdk-version --jobs --out-dir --target --make-arg
--cc --cxx --ld --ar --nm --strip --objcopy --objdump --llvm-config --xcrun
--host-cc" | tr '\n' ' ' | tr -s ' ')
value_opts=" $value_opts "

while [ "$i" -lt "${#argv[@]}" ]; do
    cur=${argv[$i]}
    case $cur in
        --*=*)
            opt=${cur%%=*}
            val=${cur#*=}
            i=$((i + 1))
            ;;
        *)
            # Accept make's own -jN spelling as an alias for --jobs N.
            case $cur in
                -j)
                    opt=--jobs
                    val=""
                    i=$((i + 1))
                    ;;
                -j?*)
                    opt=--jobs
                    val=${cur#-j}
                    i=$((i + 1))
                    ;;
                *)
                    opt=$cur
                    val=""
                    i=$((i + 1))
                    ;;
            esac
            case $value_opts in
                *" $opt "*)
                    if [ -z "$val" ]; then
                        if [ "$i" -ge "${#argv[@]}" ]; then
                            usage_error "option '$opt' requires a value"
                        fi
                        val=${argv[$i]}
                        i=$((i + 1))
                    fi
                    ;;
            esac
            ;;
    esac

    case $opt in
        -h|--help)          COMMAND=help ;;
        help|configure|build|clean|distclean|doctor)
                            COMMAND=$opt ;;
        --arch)             ARCH_IN=$val ;;
        --platform)         PLATFORM_IN=$val ;;
        --config|--variant) KERNEL_CONFIG_IN=$val ;;
        --machine-config)   MACHINE_CONFIG_IN=$val ;;
        --toolchain)        TOOLCHAIN=$val ;;
        --sdk)              SDK_IN=$val ;;
        --kdk)              KDK_IN=$val ;;
        --sdk-version)      SDK_VERSION_IN=$val ;;
        --jobs)             JOBS=$val ;;
        --out-dir)          OUT_DIR=$val ;;
        --target)           TARGET=$val ;;
        --make-arg)         MAKE_EXTRA+=("$val") ;;
        --cc)               USER_CC=$val ;;
        --cxx)              USER_CXX=$val ;;
        --ld)               USER_LD=$val ;;
        --ar)               USER_AR=$val ;;
        --nm)               USER_NM=$val ;;
        --strip)            USER_STRIP=$val ;;
        --objcopy)          USER_OBJCOPY=$val ;;
        --objdump)          USER_OBJDUMP=$val ;;
        --llvm-config)      USER_LLVM_CONFIG=$val ;;
        --xcrun)            XCRUN_IN=$val ;;
        --host-cc)          HOST_CC_IN=$val ;;
        --verbose|-v)       VERBOSE=1 ;;
        --json)             JSON=1 ;;
        --dry-run|-n)       DRY_RUN=1 ;;
        --)                 while [ "$i" -lt "${#argv[@]}" ]; do
                                MAKE_EXTRA+=("${argv[$i]}")
                                i=$((i + 1))
                            done
                            ;;
        *)                  usage_error "unknown option or command '$opt'" ;;
    esac
done

if [ -z "${COMMAND:-}" ]; then
    usage_error "no command given (try './build.sh help')"
fi

if [ "$COMMAND" = "help" ]; then
    usage
    exit 0
fi

# ---------------------------------------------------------------------------
# Host detection
# ---------------------------------------------------------------------------

host_os=$(uname -s 2>/dev/null || echo unknown)
host_arch=$(uname -m 2>/dev/null || echo unknown)

host_cpu_count() {
    if command -v nproc >/dev/null 2>&1; then
        nproc 2>/dev/null && return 0
    fi
    if command -v sysctl >/dev/null 2>&1; then
        n=$(sysctl -n hw.ncpu 2>/dev/null) || n=""
        if [ -n "$n" ] && [ "$n" != "0" ]; then
            printf '%s\n' "$n"
            return 0
        fi
    fi
    printf '1\n'
}

host_memory_bytes() {
    if [ -r /proc/meminfo ]; then
        kb=$(awk '/^MemTotal:/ { print $2; exit }' /proc/meminfo 2>/dev/null)
        if [ -n "${kb:-}" ]; then
            printf '%s\n' "$((kb * 1024))"
            return 0
        fi
    fi
    if command -v sysctl >/dev/null 2>&1; then
        b=$(sysctl -n hw.memsize 2>/dev/null) || b=""
        if [ -n "$b" ]; then
            printf '%s\n' "$b"
            return 0
        fi
    fi
    # Conservative fallback: XNU uses this only to throttle parallel kernels.
    printf '4294967296\n'
}

host_memory_mib() { printf '%s\n' "$(($(host_memory_bytes) / 1048576))"; }

host_distro() {
    if [ -r /etc/os-release ]; then
        v=$(sed -n -e 's/^PRETTY_NAME="\(.*\)"$/\1/p' -e 's/^PRETTY_NAME=\([^"]*\)$/\1/p' /etc/os-release | head -n 1)
        [ -n "$v" ] && { printf '%s\n' "$v"; return 0; }
    fi
    printf '%s\n' "${host_os}"
}

CPU_COUNT=$(host_cpu_count)
[ -n "$JOBS" ] || JOBS=$CPU_COUNT

# ---------------------------------------------------------------------------
# Configuration normalisation and validation
# ---------------------------------------------------------------------------

# Mirrored from makedefs/MakeInc.def and makedefs/MakeInc.cmd.  Duplicating the
# supported sets (rather than parsing them) means an unsupported combination is
# rejected here, before make is started, with an actionable message.
SUPPORTED_ARCHES="X86_64 X86_64H ARM64"
SUPPORTED_KERNEL_CONFIGS="RELEASE DEVELOPMENT DEBUG PROFILE KASAN SPTM"
SUPPORTED_MACHINE_CONFIGS_X86_64="NONE"
SUPPORTED_MACHINE_CONFIGS_X86_64H="NONE"
# makedefs/MakeInc.def only permits NONE for ARM64 when building the simulator
# or host variants (RC_ProjectName containing _Sim/_host); an ordinary ARM64
# kernel build must select a machine (SoC) configuration such as VMAPPLE.
SUPPORTED_MACHINE_CONFIGS_ARM64="VMAPPLE T6000 T6020 T6030 T6031 T6041 T8101 T8103 T8112 T8122 T8132"
SUPPORTED_PLATFORMS="MacOSX DriverKit ExclaveKit ExclaveCore iPhoneOS iPhoneOSNano tvOS AppleTVOS WatchOS BridgeOS iPhoneSimulator iPhoneNanoSimulator tvSimulator AppleTVSimulator WatchSimulator"

upper() { printf '%s' "${1:-}" | tr '[:lower:]' '[:upper:]'; }

normalise_list() {
    printf '%s' "${1:-}" | tr ',' ' ' | tr '[:lower:]' '[:upper:]' | tr -s ' '
}

in_list() { # in_list <needle> <list words...>
    needle=$1
    shift
    for item in $*; do
        [ "$item" = "$needle" ] && return 0
    done
    return 1
}

validate_configuration() {
    vrc=0

    # ---- source tree -------------------------------------------------------
    [ -f "$SRCROOT_DEFAULT/Makefile" ] || die 3 "no XNU Makefile in $SRCROOT_DEFAULT"
    [ -f "$SRCROOT_DEFAULT/makedefs/MakeInc.top" ] || die 3 "missing makedefs/MakeInc.top"
    [ -f "$SRCROOT_DEFAULT/makedefs/MakeInc.cmd" ] || die 3 "missing makedefs/MakeInc.cmd"

    # ---- platform ----------------------------------------------------------
    PLATFORM=""
    if [ -z "$PLATFORM_IN" ]; then
        PLATFORM=MacOSX
    else
        for p in $SUPPORTED_PLATFORMS; do
            if [ "$(upper "$PLATFORM_IN")" = "$(upper "$p")" ]; then
                PLATFORM=$p
                break
            fi
        done
        if [ -z "$PLATFORM" ]; then
            err "unsupported platform '${PLATFORM_IN}'"
            err "supported platforms: $SUPPORTED_PLATFORMS"
            vrc=1
        fi
    fi

    # ---- architecture ------------------------------------------------------
    ARCH=""
    if [ -z "$ARCH_IN" ]; then
        case $host_arch in
            aarch64|arm64) ARCH=ARM64 ;;
            *)             ARCH=X86_64 ;;
        esac
    else
        ARCH=$(upper "$ARCH_IN")
        if ! in_list "$ARCH" $SUPPORTED_ARCHES; then
            err "unsupported architecture '${ARCH_IN}'"
            err "supported architectures: $SUPPORTED_ARCHES"
            vrc=1
        fi
    fi

    # ---- kernel configuration ---------------------------------------------
    KERNEL_CONFIGS=$(normalise_list "${KERNEL_CONFIG_IN:-DEVELOPMENT}")
    if [ -z "$KERNEL_CONFIGS" ]; then
        err "empty kernel configuration"
        vrc=1
    fi
    for kc in $KERNEL_CONFIGS; do
        if ! in_list "$kc" $SUPPORTED_KERNEL_CONFIGS; then
            err "unsupported kernel configuration '${kc}'"
            err "supported kernel configurations: $SUPPORTED_KERNEL_CONFIGS"
            vrc=1
        fi
    done

    # ---- machine configuration --------------------------------------------
    if [ -z "$MACHINE_CONFIG_IN" ]; then
        case $ARCH in
            ARM64) MACHINE_CONFIGS=VMAPPLE ;;
            *)     MACHINE_CONFIGS=NONE ;;
        esac
    else
        MACHINE_CONFIGS=$(normalise_list "$MACHINE_CONFIG_IN")
    fi
    if [ -z "$MACHINE_CONFIGS" ]; then
        case $ARCH in
            ARM64) MACHINE_CONFIGS=VMAPPLE ;;
            *)     MACHINE_CONFIGS=NONE ;;
        esac
    fi
    for mc in $MACHINE_CONFIGS; do
        case $ARCH in
            ARM64)   supported_mc=$SUPPORTED_MACHINE_CONFIGS_ARM64 ;;
            X86_64)  supported_mc=$SUPPORTED_MACHINE_CONFIGS_X86_64 ;;
            X86_64H) supported_mc=$SUPPORTED_MACHINE_CONFIGS_X86_64H ;;
            *)       supported_mc=NONE ;;
        esac
        if ! in_list "$mc" $supported_mc; then
            err "unsupported machine configuration '${mc}' for architecture ${ARCH}"
            err "supported for ${ARCH}: $supported_mc"
            if [ "$mc" = NONE ] && [ "$ARCH" = ARM64 ]; then
                err "ARM64 kernels need a machine configuration (try --machine-config VMAPPLE);"
                err "NONE is reserved for the simulator/host variants of the build"
            fi
            vrc=1
        fi
    done
    ARCH_CONFIGS=$ARCH

    # ---- jobs --------------------------------------------------------------
    case $JOBS in
        ''|*[!0-9]*) err "invalid --jobs value '${JOBS}'"; vrc=1 ;;
        *) [ "$JOBS" -ge 1 ] 2>/dev/null || { err "--jobs must be at least 1"; vrc=1; } ;;
    esac

    # ---- output directory --------------------------------------------------
    [ -n "$OUT_DIR" ] || OUT_DIR=$SRCROOT_DEFAULT/build
    case $OUT_DIR in
        /*) ;;
        *) OUT_DIR="$SRCROOT_DEFAULT/$OUT_DIR" ;;
    esac
    OBJROOT_DIR=$OUT_DIR/obj
    SYMROOT_DIR=$OUT_DIR/staging/sym
    DSTROOT_DIR=$OUT_DIR/staging/dst
    LOGS_DIR=$OUT_DIR/logs
    ARTIFACTS_DIR=$OUT_DIR/artifacts
    CONFIG_DIR=$OUT_DIR/config

    # ---- toolchain directory ----------------------------------------------
    TOOLCHAIN_BIN=""
    TOOLCHAIN_LIBEXEC=""
    if [ -n "$TOOLCHAIN" ]; then
        case $TOOLCHAIN in
            /*) ;;
            *) TOOLCHAIN="$SRCROOT_DEFAULT/$TOOLCHAIN" ;;
        esac
        if [ ! -d "$TOOLCHAIN" ]; then
            err "toolchain directory '${TOOLCHAIN}' does not exist"
            vrc=1
        else
            # Accept a bare bin directory, a "bin" layout (LLVM releases) and
            # an Xcode .xctoolchain layout (usr/bin).
            if [ -d "$TOOLCHAIN/bin" ]; then
                TOOLCHAIN_BIN=$TOOLCHAIN/bin
            elif [ -d "$TOOLCHAIN/usr/bin" ]; then
                TOOLCHAIN_BIN=$TOOLCHAIN/usr/bin
            else
                TOOLCHAIN_BIN=$TOOLCHAIN
            fi
            toolchain_root=$(cd -P "$TOOLCHAIN_BIN/.." >/dev/null 2>&1 && pwd)
            if [ -d "$toolchain_root/libexec" ]; then
                TOOLCHAIN_LIBEXEC=$toolchain_root/libexec
            fi
        fi
    fi

    # ---- make extra --------------------------------------------------------
    for kv in ${MAKE_EXTRA[@]+"${MAKE_EXTRA[@]}"}; do
        case $kv in
            *=*) ;;
            *) err "--make-arg expects VAR=VALUE, got '${kv}'"; vrc=1 ;;
        esac
    done

    [ "$vrc" -eq 0 ] || die 3 "invalid build configuration (see messages above)"
}

# ---------------------------------------------------------------------------
# SDK and KDK handling
# ---------------------------------------------------------------------------

absolute_path() {
    case $1 in
        /*) printf '%s\n' "$1" ;;
        *)  printf '%s\n' "$SRCROOT_DEFAULT/$1" ;;
    esac
}

# Extract a string value for a key from a property list.  Apple tools ship XML
# or binary plists; python3's plistlib reads both, and the sed path keeps the
# adapter usable on hosts without python3 (XML plists only).
plist_string() { # plist_string <file> <key>
    [ -r "$1" ] || return 1
    if command -v python3 >/dev/null 2>&1; then
        v=$(python3 - "$1" "$2" 2>/dev/null <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    data = plistlib.load(f)
value = data.get(sys.argv[2], "")
print(value if isinstance(value, str) else "")
PY
)
        [ -n "$v" ] && { printf '%s\n' "$v"; return 0; }
    fi
    sed -n \
        -e "/<key>$2<\/key>/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;q;}" \
        -e "s/.*<key>$2<\/key>[[:space:]]*<string>\(.*\)<\/string>.*/\1/p" \
        "$1" 2>/dev/null | head -n 1
}

# An SDK's deployment target.  Apple SDKs report it as SDKSettings Version;
# SDKSettings.json (used by the ravynOS SDK) carries the same value and is
# plain JSON, so read it first when present.
sdk_product_version() { # sdk_product_version <sdk-root>
    root=$1
    v=""
    if [ -r "$root/SDKSettings.json" ] && command -v python3 >/dev/null 2>&1; then
        v=$(python3 - "$root/SDKSettings.json" 2>/dev/null <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    d = json.load(f)
print(d.get("DefaultDeploymentTarget") or d.get("Version") or "")
PY
)
    fi
    if [ -z "$v" ] && [ -r "$root/SDKSettings.plist" ]; then
        v=$(plist_string "$root/SDKSettings.plist" Version)
    fi
    printf '%s\n' "$v"
}

sdk_kernel_version() { # sdk_kernel_version <root>
    plist_string "$1/System/Library/Extensions/System.kext/Info.plist" CFBundleVersion 2>/dev/null || true
}

sdk_layout_notes() {
    root=$1
    [ -d "$root/usr/include" ] && printf '%s\n' "usr/include"
    [ -d "$root/usr/local/include" ] && printf '%s\n' "usr/local/include"
    [ -d "$root/System/Library/Frameworks/Kernel.framework/Headers" ] && printf '%s\n' "Kernel.framework/Headers"
    [ -d "$root/usr/local/lib/kernel" ] && printf '%s\n' "usr/local/lib/kernel"
    [ -d "$root/System/Library/Extensions/System.kext" ] && printf '%s\n' "System.kext"
    return 0
}

kdk_layout_notes() {
    root=$1
    [ -d "$root/System/Library/Extensions/System.kext" ] && printf '%s\n' "System.kext"
    [ -d "$root/System/Library/Kernels" ] && printf '%s\n' "Kernels"
    [ -d "$root/usr/local/lib/kernel" ] && printf '%s\n' "usr/local/lib/kernel"
    [ -d "$root/usr/include/kernel" ] && printf '%s\n' "usr/include/kernel"
    [ -d "$root/usr/local/include/kernel" ] && printf '%s\n' "usr/local/include/kernel"
    [ -d "$root/Developer/KDKs" ] && printf '%s\n' "Developer/KDKs"
    return 0
}

resolve_sdk_and_kdk() {
    SDK_PRESENT=0
    SDK_KIND="none"
    SDK_DIR=""
    SDK_VERSION=""
    SDK_KERNEL_VERSION=""
    SDK_LAYOUT=""

    if [ -n "$SDK_IN" ]; then
        SDK_DIR=$(absolute_path "$SDK_IN")
        [ -d "$SDK_DIR" ] || die 3 "SDK path '${SDK_IN}' does not exist or is not a directory"
        SDK_PRESENT=1
        SDK_VERSION=$(sdk_product_version "$SDK_DIR")
        SDK_KERNEL_VERSION=$(sdk_kernel_version "$SDK_DIR")
        SDK_LAYOUT=$(sdk_layout_notes "$SDK_DIR")
        case $SDK_DIR in
            *ravyn*|*Ravyn*|*RAVYN*)          SDK_KIND="ravynos" ;;
            *Xcode*.app*|*CommandLineTools*) SDK_KIND="apple" ;;
            *)                               SDK_KIND="custom" ;;
        esac
        if [ -n "${RAVYNOS_SDK:-}" ] && [ "$SDK_DIR" = "$(absolute_path "$RAVYNOS_SDK")" ]; then
            SDK_KIND="ravynos"
        fi
        if [ -z "$SDK_LAYOUT" ]; then
            warn "SDK '${SDK_DIR}' has none of usr/include, Kernel.framework or System.kext"
        fi
    fi

    [ -n "$SDK_VERSION_IN" ] && SDK_VERSION=$SDK_VERSION_IN

    KDK_PRESENT=0
    KDK_DIR=""
    KDK_VERSION=""
    KDK_LAYOUT=""
    if [ -n "$KDK_IN" ]; then
        KDK_DIR=$(absolute_path "$KDK_IN")
        [ -d "$KDK_DIR" ] || die 3 "KDK path '${KDK_IN}' does not exist or is not a directory"
        KDK_PRESENT=1
        KDK_VERSION=$(sdk_kernel_version "$KDK_DIR")
        if [ -z "$KDK_VERSION" ] && [ -r "$KDK_DIR/version.plist" ]; then
            KDK_VERSION=$(plist_string "$KDK_DIR/version.plist" CFBundleVersion)
        fi
        KDK_LAYOUT=$(kdk_layout_notes "$KDK_DIR")
        if [ -z "$KDK_LAYOUT" ]; then
            warn "KDK '${KDK_DIR}' contains no recognised kernel development resources"
        fi
        # A KDK supplies headers, libraries and version metadata only.  Prebuilt
        # kernel images in a KDK are never substituted for the kernel being
        # built; MakeInc.def only uses KDKROOT for -I/-L paths.
        if [ -d "$KDK_DIR/System/Library/Kernels" ]; then
            infomsg "KDK contains prebuilt kernels; they are not used as build outputs"
        fi
    fi

    # Deployment target for -mmacosx-version-min / -Wl,-macosx_version_min.
    if [ -z "$SDK_VERSION" ] && [ -n "$DEPLOYMENT_TARGET" ]; then
        SDK_VERSION=$DEPLOYMENT_TARGET
    fi
    if [ -z "$SDK_VERSION" ] && [ -n "$SDK_KERNEL_VERSION" ]; then
        SDK_VERSION=$SDK_KERNEL_VERSION
        warn "SDK has no product version; using System.kext CFBundleVersion ($SDK_VERSION) as the deployment target"
    fi

    # The kernel version stamped into the build; required by MakeInc.kernel.
    if [ -n "$SDK_KERNEL_VERSION" ]; then
        XNU_VERSION_STAMP=$SDK_KERNEL_VERSION
        XNU_VERSION_SOURCE="sdk"
    elif [ -n "$KDK_VERSION" ]; then
        XNU_VERSION_STAMP=$KDK_VERSION
        XNU_VERSION_SOURCE="kdk"
    else
        XNU_VERSION_STAMP=$(source_xnu_version)
        XNU_VERSION_SOURCE="source"
        warn "no SDK/KDK version metadata; stamping the source revision version '${XNU_VERSION_STAMP}'"
    fi

    if [ "$SDK_PRESENT" = 0 ]; then
        warn "no SDK configured; compiling without a Darwin sysroot (SDKROOT=/)"
    fi
    if [ "$KDK_PRESENT" = 0 ]; then
        infomsg "no KDK configured (optional)"
    fi
}

# ---------------------------------------------------------------------------
# Source revision
# ---------------------------------------------------------------------------

source_revision() {
    rev=$(git -C "$SRCROOT_DEFAULT" rev-parse --short HEAD 2>/dev/null) || rev=""
    printf '%s\n' "$rev"
}

source_revision_full() {
    rev=$(git -C "$SRCROOT_DEFAULT" rev-parse HEAD 2>/dev/null) || rev=""
    printf '%s\n' "$rev"
}

source_dirty() {
    if git -C "$SRCROOT_DEFAULT" rev-parse --git-dir >/dev/null 2>&1; then
        if [ -n "$(git -C "$SRCROOT_DEFAULT" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
            printf 'true\n'
            return 0
        fi
    fi
    printf 'false\n'
}

source_tag() {
    desc=$(git -C "$SRCROOT_DEFAULT" describe --tags --always 2>/dev/null) || desc=""
    printf '%s\n' "$desc"
}

# The xnu version used when no SDK/KDK supplies one: the xnu-<version> tag or
# commit subject of the checked-out revision (XNU releases are tagged this way).
source_xnu_version() {
    v=""
    desc=$(git -C "$SRCROOT_DEFAULT" describe --tags --always 2>/dev/null) || desc=""
    case $desc in
        xnu-*) v=${desc#xnu-} ;;
    esac
    if [ -z "$v" ]; then
        # Import commits are titled "xnu-<version>", but HEAD is usually a local
        # commit on top of them, so scan history for the newest such subject.
        v=$(git -C "$SRCROOT_DEFAULT" log --format=%s 2>/dev/null \
            | sed -n 's/^xnu-\([0-9][0-9.]*\)$/\1/p' | head -n 1) || v=""
    fi
    [ -n "$v" ] || v="0.0.0"
    printf '%s\n' "$v"
}

# ---------------------------------------------------------------------------
# Tool discovery
#
# Every tool below maps 1:1 to a variable read by makedefs/MakeInc.cmd, so the
# adapter never invents a replacement: it finds the real tool, or reports it
# missing.  Candidate names cover Apple's names and LLVM's prefixed names.
# Mach-O-aware tools only accept their bare names on Darwin; on other hosts a
# GNU `nm`/`strip` would silently produce wrong output, so it is not offered.
# ---------------------------------------------------------------------------

# Bare Mach-O tool names (strip, nm, otool, ...) are only trustworthy on
# Darwin or inside an explicitly configured cross toolchain; a distro's GNU
# tools would silently mishandle Mach-O input.
bare_tool_names_ok() {
    [ "$host_os" = Darwin ] || [ -n "$TOOLCHAIN_BIN" ]
}

tool_candidates() {
    case $1 in
        CC)                   echo "clang clang-19 clang-18 clang-17 clang-16 clang-15 clang-14" ;;
        CXX)                  echo "clang++ clang++-19 clang++-18 clang++-17 clang++-16 clang++-15 clang++-14" ;;
        MIG)                  echo "mig" ;;
        MIGCOM)               echo "migcom" ;;
        IIG)                  echo "iig" ;;
        STRIP)                echo "llvm-strip$( bare_tool_names_ok && echo ' strip')" ;;
        LIPO)                 echo "llvm-lipo$( bare_tool_names_ok && echo ' lipo')" ;;
        LIBTOOL)              echo "libtool" ;;
        OTOOL)                echo "llvm-otool$( bare_tool_names_ok && echo ' otool')" ;;
        NM)                   echo "llvm-nm$( bare_tool_names_ok && echo ' nm')" ;;
        UNIFDEF)              echo "unifdef" ;;
        DSYMUTIL)             echo "llvm-dsymutil$( bare_tool_names_ok && echo ' dsymutil')" ;;
        NMEDIT)               echo "llvm-nmedit$( bare_tool_names_ok && echo ' nmedit')" ;;
        GIT)                  echo "git" ;;
        SCAN_BUILD)           echo "scan-build" ;;
        CTFINSERT)            echo "ctf_insert" ;;
        CTFCONVERT)           echo "ctfconvert" ;;
        CTFMERGE)             echo "ctfmerge" ;;
        CTFDUMP)              echo "ctfdump" ;;
        DOCC)                 echo "docc" ;;
        PYTHON)               echo "python3 python" ;;
        OBJDUMP)              echo "llvm-objdump$( [ "$host_os" = Darwin ] && echo ' objdump')" ;;
        LD)                   echo "ld64.lld ld.lld$( bare_tool_names_ok && echo ' ld')" ;;
        AR)                   echo "llvm-ar$( bare_tool_names_ok && echo ' ar')" ;;
        OBJCOPY)              echo "llvm-objcopy$( bare_tool_names_ok && echo ' objcopy')" ;;
        LLVM_CONFIG)          echo "llvm-config llvm-config-19 llvm-config-18 llvm-config-17 llvm-config-16 llvm-config-15" ;;
        PLUTIL)               echo "plutil plistutil" ;;
        HOST_CC)              echo "clang clang-19 clang-18 clang-17 clang-16 clang-15 clang-14" ;;
        HOST_FLEX)            echo "flex" ;;
        HOST_BISON)           echo "bison" ;;
        HOST_GM4)             echo "gm4 m4" ;;
        HOST_CODESIGN)        echo "codesign" ;;
        HOST_CODESIGN_ALLOCATE) echo "codesign_allocate" ;;
        *)                    echo "" ;;
    esac
}

# Tools exported to make: each is read by makedefs/MakeInc.cmd behind an
# `origin` check, so an environment value is honoured without patching XNU.
XNU_TOOL_VARS="CC CXX MIG MIGCOM IIG STRIP LIPO LIBTOOL OTOOL NM UNIFDEF
DSYMUTIL NMEDIT GIT SCAN_BUILD CTFINSERT CTFCONVERT CTFMERGE CTFDUMP DOCC
PYTHON OBJDUMP PLUTIL HOST_CC HOST_FLEX HOST_BISON HOST_GM4 HOST_CODESIGN
HOST_CODESIGN_ALLOCATE"

# Tools inspected and reported, but only exported when the user named them:
# XNU defines LD itself (LD = $(KC++) -nostdlib), so exporting an auto-detected
# LD would change link behaviour.
INFO_TOOL_VARS="LD AR OBJCOPY LLVM_CONFIG"

ALL_TOOL_VARS="$XNU_TOOL_VARS $INFO_TOOL_VARS"

tool_required() {
    case $1 in
        # Clang compiles both the SETUP/ host generators and the kernel;
        # mig/migcom, cctools libtool, nm, strip, dsymutil and unifdef are used
        # by the ordinary `all` target, and plutil converts symbolset plists.
        CC|CXX|MIG|MIGCOM|LIBTOOL|NM|STRIP|DSYMUTIL|UNIFDEF|PLUTIL) return 0 ;;
        HOST_CC|HOST_FLEX|HOST_BISON|HOST_GM4) return 0 ;;
        *) return 1 ;;
    esac
}

tool_purpose() {
    case $1 in
        CC)            echo "kernel C compiler (Darwin-targeting clang)" ;;
        CXX)           echo "kernel C++ compiler and link driver" ;;
        MIG)           echo "Mach interface generator (Mach.defs -> sources)" ;;
        MIGCOM)        echo "MIG backend used by mig" ;;
        IIG)           echo "DriverKit interface generator (DriverKit only)" ;;
        STRIP)         echo "Mach-O strip" ;;
        LIPO)          echo "fat binary manipulation" ;;
        LIBTOOL)       echo "Apple libtool (-static/-filelist), cctools" ;;
        OTOOL)         echo "Mach-O inspection" ;;
        NM)            echo "Mach-O/ELF symbol table dumper" ;;
        UNIFDEF)       echo "header pre-processing for exporthdrs" ;;
        DSYMUTIL)      echo "DWARF .dSYM bundle generation" ;;
        NMEDIT)        echo "Mach-O symbol editing" ;;
        GIT)           echo "source revision metadata" ;;
        SCAN_BUILD)    echo "Clang static analyzer driver (analyze target)" ;;
        CTFINSERT)     echo "CTF section insertion" ;;
        CTFCONVERT)    echo "DWARF -> CTF conversion" ;;
        CTFMERGE)      echo "CTF merging" ;;
        CTFDUMP)       echo "CTF inspection" ;;
        DOCC)          echo "documentation compiler" ;;
        PYTHON)        echo "build helper scripts" ;;
        OBJDUMP)       echo "object dumping" ;;
        LD)            echo "linker (XNU links through the CXX driver)" ;;
        AR)            echo "archiver" ;;
        OBJCOPY)       echo "object copying" ;;
        LLVM_CONFIG)   echo "LLVM installation probes" ;;
        PLUTIL)        echo "property list extraction/conversion" ;;
        HOST_CC)       echo "host compiler for SETUP/ generators" ;;
        HOST_FLEX)     echo "host lexer for SETUP/config" ;;
        HOST_BISON)    echo "host parser for SETUP/config" ;;
        HOST_GM4)      echo "host m4 for host flex" ;;
        HOST_CODESIGN) echo "host code signing of SETUP tools" ;;
        HOST_CODESIGN_ALLOCATE) echo "codesign_allocate for host signing" ;;
        *)             echo "" ;;
    esac
}

user_tool() {
    case $1 in
        CC)             printf '%s\n' "$USER_CC" ;;
        CXX)            printf '%s\n' "$USER_CXX" ;;
        LD)             printf '%s\n' "$USER_LD" ;;
        AR)             printf '%s\n' "$USER_AR" ;;
        NM)             printf '%s\n' "$USER_NM" ;;
        STRIP)          printf '%s\n' "$USER_STRIP" ;;
        OBJCOPY)        printf '%s\n' "$USER_OBJCOPY" ;;
        OBJDUMP)        printf '%s\n' "$USER_OBJDUMP" ;;
        LLVM_CONFIG)    printf '%s\n' "$USER_LLVM_CONFIG" ;;
        *)              printf '\n' ;;
    esac
}

TOOL_PATH_OF=""
find_tool() { # find_tool <VAR>
    var=$1
    explicit=$(user_tool "$var")
    if [ -n "$explicit" ]; then
        case $explicit in
            /*)
                if [ -x "$explicit" ]; then TOOL_PATH_OF=$explicit; return 0; fi
                ;;
            *)
                if [ -n "$TOOLCHAIN_BIN" ] && [ -x "$TOOLCHAIN_BIN/$explicit" ]; then
                    TOOL_PATH_OF=$TOOLCHAIN_BIN/$explicit
                    return 0
                fi
                if command -v "$explicit" >/dev/null 2>&1; then
                    TOOL_PATH_OF=$(command -v "$explicit")
                    return 0
                fi
                ;;
        esac
        TOOL_PATH_OF=""
        return 1
    fi

    for cand in $(tool_candidates "$var"); do
        if [ -n "$TOOLCHAIN_BIN" ] && [ -x "$TOOLCHAIN_BIN/$cand" ]; then
            TOOL_PATH_OF=$TOOLCHAIN_BIN/$cand
            return 0
        fi
        # Xcode-style toolchains keep helpers such as migcom in libexec.
        if [ -n "$TOOLCHAIN_LIBEXEC" ] && [ -x "$TOOLCHAIN_LIBEXEC/$cand" ]; then
            TOOL_PATH_OF=$TOOLCHAIN_LIBEXEC/$cand
            return 0
        fi
        if command -v "$cand" >/dev/null 2>&1; then
            TOOL_PATH_OF=$(command -v "$cand")
            return 0
        fi
    done

    # Darwin: fall back to Apple's own public tool discovery.
    if [ "$host_os" = Darwin ] && command -v xcrun >/dev/null 2>&1; then
        first=$(tool_candidates "$var" | awk '{ print $1 }')
        if [ -n "$first" ]; then
            p=$(xcrun --find "$first" 2>/dev/null) || p=""
            if [ -n "$p" ] && [ -x "$p" ]; then
                TOOL_PATH_OF=$p
                return 0
            fi
        fi
    fi
    TOOL_PATH_OF=""
    return 1
}

tool_version_of() {
    path=$1
    var=$2
    [ -n "$path" ] || return 1
    case $var in
        HOST_FLEX|HOST_BISON|HOST_GM4) out=$("$path" --version 2>/dev/null) ;;
        LIBTOOL|OTOOL|NM|STRIP|OBJDUMP|LD) out=$("$path" -v 2>/dev/null || "$path" --version 2>/dev/null) ;;
        *) out=$("$path" --version 2>/dev/null) ;;
    esac
    printf '%s\n' "$out" | head -n 1
}

RESOLVED_TOOLS=""
MISSING_REQUIRED=""
MISSING_OPTIONAL=""
resolve_toolchain() {
    RESOLVED_TOOLS=""
    MISSING_REQUIRED=""
    MISSING_OPTIONAL=""
    for var in $ALL_TOOL_VARS; do
        if find_tool "$var"; then
            RESOLVED_TOOLS="$RESOLVED_TOOLS $var"
            eval "RESOLVED_$var=\$TOOL_PATH_OF"
        else
            eval "RESOLVED_$var="
            if tool_required "$var"; then
                MISSING_REQUIRED="$MISSING_REQUIRED $var"
            else
                MISSING_OPTIONAL="$MISSING_OPTIONAL $var"
            fi
        fi
    done
    # The host generator compiler must emit binaries that run on this host.  An
    # explicitly configured one always wins over the discovered one.
    if [ -n "$HOST_CC_IN" ]; then
        case $HOST_CC_IN in
            /*) RESOLVED_HOST_CC=$HOST_CC_IN ;;
            *)  if command -v "$HOST_CC_IN" >/dev/null 2>&1; then
                    RESOLVED_HOST_CC=$(command -v "$HOST_CC_IN")
                else
                    RESOLVED_HOST_CC=$HOST_CC_IN
                fi ;;
        esac
        MISSING_REQUIRED=$(printf '%s' "$MISSING_REQUIRED" | sed 's/ HOST_CC//')
    fi
    # SETUP/ tools are not code signed outside Darwin.  /bin/true is an
    # explicit no-op for the signing step (nothing is signed), not a substitute
    # codesigner; the file that would be signed is still written normally.
    if [ -z "${RESOLVED_HOST_CODESIGN:-}" ] && [ "$host_os" != Darwin ] && [ -x /bin/true ]; then
        RESOLVED_HOST_CODESIGN=/bin/true
        # It is no longer "missing": the signing step is a documented no-op.
        MISSING_REQUIRED=$(printf '%s' "$MISSING_REQUIRED" | sed 's/ HOST_CODESIGN//')
        MISSING_OPTIONAL=$(printf '%s' "$MISSING_OPTIONAL" | sed 's/ HOST_CODESIGN//')
    fi
    if [ -z "${RESOLVED_HOST_CODESIGN_ALLOCATE:-}" ]; then
        RESOLVED_HOST_CODESIGN_ALLOCATE=${RESOLVED_HOST_CODESIGN:-}
    fi
    MISSING_REQUIRED=$(printf '%s' "$MISSING_REQUIRED" | sed 's/^ *//')
    MISSING_OPTIONAL=$(printf '%s' "$MISSING_OPTIONAL" | sed 's/^ *//')
    # Prefer the repository's iig stub on non-Darwin hosts so the DriverKit
    # headers can be generated without Apple's iig.
    if [ -x "$SRCROOT_DEFAULT/tools/portable/iig" ]; then
        RESOLVED_IIG="$SRCROOT_DEFAULT/tools/portable/iig"
    fi
}

# ---------------------------------------------------------------------------
# xcrun compatibility
#
# makedefs/MakeInc.cmd resolves the SDK, the platform and every tool through
# xcrun.  Because this adapter supplies all of those, xcrun is not consulted;
# when a code path still calls it, point XCRUN at tools/portable/xcrun so a
# non-Darwin host degrades to PATH/SDK lookups instead of failing.
# ---------------------------------------------------------------------------

resolve_xcrun() {
    XCRUN_PATH=""
    if [ -n "$XCRUN_IN" ]; then
        XCRUN_PATH=$XCRUN_IN
        case $XCRUN_PATH in
            /*) ;;
            *)  if command -v "$XCRUN_PATH" >/dev/null 2>&1; then
                    XCRUN_PATH=$(command -v "$XCRUN_PATH")
                fi ;;
        esac
        return 0
    fi
    if command -v xcrun >/dev/null 2>&1; then
        XCRUN_PATH=$(command -v xcrun)
        return 0
    fi
    shim=$SRCROOT_DEFAULT/tools/portable/xcrun
    if [ -x "$shim" ]; then
        XCRUN_PATH=$shim
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# The make plan
#
# Two channels to make:
#   PLAN_ENV   variables XNU reads with `origin` checks (SDKROOT_RESOLVED, CC,
#              PLATFORM, RC_DARWIN_KERNEL_VERSION, ...) - passed via env(1).
#   PLAN_ARGS  variables XNU assigns unconditionally (MEMORY_SIZE, MAKEJOBS,
#              SYSCTL_HW_*) - passed on the make command line.
# ---------------------------------------------------------------------------

PLAN_ENV=()
PLAN_ARGS=()
MAKE_BIN=""

make_bin() {
    if [ -n "${MAKE:-}" ] && command -v "${MAKE}" >/dev/null 2>&1; then
        printf '%s\n' "$MAKE"
    elif command -v make >/dev/null 2>&1; then
        command -v make
    elif command -v gmake >/dev/null 2>&1; then
        command -v gmake
    else
        printf '\n'
    fi
}

build_make_plan() {
    MAKE_BIN=$(make_bin)
    [ -n "$MAKE_BIN" ] || die 4 "no 'make' found in PATH"

    RC_DARWIN_KERNEL_VERSION=${RC_DARWIN_KERNEL_VERSION:-$XNU_VERSION_STAMP}

    # Host capacities and host OS version: XNU reads these through sysctl and
    # sw_vers, which do not exist outside Darwin.  Supplying them explicitly
    # keeps the makefiles untouched and parallel-kernel scheduling bounded.
    MEMORY_SIZE=$(host_memory_bytes)
    HOST_OS_VERSION=${HOST_OS_VERSION:-${SDK_VERSION:-11.0}}

    PLAN_ENV=()
    PLAN_ARGS=()

    add_env() { PLAN_ENV+=("$1=$2"); }
    add_arg() { PLAN_ARGS+=("$1=$2"); }

    # --- source / output layout --------------------------------------------
    add_env VERSDIR "$SRCROOT_DEFAULT"
    add_env SRCROOT "$SRCROOT_DEFAULT"
    add_env OBJROOT "$OBJROOT_DIR"
    add_env SYMROOT "$SYMROOT_DIR"
    add_env DSTROOT "$DSTROOT_DIR"

    # --- target ------------------------------------------------------------
    add_env ARCH_CONFIGS "$ARCH_CONFIGS"
    add_env KERNEL_CONFIGS "$KERNEL_CONFIGS"
    add_env MACHINE_CONFIGS "$MACHINE_CONFIGS"
    add_env PLATFORM "$PLATFORM"
    add_env PLATFORMPATH ""

    # --- SDK / KDK ---------------------------------------------------------
    add_env SDKROOT "${SDK_DIR:-/}"
    add_env SDKROOT_RESOLVED "${SDK_DIR:-/}"

    add_env SDKVERSION "$SDK_VERSION"
    # XNU builds its host generators against HOST_SDKROOT because they are
    # Darwin tools that include <libc.h>/<mach-o/*>; on Darwin the adapter
    # points this at the same SDK, which is what makedefs expects.
    add_env HOST_SDKROOT "${SDK_DIR:-/}"
    add_env HOST_SDKROOT_RESOLVED "${SDK_DIR:-/}"
    add_env KDKROOT "${KDK_DIR:-}"
    add_env RC_DARWIN_KERNEL_VERSION "$RC_DARWIN_KERNEL_VERSION"
    add_env HOST_OS_VERSION "$HOST_OS_VERSION"

    # --- tools -------------------------------------------------------------
    for var in $XNU_TOOL_VARS; do
        eval "val=\${RESOLVED_$var:-}"
        [ -n "$val" ] && add_env "$var" "$val"
    done
    for var in $INFO_TOOL_VARS; do
        [ -n "$(user_tool "$var")" ] || continue
        eval "val=\${RESOLVED_$var:-}"
        [ -n "$val" ] && add_env "$var" "$val"
    done
    [ -n "${XCRUN_PATH:-}" ] && add_env XCRUN "$XCRUN_PATH"

    # --- values make assigns unconditionally -------------------------------
    add_arg MAKEJOBS "--jobs=$JOBS"
    add_arg MEMORY_SIZE "$MEMORY_SIZE"
    add_arg SYSCTL_HW_LOGICALCPU "$CPU_COUNT"
    add_arg SYSCTL_HW_PHYSICALCPU "$CPU_COUNT"

    # Darwin-only debug artifact.  XNU links the kernel on every host, but on a
    # non-Darwin host the dSYM bundle would be produced by the osxcross copy of
    # dsymutil, which cannot read the linked image, so the portable build records
    # an empty bundle there.  This only affects debug symbols, never the kernel
    # itself.  CTF conversion (ctfconvert/ctfmerge/ctfinsert) likewise depends
    # on Apple's LLVM runtimes rather than the toolchain, so a non-Darwin host
    # records no CTF either; the resulting kernel is otherwise identical (see
    # config/MASTER in MakeInc.def).  On Darwin both keep their defaults.
    if [ "$host_os" != Darwin ]; then
        add_arg BUILD_DSYM 0
        add_arg DO_CTFMERGE 0
    fi

    for kv in ${MAKE_EXTRA[@]+"${MAKE_EXTRA[@]}"}; do
        add_arg "${kv%%=*}" "${kv#*=}"
    done
}

write_config_files() {
    mkdir -p "$CONFIG_DIR" "$LOGS_DIR" "$OBJROOT_DIR" "$SYMROOT_DIR" "$DSTROOT_DIR" "$ARTIFACTS_DIR" || \
        die 3 "cannot create output directory layout under $OUT_DIR"

    : >"$CONFIG_DIR/env-vars"
    for line in ${PLAN_ENV[@]+"${PLAN_ENV[@]}"}; do
        printf '%s\n' "$line" >>"$CONFIG_DIR/env-vars"
    done
    : >"$CONFIG_DIR/make-args"
    for line in ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"}; do
        printf '%s\n' "$line" >>"$CONFIG_DIR/make-args"
    done

    # Sourcing this file reproduces the build environment exactly.
    {
        printf '#!/bin/sh\n'
        printf '# Generated by %s %s for %s\n' "$ADAPTER_NAME" "$ADAPTER_VERSION" "$TARGET"
        printf '# Resolved build environment; source it to reproduce this build.\n'
        for line in ${PLAN_ENV[@]+"${PLAN_ENV[@]}"}; do
            value=${line#*=}
            printf "%s='%s'\n" "${line%%=*}" "$(printf '%s' "$value" | sed "s/'/'\\\\''/g")"
            printf 'export %s\n' "${line%%=*}"
        done
    } >"$CONFIG_DIR/build-env"
    chmod +x "$CONFIG_DIR/build-env" 2>/dev/null || true

    printf 'make%s %s\n' "$(make_args_string)" "$TARGET" >"$CONFIG_DIR/make-command"
}

# ---------------------------------------------------------------------------
# Metadata
# ---------------------------------------------------------------------------

make_args_string() {
    s=""
    for line in ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"}; do
        s="$s $line"
    done
    printf '%s' "$s"
}

tool_metadata_json() {
    var=$1
    eval "path=\${RESOLVED_$var:-}"
    if [ -n "$path" ]; then
        ver=$(tool_version_of "$path" "$var")
        printf '{"path": %s, "version": %s}' "$(json_str "$path")" "$(json_str_or_null "$ver")"
    else
        printf '{"path": null, "version": null}'
    fi
}

# The information shared by build-info.json and `doctor --json`.  Both
# documents are emitted from this one definition so the two schemas cannot
# drift apart.  Every member printed here ends with a comma; the caller adds
# its own final member.
json_core_fields() { # json_core_fields <indent>
    ind=$1
    printf '%s"adapter": {"name": %s, "version": %s},\n' "$ind" \
        "$(json_str "$ADAPTER_NAME")" "$(json_str "$ADAPTER_VERSION")"
    printf '%s"source": {"root": %s, "revision": %s, "revision_full": %s, "tag": %s, "dirty": %s, "xnu_version": %s},\n' "$ind" \
        "$(json_str "$SRCROOT_DEFAULT")" "$(json_str_or_null "$(source_revision)")" \
        "$(json_str_or_null "$(source_revision_full)")" "$(json_str_or_null "$(source_tag)")" \
        "$(json_bool "$(source_dirty)")" "$(json_str "${RC_DARWIN_KERNEL_VERSION:-}")"
    printf '%s"host": {"os": %s, "distro": %s, "arch": %s, "cpu_count": %s, "memory_bytes": %s, "make": %s},\n' "$ind" \
        "$(json_str "$host_os")" "$(json_str "$(host_distro)")" "$(json_str "$host_arch")" \
        "$CPU_COUNT" "$(host_memory_bytes)" "$(json_str_or_null "$MAKE_BIN")"
    printf '%s"target": {"arch": %s, "architecture_configs": %s, "platform": %s, "kernel_configs": %s, "machine_configs": %s, "make_target": %s},\n' "$ind" \
        "$(json_str "$ARCH")" "$(json_str "$ARCH_CONFIGS")" "$(json_str "$PLATFORM")" \
        "$(json_str "$KERNEL_CONFIGS")" "$(json_str "$MACHINE_CONFIGS")" "$(json_str "$TARGET")"
    printf '%s"sdk": {"present": %s, "kind": %s, "root": %s, "version": %s, "xnu_version": %s, "contents": %s},\n' "$ind" \
        "$(json_bool "$SDK_PRESENT")" "$(json_str "$SDK_KIND")" "$(json_str_or_null "$SDK_DIR")" \
        "$(json_str_or_null "$SDK_VERSION")" "$(json_str_or_null "$SDK_KERNEL_VERSION")" \
        "$(json_str "$(printf '%s' "$SDK_LAYOUT" | tr '\n' ' ')")"
    printf '%s"kdk": {"present": %s, "root": %s, "version": %s, "contents": %s},\n' "$ind" \
        "$(json_bool "$KDK_PRESENT")" "$(json_str_or_null "$KDK_DIR")" \
        "$(json_str_or_null "$KDK_VERSION")" \
        "$(json_str "$(printf '%s' "$KDK_LAYOUT" | tr '\n' ' ')")"
    printf '%s"version_source": %s,\n' "$ind" "$(json_str "${XNU_VERSION_SOURCE:-unknown}")"
    printf '%s"toolchain": {\n' "$ind"
    printf '%s  "directory": %s,\n' "$ind" "$(json_str_or_null "$TOOLCHAIN")"
    printf '%s  "xcrun": %s,\n' "$ind" "$(json_str_or_null "${XCRUN_PATH:-}")"
    printf '%s  "missing_required": [%s],\n' "$ind" "$(json_list "$MISSING_REQUIRED")"
    printf '%s  "missing_optional": [%s],\n' "$ind" "$(json_list "$MISSING_OPTIONAL")"
    printf '%s  "tools": {\n' "$ind"
    jt_first=1
    for var in $ALL_TOOL_VARS; do
        [ "$jt_first" -eq 1 ] || printf ',\n'
        jt_first=0
        printf '%s    %s: %s' "$ind" "$(json_str "$var")" "$(tool_metadata_json "$var")"
    done
    printf '\n%s  }\n' "$ind"
    printf '%s},\n' "$ind"
    printf '%s"output": {"root": %s, "obj": %s, "sym": %s, "dst": %s, "logs": %s, "artifacts": %s, "config": %s},\n' "$ind" \
        "$(json_str "$OUT_DIR")" "$(json_str "$OBJROOT_DIR")" "$(json_str "$SYMROOT_DIR")" \
        "$(json_str "$DSTROOT_DIR")" "$(json_str "$LOGS_DIR")" "$(json_str "$ARTIFACTS_DIR")" \
        "$(json_str "$CONFIG_DIR")"
}

write_build_info() { # write_build_info <status> [exit-code]
    status=$1
    exit_code=${2:-}
    [ -d "$OUT_DIR" ] || mkdir -p "$OUT_DIR" || die 3 "cannot create $OUT_DIR"
    f=$OUT_DIR/build-info.json
    tmp=$f.tmp

    {
        printf '{\n'
        printf '  "schema_version": %s,\n' "$BUILD_INFO_SCHEMA"
        printf '  "generated_at": %s,\n' "$(json_str "$(date -u '+%Y-%m-%dT%H:%M:%SZ')")"
        printf '  "status": %s,\n' "$(json_str "$status")"
        json_core_fields "  "
        if [ -n "$exit_code" ]; then
            printf '  "build": {"command": %s, "log": %s, "exit_code": %s, "dry_run": %s, "artifacts": [%s]},\n' \
                "$(json_str "make$(make_args_string) $TARGET")" \
                "$(json_str_or_null "${BUILD_LOG:-}")" "$exit_code" "$(json_bool "$DRY_RUN")" \
                "$(printf '%s\n' "${BUILD_ARTIFACTS:-}" | tr ' ' '\n' | while IFS= read -r a; do
                       [ -n "$a" ] && printf '%s, ' "$(json_str "$a")"
                   done | sed 's/, $//')"
        else
            printf '  "build": null,\n'
        fi
        printf '  "notes": %s\n' "$(json_str "${BUILD_NOTES:-}")"
        printf '}\n'
    } >"$tmp"
    mv "$tmp" "$f"
}

# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------

configuration_summary() {
    msg "XNU portable build adapter ${ADAPTER_VERSION}"
    msg ""
    msg "host:      ${host_os} ${host_arch} ($(host_distro)), ${CPU_COUNT} cpus, $(host_memory_mib) MiB"
    msg "source:    ${SRCROOT_DEFAULT} ($(source_tag), $(source_revision))"
    msg "target:    arch=${ARCH_CONFIGS} platform=${PLATFORM} kernel=${KERNEL_CONFIGS} machine=${MACHINE_CONFIGS}"
    if [ "$SDK_PRESENT" = 1 ]; then
        msg "sdk:       ${SDK_DIR} (kind=${SDK_KIND}, version=${SDK_VERSION:-unknown}, xnu=${SDK_KERNEL_VERSION:-unknown})"
    else
        msg "sdk:       none configured"
    fi
    if [ "$KDK_PRESENT" = 1 ]; then
        msg "kdk:       ${KDK_DIR} (version=${KDK_VERSION:-unknown})"
    else
        msg "kdk:       none configured"
    fi
    msg "xnu vers:  ${RC_DARWIN_KERNEL_VERSION:-} (from ${XNU_VERSION_SOURCE})"
    if [ -n "$TOOLCHAIN" ]; then
        msg "toolchain: ${TOOLCHAIN}"
    else
        msg "toolchain: host PATH"
    fi
    msg "output:    ${OUT_DIR}"
    msg "jobs:      ${JOBS}"
}

cmd_configure() {
    resolve_sdk_and_kdk
    resolve_toolchain
    resolve_xcrun
    build_make_plan
    write_config_files
    write_build_info configured

    if [ "$JSON" = "1" ]; then
        cat "$OUT_DIR/build-info.json"
    else
        configuration_summary
        msg ""
        msg "configuration written to ${OUT_DIR}/build-info.json and ${CONFIG_DIR}/"
        if [ -n "$MISSING_REQUIRED" ]; then
            warn "required tools missing: ${MISSING_REQUIRED} (see './build.sh doctor')"
        fi
    fi
    return 0
}

doctor_report_text() {
    msg "XNU portable build adapter ${ADAPTER_VERSION} - doctor"
    msg ""
    msg "Host"
    note "os:        ${host_os} ${host_arch}"
    note "distro:    $(host_distro)"
    note "cpus/mem:  ${CPU_COUNT} / $(host_memory_mib) MiB"
    note "make:      ${MAKE_BIN:-missing}"
    msg ""
    msg "Source"
    note "root:      ${SRCROOT_DEFAULT}"
    note "revision:  $(source_tag) ($(source_revision))"
    msg ""
    msg "Target"
    note "arch:      ${ARCH_CONFIGS}"
    note "platform:  ${PLATFORM}"
    note "kernel:    ${KERNEL_CONFIGS}"
    note "machine:   ${MACHINE_CONFIGS}"
    note "make goal: ${TARGET}"
    msg ""
    msg "SDK"
    if [ "$SDK_PRESENT" = 1 ]; then
        note "root:      ${SDK_DIR}"
        note "kind:      ${SDK_KIND}"
        note "version:   ${SDK_VERSION:-unknown}"
        note "xnu vers:  ${SDK_KERNEL_VERSION:-unknown}"
        note "contents:  $(printf '%s' "$SDK_LAYOUT" | tr '\n' ' ')"
    else
        note "root:      (none) - set RAVYNOS_SDK or --sdk"
        note "impact:    compiling without a Darwin sysroot"
    fi
    msg ""
    msg "KDK"
    if [ "$KDK_PRESENT" = 1 ]; then
        note "root:      ${KDK_DIR}"
        note "version:   ${KDK_VERSION:-unknown}"
        note "contents:  $(printf '%s' "$KDK_LAYOUT" | tr '\n' ' ')"
    else
        note "root:      (none, optional)"
    fi
    msg ""
    msg "Toolchain"
    if [ -n "$TOOLCHAIN" ]; then
        note "directory: ${TOOLCHAIN}"
    else
        note "directory: (not set; using PATH)"
    fi
    note "xcrun:     ${XCRUN_PATH:-missing}"
    msg ""
    msg "Tools"
    for var in $ALL_TOOL_VARS; do
        eval "p=\${RESOLVED_$var:-}"
        if [ -n "$p" ]; then
            ver=$(tool_version_of "$p" "$var")
            [ -n "$ver" ] || ver="(version unknown)"
            printf '  [ok]   %-24s %-40s %s\n' "$var" "$p" "$ver"
        elif tool_required "$var"; then
            printf '  [miss] %-24s %-40s REQUIRED - %s\n' "$var" "(not found)" "$(tool_purpose "$var")"
        else
            printf '  [--]   %-24s %-40s optional - %s\n' "$var" "(not found)" "$(tool_purpose "$var")"
        fi
    done
    msg ""
    if [ -n "$MISSING_REQUIRED" ]; then
        msg "Readiness: NOT READY"
        note "missing required tools: ${MISSING_REQUIRED}"
        note "a Darwin-targeting LLVM/Clang, Apple's cctools (mig, libtool),"
        note "llvm utilities and unifdef are required; see BUILDING.md"
    else
        msg "Readiness: READY to attempt a build"
        if [ -n "$MISSING_OPTIONAL" ]; then
            note "optional tools missing: ${MISSING_OPTIONAL}"
        fi
        if [ "$SDK_PRESENT" = 0 ]; then
            note "no SDK configured; compile/link may fail without Darwin headers"
        fi
    fi
}

doctor_report_json() {
    {
        printf '{\n'
        json_core_fields "  "
        printf '  "ready": %s\n' "$(if [ -z "$MISSING_REQUIRED" ]; then printf 'true'; else printf 'false'; fi)"
        printf '}\n'
    }
}

cmd_doctor() {
    resolve_sdk_and_kdk
    resolve_toolchain
    resolve_xcrun
    build_make_plan
    if [ "$JSON" = "1" ]; then
        doctor_report_json
    else
        doctor_report_text
    fi
    if [ -n "$MISSING_REQUIRED" ]; then
        return 4
    fi
    return 0
}

collect_artifacts() {
    BUILD_ARTIFACTS=""
    mkdir -p "$ARTIFACTS_DIR"
    : >"$OUT_DIR/.artifacts.tmp"
    for dir in "$DSTROOT_DIR/System/Library/Kernels" "$SYMROOT_DIR" "$OBJROOT_DIR"; do
        [ -d "$dir" ] || continue
        find "$dir" -maxdepth 3 -type f \( -name 'kernel' -o -name 'kernel.*' -o -name 'mach_kernel' \) \
            ! -name '*.o' ! -name '*.d' ! -name '*.a' 2>/dev/null
    done | while IFS= read -r f; do
        base=$(basename "$f")
        if [ -e "$ARTIFACTS_DIR/$base" ]; then
            base="$base.$(printf '%s' "$f" | cksum | cut -d' ' -f1)"
        fi
        cp "$f" "$ARTIFACTS_DIR/$base" 2>/dev/null && printf '%s\n' "$ARTIFACTS_DIR/$base"
    done >>"$OUT_DIR/.artifacts.tmp"
    BUILD_ARTIFACTS=$(sort -u "$OUT_DIR/.artifacts.tmp" | tr '\n' ' ' | sed 's/ *$//')
    rm -f "$OUT_DIR/.artifacts.tmp"
}

cmd_build() {
    resolve_sdk_and_kdk
    resolve_toolchain
    resolve_xcrun
    build_make_plan
    write_config_files

    timestr=$(date -u '+%Y%m%dT%H%M%SZ')
    BUILD_LOG=$LOGS_DIR/build-${timestr}.log
    write_build_info configured

    msg "XNU portable build adapter ${ADAPTER_VERSION}"
    note "target: arch=${ARCH_CONFIGS} platform=${PLATFORM} kernel=${KERNEL_CONFIGS} machine=${MACHINE_CONFIGS}"
    note "sdk:    ${SDK_DIR:-none}"
    note "make:   ${MAKE_BIN} -j${JOBS} ${TARGET}"
    note "objdir: ${OBJROOT_DIR}"
    note "log:    ${BUILD_LOG}"

    if [ -n "$MISSING_REQUIRED" ]; then
        if [ "$DRY_RUN" = "1" ]; then
            warn "required tools missing (${MISSING_REQUIRED}); dry run continues because it does not compile"
        else
            err "missing required build tools: ${MISSING_REQUIRED}"
            err "run './build.sh doctor' for details; BUILDING.md documents how to install them"
            BUILD_NOTES="aborted before invoking make: missing required tools: ${MISSING_REQUIRED}"
            write_build_info failed 4
            return 4
        fi
    fi
    if [ "$SDK_PRESENT" = 0 ] && [ "$DRY_RUN" != "1" ]; then
        warn "building without an SDK; Darwin headers and kernel libraries will be missing"
    fi

    extra_flags=()
    [ "$DRY_RUN" = "1" ] && extra_flags+=("-n")
    if [ "$VERBOSE" = "1" ]; then
        extra_flags+=("VERBOSE=YES")
    else
        extra_flags+=("QUIET=0")
    fi

    {
        printf '# %s %s\n' "$ADAPTER_NAME" "$ADAPTER_VERSION"
        printf '# %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
        printf '# target: arch=%s platform=%s kernel=%s machine=%s\n' \
            "$ARCH_CONFIGS" "$PLATFORM" "$KERNEL_CONFIGS" "$MACHINE_CONFIGS"
        printf '# make -C %s -r -j%s %s %s %s\n\n' \
            "$SRCROOT_DEFAULT" "$JOBS" "${extra_flags[*]}" "${PLAN_ARGS[*]}" "$TARGET"
    } >"$BUILD_LOG"

    # Pre-create the per-configuration object directories.  XNU's bootstrap
    # creates them itself with mkdir -p, but `make -n` does not execute that
    # recipe, so a dry run would otherwise stop at the first sub-make.
    for kc in $KERNEL_CONFIGS; do
        for ac in $ARCH_CONFIGS; do
            for mc in $MACHINE_CONFIGS; do
                if [ "$mc" = NONE ]; then
                    objcfg="${kc}_${ac}"
                else
                    objcfg="${kc}_${ac}_${mc}"
                fi
                mkdir -p "$OBJROOT_DIR/$objcfg" || die 3 "cannot create $OBJROOT_DIR/$objcfg"
            done
        done
    done

    if [ "$VERBOSE" = "1" ]; then
        env ${PLAN_ENV[@]+"${PLAN_ENV[@]}"} "$MAKE_BIN" -C "$SRCROOT_DEFAULT" -r -j"$JOBS" \
            ${extra_flags[@]+"${extra_flags[@]}"} ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"} "$TARGET" 2>&1 | tee -a "$BUILD_LOG"
        rc=${PIPESTATUS[0]}
    else
        env ${PLAN_ENV[@]+"${PLAN_ENV[@]}"} "$MAKE_BIN" -C "$SRCROOT_DEFAULT" -r -j"$JOBS" \
            ${extra_flags[@]+"${extra_flags[@]}"} ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"} "$TARGET" >>"$BUILD_LOG" 2>&1
        rc=$?
        if [ "$rc" -ne 0 ]; then
            tail -n 30 "$BUILD_LOG"
        fi
    fi

    if [ "$rc" -eq 0 ]; then
        if [ "$DRY_RUN" = "1" ]; then
            BUILD_NOTES="dry run: make accepted the forwarded configuration and reported its actions"
            write_build_info configured "$rc"
            msg ""
            msg "Dry run completed; nothing was compiled. Actions: ${BUILD_LOG}"
            return 0
        fi
        collect_artifacts
        BUILD_NOTES=""
        write_build_info built "$rc"
        msg ""
        if [ -n "$BUILD_ARTIFACTS" ]; then
            msg "Artifacts:"
            for a in $BUILD_ARTIFACTS; do
                note "$a"
            done
        else
            note "make succeeded but no kernel image was found under ${OUT_DIR}"
        fi
        msg "Log: ${BUILD_LOG}"
        return 0
    fi

    BUILD_NOTES="make failed with exit status ${rc}; see the log for the first error"
    write_build_info failed "$rc"
    msg ""
    err "build failed (make exit status ${rc})"
    note "first error lines:"
    grep -n -m 5 -E '(^|: )(error|Error|fatal error|make\[[0-9]+\]: \*\*\*)' "$BUILD_LOG" 2>/dev/null | \
        head -n 5 | sed 's/^/    /' || true
    note "full log: ${BUILD_LOG}"
    return 1
}

cmd_clean() {
    resolve_sdk_and_kdk
    resolve_toolchain
    build_make_plan
    mkdir -p "$LOGS_DIR" "$OBJROOT_DIR" "$SYMROOT_DIR" "$DSTROOT_DIR" || die 3 "cannot create $OUT_DIR"

    msg "Removing build products via XNU's own clean target..."
    env ${PLAN_ENV[@]+"${PLAN_ENV[@]}"} "$MAKE_BIN" -C "$SRCROOT_DEFAULT" -r -j"$JOBS" \
        ${PLAN_ARGS[@]+"${PLAN_ARGS[@]}"} clean >>"$LOGS_DIR/clean.log" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ]; then
        warn "make clean reported failures (see $LOGS_DIR/clean.log); removing object trees directly"
    fi

    rm -rf "$OBJROOT_DIR" "$SYMROOT_DIR" "$DSTROOT_DIR" "$ARTIFACTS_DIR"
    mkdir -p "$OBJROOT_DIR" "$SYMROOT_DIR" "$DSTROOT_DIR" "$ARTIFACTS_DIR"
    rm -f "$LOGS_DIR"/build-*.log "$LOGS_DIR/clean.log"
    write_build_info configured
    msg "Cleaned ${OUT_DIR}/{obj,staging,artifacts,logs}; configuration metadata kept."
    return 0
}

cmd_distclean() {
    if [ -d "$OUT_DIR" ]; then
        msg "Removing ${OUT_DIR}"
        rm -rf "$OUT_DIR"
    else
        msg "Nothing to remove (${OUT_DIR} does not exist)."
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

validate_configuration

case $COMMAND in
    configure) cmd_configure ;;
    build)     cmd_build ;;
    clean)     cmd_clean ;;
    distclean) cmd_distclean ;;
    doctor)    cmd_doctor ;;
    *)         usage_error "unhandled command '${COMMAND}'" ;;
esac
exit $?
