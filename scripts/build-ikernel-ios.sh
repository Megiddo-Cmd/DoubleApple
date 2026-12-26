#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds ikernel as a static library for the iOS host app (the kernel must be
# linked into the app: iOS cannot execute a bundled helper binary). The
# library exposes DoubleAppleIkernelMain, entered by BootController on a
# background thread; the guest's launchd runs as pid 1 inside the guest and
# guest processes are forked in-process, exactly as on Android — minus the
# seccomp trap, which iOS does not offer (see docs/ios-host-port.md).
#
#   scripts/build-ikernel-ios.sh [device|simulator|all]   (all by default)
#
# The source list mirrors the Android build's (CMakeLists.txt). What stands
# between this archive and a booting guest on iOS is the Darwin port, not the
# harness: the kernel sources use Linux-only APIs throughout (seccomp in
# signals.cpp, epoll/eventfd/inotify, futex and prctl in threads/locks,
# getrandom in aks.h, /proc/self/maps in maps_reader.h, and the guest-entry
# assembly's Android TLS/shadow-call-stack assumptions in entry.S). Each of
# those needs a Darwin equivalent before the archive links, let alone boots;
# this script compiles what it can and says plainly where it stops.
#
# Output: build/ios/libikernel-device.a, build/ios/libikernel-sim.a.
set -eu
cd "$(dirname "$0")/.."
usage() { echo "usage: $0 [device|simulator|all]" >&2; exit 2; }
[ "$#" -le 1 ] || usage
what="${1:-all}"
case "$what" in device|simulator|all) ;; *) usage ;; esac

SDK_DEV="$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || true)"
SDK_SIM="$(xcrun --sdk iphonesimulator --show-sdk-path 2>/dev/null || true)"
[ -n "$SDK_DEV" ] || { echo "build-ikernel-ios.sh: needs Xcode (iphoneos SDK)" >&2; exit 1; }

# The kernel sources, as in CMakeLists.txt. entry.S is arm64 assembly.
SRCS="main.cpp avc.cpp log.cpp darwin.cpp diskimage.cpp cred.cpp vm.cpp loader.cpp
pacga.cpp commpage.cpp counter.cpp path.cpp device_id.cpp rlimit.cpp identity.cpp
signals.cpp isa_compat.cpp trap.cpp bsd.cpp bsd_aio.cpp bsd_lock.cpp bsd_fd.cpp
bsd_sysctl.cpp bsd_proc.cpp bsd_fs.cpp sysv_sem.cpp sysv_shm.cpp bsd_net.cpp
bsd_if.cpp bsd_misc.cpp fileport.cpp fsevents.cpp codesign.cpp mach.cpp mig.cpp
ipc.cpp iosurface.cpp scaler.cpp gpu.cpp shm.cpp sandbox.cpp sem.cpp proc.cpp
memobj.cpp iokit.cpp battery.cpp cellular.cpp bluetooth.cpp sensors.cpp torch.cpp
wifi.cpp hostlink.cpp threads.cpp kevent.cpp"

CXX_FLAGS="-std=c++20 -fno-exceptions -fno-rtti -fno-stack-protector -Wall -Wextra -Wno-unused-parameter"

build_one() {
  name=$1; sdk=$2; arch=$3
  out="build/ios"
  mkdir -p "$out"
  echo "build-ikernel-ios.sh: $name (arch=$arch sdk=$sdk)"
  objs="$out/ikernel-$name"
  mkdir -p "$objs"
  failed=""
  for src in $SRCS; do
    obj="$objs/$(basename "$src" .cpp).o"
    if ! xcrun --sdk "$sdk" clang++ $CXX_FLAGS -isysroot "$sdk" -arch "$arch" \
      -I kernel -c "kernel/$src" -o "$obj" 2>"$objs/$(basename "$src" .cpp).log"; then
      echo "build-ikernel-ios.sh: kernel/$src does not compile for $name yet:" >&2
      sed -n '1,6p' "$objs/$(basename "$src" .cpp).log" >&2
      failed="$failed $src"
    fi
  done
  if [ -n "$failed" ]; then
    echo "build-ikernel-ios.sh: $name: the Darwin port is not done for:$failed" >&2
    echo "build-ikernel-ios.sh: see docs/ios-host-port.md (seccomp replacement is the go/no-go)" >&2
    exit 1
  fi
  xcrun --sdk "$sdk" clang++ $CXX_FLAGS -isysroot "$sdk" -arch "$arch" \
    -I kernel -c kernel/entry.S -o "$objs/entry.o"
  xcrun --sdk "$sdk" libtool -static -o "$out/libikernel-$name.a" "$objs"/*.o
}

case "$what" in
  device|all) build_one device "$SDK_DEV" arm64 ;;
esac
case "$what" in
  simulator|all)
    build_one sim "$SDK_SIM" arm64
    if [ "$(uname -m)" = x86_64 ]; then
      build_one sim-amd64 "$SDK_SIM" x86_64
    fi
    ;;
esac
echo "build-ikernel-ios.sh: done"
