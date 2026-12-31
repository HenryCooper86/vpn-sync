// Package core is what connects: one interface over WireGuard's own Go code, AmneziaWG's and Xray's, without anything
// of Android or Java in it, so that it is tested on any computer.
package core

import (
	"errors"
	"net/netip"
	"strings"

	"golang.org/x/sys/unix"
)

// Kind is which VPN type a tunnel is.
type Kind int32

const (
	WireGuard Kind = 1
	AmneziaWG Kind = 2
	Xray      Kind = 3 // Reality, Hysteria2 and Shadowsocks: which one is in the settings
)

// Stats is what went through the tunnel since it was started.
type Stats struct {
	Received, Sent int64 // bytes, with what the VPN itself adds; with Xray without that
	Answered       int64 // when the server last answered: milliseconds since 1970, 0 when it hasn't yet
}

// Core is one tunnel that is up. Everything may be called from any goroutine, except from within protect.
type Core interface {
	Stats() (Stats, error)
	// NetworkChanged opens new sockets, since the old ones belong to the network that was. protect is asked again.
	NetworkChanged() error
	// Close returns when everything has stopped; protect isn't called any more after it. A second one does nothing.
	Close() error
}

// Code is why something didn't work, and the only thing that is said about it: the libraries' own errors quote the
// settings, with the keys in them. README.md has the same list for the app.
type Code int32

const (
	ErrOther    Code = -1 // anything else, such as no socket to be had
	ErrSettings Code = -2 // the settings aren't taken
	ErrEndpoint Code = -3 // the server's address is missing, or a name instead of an address
	ErrTun      Code = -4 // the tun descriptor can't be used
	ErrProtect  Code = -5 // protect said no, or couldn't be asked
	ErrBusy     Code = -6 // another tunnel is up, or on its way up or down
	ErrStopped  Code = -7 // no such tunnel: it was stopped, or never was
	ErrEnded    Code = -8 // the tunnel ended by itself: its tun is gone, as when another VPN app takes over
	ErrKind     Code = -9 // this library doesn't have that VPN type
)

var said = map[Code]string{
	ErrOther: "it didn't work", ErrSettings: "the settings aren't taken", ErrEndpoint: "the server's address is missing or no address",
	ErrTun: "the tun descriptor can't be used", ErrProtect: "a socket couldn't be protected", ErrBusy: "another tunnel is up",
	ErrStopped: "no such tunnel", ErrEnded: "the tunnel ended by itself", ErrKind: "no such VPN type",
}

func (c Code) Error() string { return said[c] }

// CodeOf is err's code: 0 without an error.
func CodeOf(err error) Code {
	var c Code
	switch {
	case err == nil:
		return 0
	case errors.As(err, &c):
		return c
	}
	return ErrOther
}

// Start puts a tunnel up. fd is the tun's, and Start's from here on: it is closed once, by Close, by the tunnel when it
// ends, or before Start returns an error. protect is asked for every socket before anything is sent on it: on the
// goroutine that called Start or NetworkChanged, and with Xray on others too, for as long as the tunnel is up. nil when
// nothing needs protecting. README.md says what settings are.
func Start(k Kind, fd int, settings string, protect func(fd int) bool) (Core, error) {
	up, err := map[Kind]func(int, string, guard) (Core, error){WireGuard: startWireGuard, AmneziaWG: startAmneziaWG, Xray: startXray}[k], error(nil)
	switch {
	case up == nil:
		err = ErrKind
	case k != Xray: // (its settings are others, and it reads them itself)
		err = check(settings)
	}
	if err != nil {
		CloseFd(fd)
		return nil, err
	}
	return up(fd, settings, guard(protect))
}

// CloseFd closes a tun descriptor that no tunnel took.
func CloseFd(fd int) {
	if fd >= 0 {
		unix.Close(fd)
	}
}

// check finds what WireGuard's and AmneziaWG's libraries take without a word although nothing would ever connect with it, and tells a missing
// address from everything else. The rest they check themselves.
func check(settings string) error {
	var private, peer, endpoint bool
	for _, l := range strings.Split(strings.TrimRight(settings, "\n"), "\n") {
		k, v, ok := strings.Cut(l, "=")
		switch {
		case !ok: // (an empty line too: it ends the settings, and what follows would be left out)
			return ErrSettings
		case k == "private_key":
			private = !peer
		case k == "public_key":
			peer = true
		case k == "endpoint":
			a, err := netip.ParseAddrPort(v)
			if err != nil || a.Port() == 0 {
				return ErrEndpoint
			}
			endpoint = true
		}
	}
	switch {
	case !private || !peer:
		return ErrSettings
	case !endpoint: // (WireGuard's parser for Java leaves the line out when it doesn't find the name)
		return ErrEndpoint
	}
	return nil
}
