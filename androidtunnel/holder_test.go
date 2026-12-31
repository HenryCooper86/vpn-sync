package main

import (
	"fmt"
	"math"
	"sync"
	"sync/atomic"
	"testing"

	"golang.org/x/sys/unix"
	"vpnsync/androidtunnel/core"
)

// (keys that are none: the numbers 1 and 2)
var settings = fmt.Sprintf("private_key=%064x\nreplace_peers=true\npublic_key=%064x\nallowed_ip=0.0.0.0/0\nendpoint=127.0.0.1:9\n", 1, 2)

func aTun(t *testing.T) int {
	p, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_DGRAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { unix.Close(p[1]) })
	return p[0]
}

func yes(int) bool { return true }

func TestOneAtATime(t *testing.T) {
	var h holder
	released := 0
	release := func() { released++ }
	if n := h.start(core.WireGuard, aTun(t), "", yes, release); n != int32(core.ErrSettings) || released != 1 {
		t.Fatalf("%d, released %d times", n, released)
	}
	one := h.start(core.WireGuard, aTun(t), settings, yes, release)
	if one <= 0 || released != 1 {
		t.Fatalf("%d, released %d times", one, released)
	}
	fd := aTun(t)
	if n := h.start(core.AmneziaWG, fd, settings, yes, release); n != int32(core.ErrBusy) || released != 2 {
		t.Errorf("%d, released %d times", n, released)
	}
	if _, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0); err == nil {
		t.Error("the refused one's tun is still open")
	}
	if _, c := h.stats(one); c != 0 || h.networkChanged(one) != 0 {
		t.Error("the first one isn't up any more")
	}
	if c := h.stop(one + 1); c != core.ErrStopped {
		t.Errorf("another number: %d", c)
	}
	if c := h.stop(one); c != 0 || released != 3 {
		t.Errorf("%d, released %d times", c, released)
	}
	if _, c := h.stats(one); c != core.ErrStopped || h.networkChanged(one) != core.ErrStopped || h.stop(one) != core.ErrStopped || released != 3 {
		t.Errorf("after it was stopped: %d, released %d times", c, released)
	}
	h.last = math.MaxInt32
	if two := h.start(core.AmneziaWG, aTun(t), settings, yes, release); two != 1 || h.stop(two) != 0 {
		t.Errorf("after the last number: %d", two)
	}
}

// Whatever comes at the same time: every callback is given back once, never while it's being asked, and nothing hangs.
func TestAllAtOnce(t *testing.T) {
	var h holder
	var wg sync.WaitGroup
	var up atomic.Int32
	for i := range 40 {
		fd := aTun(t)
		wg.Go(func() {
			var asking, released atomic.Int32
			n := h.start(core.Kind(1+i%2), fd, settings, func(int) bool {
				asking.Add(1)
				defer asking.Add(-1)
				return released.Load() == 0
			}, func() {
				if asking.Load() != 0 || released.Add(1) != 1 {
					t.Error("given back while it's asked, or twice")
				}
			})
			if n > 0 {
				up.Add(1)
				var both sync.WaitGroup
				both.Go(func() { h.networkChanged(n) })
				both.Go(func() { h.stats(n) })
				both.Go(func() { h.stop(n) })
				both.Go(func() { h.stop(n) })
				both.Wait()
				if _, c := h.stats(n); c != core.ErrStopped {
					t.Errorf("still there: %d", c)
				}
			} else if n != int32(core.ErrBusy) {
				t.Errorf("%d", n)
			}
			if released.Load() != 1 {
				t.Errorf("given back %d times", released.Load())
			}
		})
	}
	wg.Wait()
	if up.Load() == 0 || h.core != nil || h.busy {
		t.Error("none was up, or one still is")
	}
}
