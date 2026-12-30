package main

import (
	"math"
	"sync"

	"vpnsync/androidtunnel/core"
)

// holder is the one tunnel there may be at a time, with the number by which the app knows it. A number isn't used
// again, so one that is out of date never means another tunnel.
type holder struct {
	mu      sync.Mutex // for the fields only: never held while a tunnel starts, stops or asks the app something
	last    int32
	busy    bool // one is on its way up
	core    core.Core
	release func()
}

var held holder

// start puts a tunnel up and returns its number, or a code (below 0). The descriptor is closed when it's a code; release
// is called once, when protect won't be called any more: after the tunnel was stopped, or before a code is returned.
func (h *holder) start(k core.Kind, fd int, settings string, protect func(int) bool, release func()) int32 {
	h.mu.Lock()
	if h.busy || h.core != nil {
		h.mu.Unlock()
		core.CloseFd(fd)
		release()
		return int32(core.ErrBusy)
	}
	h.busy = true
	h.mu.Unlock()

	c, err := core.Start(k, fd, settings, protect)
	if err != nil {
		release()
	}

	h.mu.Lock()
	defer h.mu.Unlock()
	h.busy = false
	if err != nil {
		return int32(core.CodeOf(err))
	}
	if h.last == math.MaxInt32 {
		h.last = 0
	}
	h.last++
	h.core, h.release = c, release
	return h.last
}

func (h *holder) get(n int32) core.Core {
	h.mu.Lock()
	defer h.mu.Unlock()
	if n != h.last {
		return nil
	}
	return h.core
}

func (h *holder) stats(n int32) (core.Stats, core.Code) {
	c := h.get(n)
	if c == nil {
		return core.Stats{}, core.ErrStopped
	}
	s, err := c.Stats()
	return s, core.CodeOf(err)
}

func (h *holder) networkChanged(n int32) core.Code {
	c := h.get(n)
	if c == nil {
		return core.ErrStopped
	}
	return core.CodeOf(c.NetworkChanged())
}

// stop returns when the tunnel is gone and its descriptor closed: for a second one at the same time too. Until then a
// new one can't start.
func (h *holder) stop(n int32) core.Code {
	c := h.get(n)
	if c == nil {
		return core.ErrStopped
	}
	c.Close() // (waits for a protect that is being asked)
	h.mu.Lock()
	release := h.release
	if h.core == c {
		h.core, h.release = nil, nil
	} else {
		release = nil // (the other one did it, and a new tunnel may be up already)
	}
	h.mu.Unlock()
	if release != nil {
		release()
	}
	return 0
}
