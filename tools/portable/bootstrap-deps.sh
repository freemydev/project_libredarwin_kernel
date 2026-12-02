#!/usr/bin/env bash
#
# bootstrap-deps.sh - provision the host dependencies needed to build XNU on a
# Linux host with the portable build adapter (build.sh).
#
# Everything this script does is a *host preparation* step; it touches no file
# in the source tree and it never changes how XNU itself is compiled.  It
# produces one self-contained prefix directory:
#
#   <prefix>/ravynOS.platform          ravynOS SDK (the sysroot)
#   <prefix>/ravyn-tc                  ravynOS Linux-hosted Apple toolchain
#   <prefix>/hostdeps                  host tools extracted without root
#   <prefix>/pyenv                     Python venv holding cmake (osxcross build)
#   <prefix>/osxcross                  osxcross (cctools + ld64) build
#   <prefix>/xnutc/bin                 the wrapper toolchain passed to build.sh
#   <prefix>/hostclang/bin             host clang used by the osxcross driver
#   <prefix>/env.sh                    exports for a build shell
#
# The prefix defaults to ${TMPDIR:-/tmp}/xnu-portable-deps.  It is build
# *output*, not source: keep it out of the repository.
#
# Why osxcross is involved at all: XNU's own makefiles drive clang with Darwin
# flags and then link with Apple's ld64 through libtool.  A plain LLVM install
# has neither a Darwin assembler/linker driver nor ld64.  osxcross supplies
# cctools (ld64, libtool, nm, strip, ...) as Linux executables, and the ravynOS
# toolchain supplies an Apple clang 17 for the target plus mig/migcom and the
# other Darwin host tools.
#
# Stages are resumable: each one drops a stamp file in <prefix>/.stamps and is
# skipped if the stamp and its expected output exist.  Re-run with --force to
# redo a stage, or --phase to run just one.
#
# Copyright (C) 2026 the XNU portable build adapter contributors.
# SPDX-License-Identifier: BSD-2-Clause

set -u
set -o pipefail

