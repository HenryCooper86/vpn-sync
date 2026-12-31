package core

// guard is protect: Android keeps a socket out of the VPN once it said yes. Without that the VPN's own packets would go
// into the VPN.
type guard func(fd int) bool

// Both libraries' binds have this on Android, for WireGuard's app.
type peeker interface {
	PeekLookAtSocketFd4() (int, error)
	PeekLookAtSocketFd6() (int, error)
}

// all protects every socket of a bind that has just opened n of them on port. The libraries send nothing before their
// bind's Open returned, and this is called within it.
func (g guard) all(bind any, port uint16, n int) error {
	if g == nil {
		return nil
	}
	fds := sockets(bind, port)
	if n == 0 || len(fds) != n { // (one that isn't found isn't protected)
		return ErrProtect
	}
	for _, fd := range fds {
		if !g(fd) {
			return ErrProtect
		}
	}
	return nil
}

func sockets(bind any, port uint16) (fds []int) {
	p, ok := bind.(peeker)
	if !ok {
		return socketsOn(port)
	}
	for _, peek := range []func() (int, error){p.PeekLookAtSocketFd4, p.PeekLookAtSocketFd6} {
		if fd, err := there(peek); err == nil {
			fds = append(fds, fd)
		}
	}
	return fds
}

// there is peek without its panic, which is what it does when the system has no IPv6 (or no IPv4) and so no such socket.
func there(peek func() (int, error)) (fd int, err error) {
	defer func() {
		if recover() != nil {
			err = ErrOther
		}
	}()
	return peek()
}
