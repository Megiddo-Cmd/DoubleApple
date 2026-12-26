// SPDX-License-Identifier: GPL-3.0-or-later
//
// Entry shim for the linked ikernel static library (scripts/build-ikernel-ios.sh).
// BootController calls DoubleAppleIkernelMain with the same argv the Android
// panel passes to libikernel.so; this shim forwards to the kernel's main(),
// which runs the guest's launchd and returns when the guest ends.
//
// The Darwin trap port (seccomp replacement) is the remaining kernel work —
// see docs/ios-host-port.md. Until it lands, this entry exists so the host
// app, the build, and the boot flow are all wired end to end.

#include <stddef.h>

// The kernel's entry point (kernel/main.cpp), renamed for the library build.
extern int ikernel_main(int argc, char** argv);

int DoubleAppleIkernelMain(int argc, char** argv) {
  return ikernel_main(argc, argv);
}