PROG=${0##*/}
VERSION=1.0.0

# ---------------------------------------------------------------------------
# Source of the toolchain pieces (override with flags or environment)
# ---------------------------------------------------------------------------

RAVYN_RELEASE=https://github.com/ravynsoft/ravynos/releases/download
SDK_URL=${RAVYNOS_SDK_URL:-$RAVYN_RELEASE/SDK_0.7.0.1/SDK_0.7.0.1.tar.xz}
TOOLCHAIN_URL=${RAVYNOS_TOOLCHAIN_URL:-$RAVYN_RELEASE/linux_tc_0.2/ravynOS_Toolchain_Linux_x86.tar.xz}
OSXCROSS_REPO=${OSXCROSS_REPO:-https://github.com/tpoechtrager/osxcross}
OSXCROSS_REF=${OSXCROSS_REF:-master}
OSXCROSS_TRIPLE=${OSXCROSS_TRIPLE:-x86_64-apple-darwin19}

# Installed name of the SDK inside osxcross.  clang infers the target platform
# from the sysroot's directory name, so the ravynOS SDK is installed under a
# macOS SDK name: with the original "ravynOS.sdk" name, clang decides the
# sysroot belongs to platform "ravynOS" and rejects it with
# -Werror,-Wincompatible-sysroot.
SDK_INSTALL_NAME=${SDK_INSTALL_NAME:-MacOSX10.15.sdk}

# Host packages extracted into <prefix>/hostdeps (from the distribution's own
# repositories, via `apt-get download`, so no root is needed).
HOST_PACKAGES=(
    tcsh bison m4 flex patch
    libxml2-dev libssl-dev zlib1g-dev libicu-dev liblzma-dev libbz2-dev
    libxml2 zlib1g libbz2-1.0 liblzma5 libicu74 libssl3t64
)

PREFIX=${XNU_DEPS_PREFIX:-${TMPDIR:-/tmp}/xnu-portable-deps}
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}
FORCE=0
ONLY_PHASES=""

usage() {
    cat <<EOF
$PROG $VERSION - provision the host dependencies for building XNU off-Darwin

Usage:
  $PROG [options]

Options:
  --prefix DIR           Installation prefix (default: $PREFIX)
  --jobs N               Parallel jobs for the osxcross build (default: $JOBS)
  --phase NAME           Run only this stage (repeatable).  Stages:
                         ravyn, hostdeps, cmake, osxcross, sdk, toolchain
  --force                Redo stages even when their stamp exists
  --sdk-url URL          ravynOS SDK tarball (default: $SDK_URL)
  --toolchain-url URL    ravynOS Linux toolchain tarball
  --osxcross-repo URL    osxcross git repository (default: $OSXCROSS_REPO)
  --osxcross-ref REF     osxcross branch/tag/commit (default: $OSXCROSS_REF)
  -h, --help             Show this help

Environment: XNU_DEPS_PREFIX, JOBS, RAVYNOS_SDK_URL, RAVYNOS_TOOLCHAIN_URL,
OSXCROSS_REPO, OSXCROSS_REF, OSXCROSS_TRIPLE, SDK_INSTALL_NAME

After a successful run:
  . $PREFIX/env.sh
  ./build.sh doctor --arch X86_64
  ./build.sh build  --arch X86_64 --config DEVELOPMENT --out-dir build-osxcross
EOF
}

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------

step()  { printf '\n==> %s\n' "$*"; }
info()  { printf '    %s\n' "$*"; }
warn()  { printf '%s: warning: %s\n' "$PROG" "$*" >&2; }
die()   { printf '%s: error: %s\n' "$PROG" "$*" >&2; exit 1; }

# run CMD...: run something noisy, keeping its output for the failure message.
run() {
    local log=$PREFIX/logs/$(printf '%s' "$1" | tr / _).log
    mkdir -p "$PREFIX/logs"
    if ! "$@" >>"$log" 2>&1; then
        printf '%s: command failed: %s\n' "$PROG" "$*" >&2
        printf '%s: last 30 lines of %s:\n' "$PROG" "$log" >&2
        tail -n 30 "$log" >&2
        exit 1
    fi
}

have() { command -v "$1" >/dev/null 2>&1; }

fetch() { # fetch URL DEST
    local url=$1 dest=$2
    if [ -s "$dest" ]; then
        info "already downloaded: ${dest##*/}"
        return 0
    fi
    info "downloading ${url##*/}"
    mkdir -p "$(dirname "$dest")"
    if have curl; then
        curl -fL --retry 3 --connect-timeout 20 -C - -o "$dest.part" "$url" \
            && mv "$dest.part" "$dest" || die "download failed: $url"
    elif have wget; then
        wget -c -O "$dest.part" "$url" && mv "$dest.part" "$dest" \
            || die "download failed: $url"
    else
        die "need curl or wget to download $url"
    fi
}

stamped() { # stamped NAME OUTPUT...
    [ "$FORCE" = 1 ] && return 1
    [ -f "$PREFIX/.stamps/$1" ] || return 1
    shift
    local p
    for p in "$@"; do [ -e "$p" ] || return 1; done
    return 0
}

stamp() { mkdir -p "$PREFIX/.stamps"; date -u +%Y-%m-%dT%H:%M:%SZ >"$PREFIX/.stamps/$1"; }

phase_wanted() {
    [ -z "$ONLY_PHASES" ] && return 0
    case " $ONLY_PHASES " in *" $1 "*) return 0 ;; esac
    return 1
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------

while [ $# -gt 0 ]; do
    case $1 in
        --prefix)         PREFIX=$2; shift 2 ;;
        --prefix=*)       PREFIX=${1#*=}; shift ;;
        --jobs|-j)        JOBS=$2; shift 2 ;;
        --jobs=*)         JOBS=${1#*=}; shift ;;
        --phase)          ONLY_PHASES="$ONLY_PHASES $2"; shift 2 ;;
        --phase=*)        ONLY_PHASES="$ONLY_PHASES ${1#*=}"; shift ;;
        --force)          FORCE=1; shift ;;
        --sdk-url)        SDK_URL=$2; shift 2 ;;
        --toolchain-url)  TOOLCHAIN_URL=$2; shift 2 ;;
        --osxcross-repo)  OSXCROSS_REPO=$2; shift 2 ;;
        --osxcross-ref)   OSXCROSS_REF=$2; shift 2 ;;
        -h|--help)        usage; exit 0 ;;
        *)                usage >&2; die "unknown argument: $1" ;;
    esac
done

