// SPDX-License-Identifier: GPL-3.0-or-later

//go:build ios

package main

/*
#include <stdlib.h>
typedef void (*fwprep_line_fn)(const char* line, void* ctx);
int DoubleAppleIkernelRun(const char* root, const char* scratch);
*/
import "C"

import (
	"fmt"
	"unsafe"
)

// runIkernelNewfs formats the Data volume's disk image by running the guest's
// newfs_apfs through the linked ikernel library. iOS cannot exec a bundled
// helper binary, so on iOS the `-ikernel` path is never executed: the call
// goes in-process to DoubleAppleIkernelRun (IkernelBridge.c), which enters
// the kernel library with the same argv the Android panel passes to
// libikernel.so. It reports failure here if the kernel cannot run.
func runIkernelNewfs(ikernel, root, scratch string) error {
	cRoot := C.CString(root)
	defer C.free(unsafe.Pointer(cRoot))
	cScratch := C.CString(scratch)
	defer C.free(unsafe.Pointer(cScratch))
	if rc := C.DoubleAppleIkernelRun(cRoot, cScratch); rc != 0 {
		return fmt.Errorf("ikernel newfs_apfs run failed (exit %d)", int(rc))
	}
	return nil
}
