// SPDX-License-Identifier: GPL-3.0-or-later
//
// Entry shim for the linked ikernel static library (scripts/build-ikernel-ios.sh).
// BootController calls DoubleAppleIkernelMain with the same argv the Android
// panel passes to libikernel.so; this shim forwards to the kernel's main(),
// which runs the guest's launchd and returns when the guest ends. fwprep's
// Data-volume step (makeDisk) cannot exec the kernel as a helper binary on
// iOS, so DoubleAppleIkernelRun enters the same library in-process to run
// the guest's newfs_apfs, with the argv the desktop/Android build passes.
//
// The Darwin trap port (seccomp replacement) is the remaining kernel work —
// see docs/ios-host-port.md. Until it lands, this entry exists so the host
// app, the build, and the boot flow are all wired end to end.

#include <stddef.h>
#include <stdlib.h>
#include <string.h>

// The kernel's entry point (kernel/main.cpp), renamed for the library build.
extern int ikernel_main(int argc, char** argv);

int DoubleAppleIkernelMain(int argc, char** argv) {
  return ikernel_main(argc, argv);
}

// Runs the guest's newfs_apfs in-process (fwprep's makeDisk, on iOS):
//   ikernel --root ROOT --scratch SCRATCH --panel-port 0
//           /sbin/newfs_apfs -C -v System /dev/disk0s1
// Returns the kernel's exit code.
int DoubleAppleIkernelRun(const char* root, const char* scratch) {
  static const char* const kFixed[] = {
      "ikernel", "--root", NULL, "--scratch", NULL, "--panel-port", "0",
      "/sbin/newfs_apfs", "-C", "-v", "System", "/dev/disk0s1", NULL};
  char* argv[16];
  int argc = 0;
  for (int i = 0; kFixed[i] != NULL || i == 2 || i == 4; i++) {
    if (i == 2) {
      argv[argc++] = (char*)(root ? root : "");
    } else if (i == 4) {
      argv[argc++] = (char*)(scratch ? scratch : "");
    } else {
      argv[argc++] = (char*)kFixed[i];
    }
    if (kFixed[i] == NULL && i != 2 && i != 4) break;
  }
  argv[argc] = NULL;
  return ikernel_main(argc, argv);
}
