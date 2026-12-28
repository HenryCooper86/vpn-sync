package main

import (
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

// Why the service starts, Windows tells only once it is connected to it, which is after this has to know what to connect with.
// So it's remembered: in keys beside the service's own settings, where only administrators write, and which Windows forgets
// when the computer goes down, however it does.
const (
	serviceKey  = `SYSTEM\CurrentControlSet\Services\` + serviceName
	markStarted = "Started" // it has started since the computer did
	markUp      = "Up"      // it connects, or did and hasn't ended as it should
	markAgain   = "Again"   // with 1, 2 or 3: it tried once more, because Windows wasn't ready
)

var regCreateKeyEx = windows.NewLazySystemDLL("advapi32.dll").NewProc("RegCreateKeyExW")

// mark makes a mark; was: it was there.
func mark(name string) (was bool, err error) {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, serviceKey, registry.CREATE_SUB_KEY)
	if err != nil {
		return false, err
	}
	defer k.Close()
	n, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return false, err
	}
	const volatile, existed = 1, 2
	var h windows.Handle
	var how uint32
	if r, _, _ := regCreateKeyEx.Call(uintptr(k), uintptr(unsafe.Pointer(n)), 0, 0, volatile, registry.QUERY_VALUE, 0, uintptr(unsafe.Pointer(&h)), uintptr(unsafe.Pointer(&how))); r != 0 {
		return false, windows.Errno(r)
	}
	registry.Key(h).Close()
	return how == existed, nil
}

func marked(name string) bool {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, serviceKey+`\`+name, registry.QUERY_VALUE)
	if err != nil {
		return false
	}
	k.Close()
	return true
}

func unmark(name string) { registry.DeleteKey(registry.LOCAL_MACHINE, serviceKey+`\`+name) }

// again: whether to try once more. Three times; then all is as if it hadn't.
func again() bool {
	for _, n := range []string{"1", "2", "3"} {
		if was, err := mark(markAgain + n); err != nil {
			break
		} else if !was {
			return true
		}
	}
	notAgain()
	return false
}

func notAgain() {
	for _, n := range []string{"1", "2", "3"} {
		unmark(markAgain + n)
	}
}

func reason() why {
	was, err := mark(markStarted)
	switch {
	case err != nil:
		return asked
	case !was:
		return boot
	case marked(markUp):
		return crashed
	}
	return asked
}
