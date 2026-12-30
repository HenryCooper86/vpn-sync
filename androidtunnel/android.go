//go:build android || jnitrial

// Modelled on WireGuard for Android's tunnel/tools/libwg-go/api-android.go, and changed: Apache-2.0,
// Copyright © 2017-2022 Jason A. Donenfeld <Jason@zx2c4.com>. See LICENSES.txt.

package main

// #include <stdint.h>
// extern int vpnsync_protect(void *callback, int fd);
// extern void vpnsync_release(void *callback);
import "C"

import (
	"unsafe"

	"vpnsync/androidtunnel/core"
)

// What jni.c calls. Nothing is logged, and nothing but numbers goes back.

// callback is jni.c's: given back to it once, with vpnsync_release. nil: the app gave nothing that can be asked.
//
//export vpnsyncStart
func vpnsyncStart(kind, fd C.int, settings *C.char, length C.int, callback unsafe.Pointer) C.int {
	if callback == nil {
		core.CloseFd(int(fd))
		return C.int(core.ErrProtect)
	}
	return C.int(held.start(core.Kind(kind), int(fd), C.GoStringN(settings, length),
		func(fd int) bool { return C.vpnsync_protect(callback, C.int(fd)) != 0 },
		func() { C.vpnsync_release(callback) }))
}

// into has room for three.
//
//export vpnsyncStats
func vpnsyncStats(handle C.int, into *C.int64_t) C.int {
	s, code := held.stats(int32(handle))
	copy(unsafe.Slice(into, 3), []C.int64_t{C.int64_t(s.Received), C.int64_t(s.Sent), C.int64_t(s.Answered)})
	return C.int(code)
}

//export vpnsyncNetworkChanged
func vpnsyncNetworkChanged(handle C.int) C.int { return C.int(held.networkChanged(int32(handle))) }

//export vpnsyncStop
func vpnsyncStop(handle C.int) C.int { return C.int(held.stop(int32(handle))) }