case $PREFIX in /*) ;; *) die "--prefix must be an absolute path" ;; esac
mkdir -p "$PREFIX/logs" || die "cannot create $PREFIX"

RAVYN=$PREFIX/ravynOS.platform
RAVYN_TC=$PREFIX/ravyn-tc/Default.xctoolchain
HOSTDEPS=$PREFIX/hostdeps
PYENV=$PREFIX/pyenv
OSXCROSS=$PREFIX/osxcross
XNU_TC=$PREFIX/xnutc
HOSTCLANG=$PREFIX/hostclang
SDK=$OSXCROSS/target/SDK/$SDK_INSTALL_NAME
DEBS=$PREFIX/debs

# ---------------------------------------------------------------------------
# Stage 0: host prerequisites
# ---------------------------------------------------------------------------

check_host() {
    step "checking host prerequisites"
    local missing="" c
    for c in bash tar xz git make python3 dpkg-deb; do
        have "$c" || missing="$missing $c"
    done
    have curl || have wget || missing="$missing curl-or-wget"
    have apt-get || missing="$missing apt-get"
    have gcc || have cc || have clang || missing="$missing acc"
    [ -n "$missing" ] && die "missing host commands:$missing"

    # The osxcross build needs a C/C++ compiler that can target the *host*;
    # the ravynOS toolchain's clang is used for that (see osxcross_env), so a
    # distribution clang or gcc only has to exist as a fallback.
    info "prefix:     $PREFIX"
    info "jobs:       $JOBS"
    info "compiler:   $( { gcc --version 2>/dev/null || clang --version 2>/dev/null; } | head -n 1)"
    info "python:     $(python3 --version 2>&1)"
}

# ---------------------------------------------------------------------------
# Stage 1: ravynOS SDK and Linux toolchain
# ---------------------------------------------------------------------------

ravyn() {
    if stamped ravyn "$RAVYN/Developer/SDKs/ravynOS.sdk" "$RAVYN_TC/usr/bin/clang"; then
        step "ravynOS SDK and toolchain already unpacked"
        return 0
    fi
    step "unpacking the ravynOS SDK and Linux toolchain"
    local dl=$PREFIX/downloads
    fetch "$SDK_URL" "$dl/$(basename "$SDK_URL")"
    fetch "$TOOLCHAIN_URL" "$dl/$(basename "$TOOLCHAIN_URL")"

    rm -rf "$PREFIX/ravynOS.platform" "$PREFIX/ravyn-tc"
    info "extracting $(basename "$SDK_URL")"
    run tar -xJf "$dl/$(basename "$SDK_URL")" -C "$PREFIX"
    info "extracting $(basename "$TOOLCHAIN_URL")"
    mkdir -p "$PREFIX/ravyn-tc"
    run tar -xJf "$dl/$(basename "$TOOLCHAIN_URL")" -C "$PREFIX/ravyn-tc"
    # The toolchain tarball may unpack either flat or one level down.
    if [ ! -x "$RAVYN_TC/usr/bin/clang" ]; then
        local nested
        nested=$(find "$PREFIX/ravyn-tc" -maxdepth 3 -name 'Default.xctoolchain' -type d | head -n 1)
        [ -n "$nested" ] && [ "$nested" != "$RAVYN_TC" ] \
            && { rm -rf "$PREFIX/ravyn-tc"; mv "$nested/.." "$PREFIX/ravyn-tc"; }
    fi
    [ -x "$RAVYN_TC/usr/bin/clang" ] || die "toolchain tarball has no usr/bin/clang"
    [ -d "$RAVYN/Developer/SDKs/ravynOS.sdk" ] || die "SDK tarball has no ravynOS.sdk"
    stamp ravyn
}

# ---------------------------------------------------------------------------
# Stage 2: host tools, extracted without root
# ---------------------------------------------------------------------------

hostdeps() {
    if stamped hostdeps "$HOSTDEPS/usr/bin/bison" "$HOSTDEPS/bin/tcsh" "$HOSTDEPS/usr/include/libxml2"; then
        step "host tools already extracted"
        export_hostdeps
        return 0
    fi
    step "downloading host tools with apt-get (no root required)"
    local apt=$PREFIX/apt
    mkdir -p "$DEBS" "$apt/lists/partial" "$apt/cache/archives/partial" "$HOSTDEPS"
    local opts=(-o "Dir::State::Lists=$apt/lists" -o "Dir::Cache=$apt/cache"
                -o "Dir::State::status=/var/lib/dpkg/status")

    if ! ls "$apt"/lists/*_Packages >/dev/null 2>&1; then
        info "fetching package indexes"
        run apt-get "${opts[@]}" update
    fi
    info "downloading: ${HOST_PACKAGES[*]}"
    ( cd "$DEBS" && apt-get "${opts[@]}" download "${HOST_PACKAGES[@]}" >>"$PREFIX/logs/apt-download.log" 2>&1 ) \
        || { tail -n 20 "$PREFIX/logs/apt-download.log" >&2; die "apt-get download failed"; }

    info "extracting into $HOSTDEPS"
    local deb
    for deb in "$DEBS"/*.deb; do
        dpkg-deb -x "$deb" "$HOSTDEPS" || die "dpkg-deb -x $deb failed"
    done

    # A package that ships both libfoo.a and libfoo.so makes the linker prefer
    # the static archive, which then needs the static dependencies we do not
    # have (and PIC we do not want here).  Drop archives that have a shared
    # counterpart.
    local a
    while IFS= read -r a; do
        [ -e "${a%.a}.so" ] && rm -f "$a"
    done <<EOF
$(find "$HOSTDEPS" -name '*.a' 2>/dev/null)
EOF

    # tcsh installs into /bin (not /usr/bin) on the distributions this was
    # written against, and the .deb carries no csh alternatives symlink when
    # unpacked by hand -- SETUP/config/doconf needs one.
    local tcsh=$HOSTDEPS/bin/tcsh
    [ -x "$tcsh" ] || tcsh=$HOSTDEPS/usr/bin/tcsh
    [ -x "$tcsh" ] || die "tcsh was not extracted"
    mkdir -p "$HOSTDEPS/bin"
    ln -sf "$tcsh" "$HOSTDEPS/bin/csh"
    stamp hostdeps
    export_hostdeps
}

# Put the extracted tools in front of the search path.  Their libraries are
# not in the loader's default path, hence LD_LIBRARY_PATH.
export_hostdeps() {
    export PATH=$HOSTDEPS/usr/bin:$HOSTDEPS/bin:$PATH
    export LD_LIBRARY_PATH=$HOSTDEPS/usr/lib/x86_64-linux-gnu:$HOSTDEPS/lib/x86_64-linux-gnu:$HOSTDEPS/usr/lib:$HOSTDEPS/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
    export BISON_PKGDATADIR=$HOSTDEPS/usr/share/bison
}

# ---------------------------------------------------------------------------
# Stage 3: cmake for the osxcross build (a pip wheel, no root)
# ---------------------------------------------------------------------------

cmake_stage() {
    if stamped cmake "$PYENV/bin/cmake"; then
        step "cmake already installed"
        return 0
    fi
    step "installing cmake into a private virtualenv"
    if [ ! -x "$PYENV/bin/python" ]; then
        run python3 -m venv "$PYENV"
    fi
    run "$PYENV/bin/pip" install --disable-pip-version-check "cmake<4"
    [ -x "$PYENV/bin/cmake" ] || die "cmake was not installed"
    stamp cmake
}

# ---------------------------------------------------------------------------
# Stage 4: osxcross (cctools + ld64) built from source
# ---------------------------------------------------------------------------

# osxcross compiles its host tools (cctools, ld64, ...) with a compiler of our
# choosing.  A distribution gcc fails its "you must compile this with clang"
# check and, more importantly, cannot use the ravynOS headers cleanly, so the
# ravynOS Linux toolchain clang is used with an explicit host triple.
# The osxcross driver binary shells out to a host "clang" for resource-dir and
# version queries, and its wrapper is what XNU's compiler ultimately is.  The
# ravynOS clang is used for that; it is put on PATH only for the osxcross build
# and for the smoke test, never for the kernel build (there the wrapper clang
# must come first).
hostclang_prepare() {
    [ -x "$RAVYN_TC/usr/bin/clang" ] || die "run the 'ravyn' stage first"
    mkdir -p "$HOSTCLANG/bin"
    ln -sf "$RAVYN_TC/usr/bin/clang" "$HOSTCLANG/bin/clang"
    ln -sf "$RAVYN_TC/usr/bin/clang++" "$HOSTCLANG/bin/clang++"
}

osxcross_env() {
    hostclang_prepare
    export_hostdeps
    export CPATH=$HOSTDEPS/usr/include:$HOSTDEPS/usr/include/libxml2:$HOSTDEPS/usr/include/x86_64-linux-gnu${CPATH:+:$CPATH}
    export LIBRARY_PATH=$HOSTDEPS/usr/lib/x86_64-linux-gnu:$HOSTDEPS/lib/x86_64-linux-gnu:$HOSTDEPS/usr/lib:$HOSTDEPS/lib${LIBRARY_PATH:+:$LIBRARY_PATH}
    export CFLAGS="-target x86_64-linux-gnu -U__nonnull -fPIC"
    export CXXFLAGS="-target x86_64-linux-gnu -U__nonnull -fPIC"
    export CC="$RAVYN_TC/usr/bin/clang $CFLAGS"
    export CXX="$RAVYN_TC/usr/bin/clang++ $CXXFLAGS"
    export LDFLAGS="-target x86_64-linux-gnu -Wl,-rpath,$HOSTDEPS/usr/lib/x86_64-linux-gnu -Wl,-rpath,$HOSTDEPS/usr/lib"
    export CMAKE=$PYENV/bin/cmake
    export PATH=$HOSTCLANG/bin:$PYENV/bin:$PATH
    # glibc's <features.h> pulls in __nonnull spellings through the SDK
    # headers; -U__nonnull above keeps them from colliding with Apple's macro.
    export ac_cv_lib_crypto_EVP_add_cipher=yes
}

osxcross_stage() {
    if stamped osxcross "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-ld"; then
        step "osxcross already built"
        return 0
    fi
    step "building osxcross (cctools + ld64, stable flavour)"
    osxcross_env
    if [ ! -d "$OSXCROSS/.git" ]; then
        run git clone --depth 1 --branch "$OSXCROSS_REF" "$OSXCROSS_REPO" "$OSXCROSS"
    fi
    info "osxcross revision: $(git -C "$OSXCROSS" rev-parse --short HEAD 2>/dev/null || echo unknown)"

    # osxcross refuses to run without an SDK tarball, even for the stable
    # flavour that builds no compiler runtime.  Feed it the ravynOS SDK under
    # a macOS SDK name (see SDK_INSTALL_NAME above); it extracts the tarball
    # into target/SDK itself.
    local tarballs=$OSXCROSS/tarballs
    mkdir -p "$tarballs"
    if [ ! -s "$tarballs/$SDK_INSTALL_NAME.tar.xz" ]; then
        [ -d "$RAVYN/Developer/SDKs/ravynOS.sdk" ] || die "run the 'ravyn' stage first"
        step "packing the ravynOS SDK as $SDK_INSTALL_NAME.tar.xz"
        local stage=$PREFIX/sdk-stage
        rm -rf "$stage"
        mkdir -p "$stage"
        cp -a "$RAVYN/Developer/SDKs/ravynOS.sdk" "$stage/$SDK_INSTALL_NAME"
        run tar -cJf "$tarballs/$SDK_INSTALL_NAME.tar.xz" -C "$stage" "$SDK_INSTALL_NAME"
        rm -rf "$stage"
    fi
    # The stable flavour builds cctools and ld64 only: no compiler-rt, no
    # libc++, and therefore no macOS SDK tarball is needed to build it.  The
    # SDK is installed afterwards, from ravynOS.
    ( cd "$OSXCROSS" && UNATTENDED=1 BUILD_FLAVOR=stable JOBS="$JOBS" ./build.sh ) \
        >>"$PREFIX/logs/osxcross-build.log" 2>&1 \
        || { tail -n 40 "$PREFIX/logs/osxcross-build.log" >&2; die "osxcross build failed"; }
    [ -x "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-ld" ] || die "osxcross produced no $OSXCROSS_TRIPLE-ld"
    stamp osxcross
}

# ---------------------------------------------------------------------------
# Stage 5: install the ravynOS SDK where osxcross/clang expects it
# ---------------------------------------------------------------------------

sdk_stage() {
    if stamped sdk "$SDK/usr/include" "$SDK/SDKSettings.plist"; then
        step "ravynOS SDK already installed as $SDK_INSTALL_NAME"
        return 0
    fi
    # osxcross extracts the SDK tarball into target/SDK as part of its build.
    if [ -d "$SDK/usr/include" ]; then
        step "ravynOS SDK already installed as $SDK_INSTALL_NAME (by osxcross)"
        stamp sdk
        return 0
    fi
    step "installing the ravynOS SDK as $SDK_INSTALL_NAME"
    [ -d "$RAVYN/Developer/SDKs/ravynOS.sdk" ] || die "run the 'ravyn' stage first"
    rm -rf "$SDK"
    mkdir -p "$(dirname "$SDK")"
    # Copy rather than symlink: clang takes the platform from the resolved
    # directory name, and a "ravynOS.sdk" symlink would reintroduce the
    # -Wincompatible-sysroot failure.
    run cp -a "$RAVYN/Developer/SDKs/ravynOS.sdk/." "$SDK"
    [ -d "$SDK/usr/include" ] || die "$SDK has no usr/include"
    stamp sdk
}

# ---------------------------------------------------------------------------
# Stage 6: assemble the wrapper toolchain directory handed to build.sh
# ---------------------------------------------------------------------------

toolchain_stage() {
    if stamped toolchain "$XNU_TC/bin/clang" "$XNU_TC/bin/migcom" "$PREFIX/env.sh"; then
        step "wrapper toolchain already assembled"
        write_env
        return 0
    fi
    step "assembling the wrapper toolchain in $XNU_TC"
    [ -x "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-clang" ] || die "run the 'osxcross' stage first"
    [ -x "$RAVYN_TC/usr/bin/clang" ] || die "run the 'ravyn' stage first"

    rm -rf "$XNU_TC"
    mkdir -p "$XNU_TC/bin" "$HOSTCLANG/bin"

    # The osxcross driver shells out to a host clang for a few queries; the
    # ravynOS clang doubles as one, but it must not be on PATH for the XNU
    # build itself (its clang would shadow the target compiler).
    hostclang_prepare

    # clang -> osxcross, with -B pointing at this directory so the Darwin
    # linker/assembler/archiver are the cctools ones.
    cat >"$XNU_TC/bin/clang" <<EOF
#!/bin/sh
# Generated by bootstrap-deps.sh: target compiler for the XNU build.
exec "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-clang" -B"$XNU_TC/bin" "\$@"
EOF
    cat >"$XNU_TC/bin/clang++" <<EOF
#!/bin/sh
exec "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-clang++" -B"$XNU_TC/bin" "\$@"
EOF

    # cctools binaries, under the bare names XNU's makefiles use.  `as` is
    # deliberately absent: clang's integrated assembler is used.
    local t src
    for t in ld nm strip libtool otool lipo dsymutil nmedit install_name_tool \
             ar ranlib segedit size strings; do
        src=$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-$t
        [ -e "$src" ] && ln -sf "$src" "$XNU_TC/bin/$t"
    done
    # ld64 is also referenced by its own name in a few places.
    [ -e "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-ld" ] \
        && ln -sf "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-ld" "$XNU_TC/bin/ld64"

    # Darwin host tools from the ravynOS toolchain (plutil for Info.plist
    # handling, unifdef for SETUP/config/doconf, ctf tools).
    for t in plutil unifdef ctfconvert ctfmerge ctf_insert iig \
             codesign_allocate; do
        [ -x "$RAVYN_TC/usr/bin/$t" ] && ln -sf "$RAVYN_TC/usr/bin/$t" "$XNU_TC/bin/$t"
    done

    # migcom is the MIG backend and lives in libexec, not bin; `mig` looks for
    # it next to itself or in PATH, and build.sh insists on an explicit
    # MIGCOM, so expose it under a stable name here.
    local migcom="" c
    for c in "$RAVYN_TC/usr/bin/migcom" "$RAVYN_TC/usr/libexec/migcom" \
             "$RAVYN_TC/libexec/migcom" "$OSXCROSS/target/bin/migcom"; do
        if [ -x "$c" ]; then migcom=$c; break; fi
    done
    [ -n "$migcom" ] || die "no migcom found in the ravynOS toolchain"
    ln -sf "$migcom" "$XNU_TC/bin/migcom"

    # `mig` must find the matching `migcom`; export it explicitly so the
    # adapter's tool check and the mig invocations agree.
    if [ -x "$RAVYN_TC/usr/bin/mig" ]; then
        cat >"$XNU_TC/bin/mig" <<EOF
#!/bin/sh
MIGCOM="$XNU_TC/bin/migcom"
export MIGCOM
exec "$RAVYN_TC/usr/bin/mig" "\$@"
EOF
    elif [ -x "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-mig" ]; then
        cat >"$XNU_TC/bin/mig" <<EOF
#!/bin/sh
MIGCOM="$XNU_TC/bin/migcom"
export MIGCOM
exec "$OSXCROSS/target/bin/$OSXCROSS_TRIPLE-mig" "\$@"
EOF
    else
        die "no mig in the ravynOS toolchain or osxcross"
    fi

    # SETUP/config/doconf is a csh script.
    if [ -x "$HOSTDEPS/bin/tcsh" ]; then
        ln -sf "$HOSTDEPS/bin/tcsh" "$XNU_TC/bin/csh"
    fi
    chmod +x "$XNU_TC/bin/clang" "$XNU_TC/bin/clang++" "$XNU_TC/bin/mig"

    # Smoke test: a real Darwin object file and executable must come out.  A
    # toolchain that cannot do this fails the kernel build much later and much
    # less clearly.
    step "smoke-testing the toolchain"
    local tmpd; tmpd=$(mktemp -d)
    printf 'int main(void) { return 0; }\n' >"$tmpd/t.c"
    ( export PATH=$HOSTCLANG/bin:$PATH
      "$XNU_TC/bin/clang" -isysroot "$SDK" -o "$tmpd/t" "$tmpd/t.c" ) \
        >>"$PREFIX/logs/smoke.log" 2>&1 \
        || { tail -n 20 "$PREFIX/logs/smoke.log" >&2; die "toolchain smoke test failed"; }
    case $(file -b "$tmpd/t" 2>/dev/null) in
        *Mach-O*) info "smoke test: $(file -b "$tmpd/t")" ;;
        *) die "smoke test did not produce a Mach-O executable" ;;
    esac
    rm -rf "$tmpd"

    stamp toolchain
    write_env
}

# ---------------------------------------------------------------------------
# env.sh: everything a build shell needs, in one file
# ---------------------------------------------------------------------------

write_env() {
    local host_cc=/usr/bin/gcc
    [ -x "$host_cc" ] || host_cc=$HOSTCLANG/bin/clang
    cat >"$PREFIX/env.sh" <<EOF
# Generated by $PROG.  Source this before running ./build.sh:
#
#   . $PREFIX/env.sh
#   ./build.sh build --arch X86_64 --config DEVELOPMENT --out-dir build-osxcross
#
# The wrapper toolchain deliberately lives in front of PATH: it supplies the
# Darwin clang/linker, while the host generators still use the host compiler.
export XNU_TOOLCHAIN=$XNU_TC
export RAVYNOS_SDK=$SDK
export XNU_HOST_CC=$host_cc
export PATH=$HOSTCLANG/bin:$XNU_TC/bin:$HOSTDEPS/usr/bin:$HOSTDEPS/bin:/usr/local/bin:/usr/bin:/bin
export LD_LIBRARY_PATH=$HOSTDEPS/usr/lib/x86_64-linux-gnu:$HOSTDEPS/lib/x86_64-linux-gnu:$HOSTDEPS/usr/lib:$HOSTDEPS/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}
export BISON_PKGDATADIR=$HOSTDEPS/usr/share/bison
export MIGCOM=$XNU_TC/bin/migcom
EOF
    info "wrote $PREFIX/env.sh"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

check_host
for phase in ravyn hostdeps cmake osxcross sdk toolchain; do
    phase_wanted "$phase" || continue
    case $phase in
        ravyn)     ravyn ;;
        hostdeps)  hostdeps ;;
        cmake)     cmake_stage ;;
        osxcross)  osxcross_stage ;;
        sdk)       sdk_stage ;;
        toolchain) toolchain_stage ;;
    esac
done

step "done"
info "prefix: $PREFIX"
if [ -f "$PREFIX/env.sh" ]; then
    cat <<EOF

Next steps:
  . $PREFIX/env.sh
  ./build.sh doctor --arch X86_64
  ./build.sh build  --arch X86_64 --config DEVELOPMENT --out-dir build-osxcross
EOF
fi
