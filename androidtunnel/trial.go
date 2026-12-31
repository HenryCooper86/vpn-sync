//go:build jnitrial

package main

// #include <jni.h>
// extern int vpnsync_protect(void *callback, int fd);
// extern void vpnsync_release(void *callback);
import "C"

import "unsafe"

// Only for the trial (jni_test.go): protect asked from a thread of Go's own, which Java doesn't know. Java's thread
// waits meanwhile and can't be taken for it.
//
//export vpnsyncElsewhere
func vpnsyncElsewhere(callback unsafe.Pointer, fd C.int) C.int {
	yes := make(chan C.int)
	go func() {
		r := C.vpnsync_protect(callback, fd)
		C.vpnsync_release(callback)
		yes <- r
	}()
	return <-yes
}
