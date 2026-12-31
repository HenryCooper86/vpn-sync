//go:build !android

package core

import "golang.org/x/sys/unix"

// socketsOn finds this process's UDP sockets on port. Only on Android does WireGuard's bind say which are its own, and
// the tests, on a computer, want them protected too.
func socketsOn(port uint16) (fds []int) {
	for fd := 0; fd < 4096; fd++ {
		if t, err := unix.GetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_TYPE); err != nil || t != unix.SOCK_DGRAM {
			continue
		}
		a, err := unix.Getsockname(fd)
		if err != nil {
			continue
		}
		switch a := a.(type) {
		case *unix.SockaddrInet4:
			if a.Port == int(port) {
				fds = append(fds, fd)
			}
		case *unix.SockaddrInet6:
			if a.Port == int(port) {
				fds = append(fds, fd)
			}
		}
	}
	return fds
}
