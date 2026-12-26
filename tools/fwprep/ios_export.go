// SPDX-License-Identifier: GPL-3.0-or-later

//go:build ios || darwin

package main

/*
#include <stdlib.h>
typedef void (*fwprep_line_fn)(const char* line, void* ctx);
static void fwprep_call_line(fwprep_line_fn fn, const char* line, void* ctx) {
	if (fn) fn(line, ctx);
}
*/
import "C"

import (
	"bytes"
	"fmt"
	"os"
	"sync"
	"unsafe"
)

// DoubleAppleFwprepInstall runs `fwprep install` for the iOS host, in-process.
// It is the entry point the linked Go c-archive exports for the Swift host
// (ios-host/DoubleApple/FwprepBridge.c): the same install the Android panel
// runs as libfwprep.so, reporting progress on stdout lines
// ("step NAME" / "progress N TOTAL" / "error ...") through onLine.
//
//export DoubleAppleFwprepInstall
func DoubleAppleFwprepInstall(firmware, root, ikernel, device, home *C.char, onLine C.fwprep_line_fn, ctx unsafe.Pointer) C.int {
	report := &lineReporter{fn: onLine, ctx: ctx}
	oldStdout := os.Stdout
	r, w, err := os.Pipe()
	if err == nil {
		os.Stdout = w
		var wg sync.WaitGroup
		wg.Add(1)
		go func() {
			defer wg.Done()
			buf := make([]byte, 8192)
			var pending []byte
			for {
				n, rerr := r.Read(buf)
				if n > 0 {
					pending = append(pending, buf[:n]...)
					for {
						i := bytes.IndexByte(pending, '\n')
						if i < 0 {
							break
						}
						report.line(string(pending[:i]))
						pending = pending[i+1:]
					}
				}
				if rerr != nil {
					break
				}
			}
			if len(pending) > 0 {
				report.line(string(pending))
			}
		}()
		defer func() {
			_ = w.Close()
			wg.Wait()
			os.Stdout = oldStdout
			_ = r.Close()
		}()
	}
	if home != nil {
		if dir := C.GoString(home); dir != "" {
			_ = os.Chdir(dir)
		}
	}
	args := []string{
		"-firmware", C.GoString(firmware),
		"-root", C.GoString(root),
		"-ikernel", C.GoString(ikernel),
		"-device", C.GoString(device),
	}
	if err := install(args); err != nil {
		report.line(fmt.Sprintf("error %v", err))
		return 1
	}
	return 0
}

type lineReporter struct {
	fn  C.fwprep_line_fn
	ctx unsafe.Pointer
}

func (r *lineReporter) line(s string) {
	if r.fn == nil {
		return
	}
	cs := C.CString(s)
	defer C.free(unsafe.Pointer(cs))
	C.fwprep_call_line(r.fn, cs, r.ctx)
}
