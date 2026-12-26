// SPDX-License-Identifier: GPL-3.0-or-later

//go:build !ios

package main

import (
	"fmt"
	"os/exec"
	"path/filepath"
)

// runIkernelNewfs formats the Data volume's disk image by running the guest's
// newfs_apfs through the ikernel executable at `ikernel` (Android's
// libikernel.so, or a desktop ikernel binary), as before.
func runIkernelNewfs(ikernel, root, scratch string) error {
	cmd := exec.Command(ikernel, "--root", root, "--scratch", scratch, "--panel-port", "0",
		"/sbin/newfs_apfs", "-C", "-v", "System", "/dev/disk0s1")
	cmd.Dir = filepath.Dir(root)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("%v: %s", err, lastLines(out, 10))
	}
	return nil
}
