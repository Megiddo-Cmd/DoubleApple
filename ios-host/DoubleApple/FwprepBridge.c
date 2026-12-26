// SPDX-License-Identifier: GPL-3.0-or-later
//
// Bridge between the Swift host and the linked fwprep Go archive
// (scripts/build-fwprep-ios.sh builds tools/fwprep as a c-archive exporting
// DoubleAppleFwprepInstall). The Go side runs the `install` command and
// reports each stdout line through the callback; this shim captures the
// callback so the Swift @convention(c) entry point can forward the lines.
//
// The archive is built with the same patches as the Android build
// (tools/fwprep/with-apfs.sh), for arm64 iOS (device + simulator).

#include <stdlib.h>
#include <string.h>

typedef void (*fwprep_line_fn)(const char* line, void* ctx);
typedef int (*fwprep_swift_fn)(const char* line);

// Exported by the Go c-archive.
extern int DoubleAppleFwprepInstall(const char* firmware, const char* root,
                                    const char* ikernel, const char* device,
                                    const char* home, fwprep_line_fn on_line,
                                    void* ctx);

static void forward_line(const char* line, void* ctx) {
  fwprep_swift_fn fn = (fwprep_swift_fn)ctx;
  if (fn) fn(line);
}

// Called from Swift (FirmwareInstaller.swift). Runs fwprep install and
// returns its exit code; each stdout line goes to `on_line`.
int fwprepBridgeRun(const char* firmware, const char* root, const char* ikernel,
                    const char* device, const char* home,
                    fwprep_swift_fn on_line) {
  return DoubleAppleFwprepInstall(firmware, root, ikernel, device, home,
                                  forward_line, (void*)on_line);
}
