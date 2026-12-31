package core

import (
	"bytes"
	"errors"
	"io"
	"strconv"
	"sync"
)

// engine is what WireGuard's Device and AmneziaWG's have in common, which is all that is needed of them.
type engine interface {
	IpcSet(settings string) error
	IpcGetOperation(w io.Writer) error
	DisableSomeRoamingForBrokenMobileSemantics()
	Up() error
	BindUpdate() error
	SendKeepalivesToPeersWithCurrentKeypair()
	Wait() chan struct{}
	Close()
}

type tunnel struct {
	engine
	mu     sync.Mutex // a change of the network and Close, one after the other
	closed bool
}

// bringUp gives d its settings and starts it. d is closed, and its tun with it, when that doesn't work.
func bringUp(d engine, settings string) (Core, error) {
	if d.IpcSet(settings) != nil { // (not passed on: it quotes the line)
		d.Close()
		return nil, ErrSettings
	}
	d.DisableSomeRoamingForBrokenMobileSemantics() // (as WireGuard's app does: the server stays where the profile says)
	if err := d.Up(); err != nil {
		d.Close()
		return nil, code(err)
	}
	return &tunnel{engine: d}, nil
}

// code is protect's no, when that is what it was, and nothing of what the library said.
func code(err error) Code {
	if errors.Is(err, ErrProtect) {
		return ErrProtect
	}
	return ErrOther
}

func (t *tunnel) ended() bool {
	select {
	case <-t.Wait():
		return true
	default:
		return false
	}
}

func (t *tunnel) Stats() (Stats, error) {
	var s tally
	err := t.IpcGetOperation(&s)
	// (looked at afterwards: a device that is closing has no peers any more, and would say 0 to everything)
	if t.ended() {
		t.mu.Lock()
		defer t.mu.Unlock()
		if t.closed {
			return Stats{}, ErrStopped
		}
		return Stats{}, ErrEnded
	}
	if err != nil {
		return Stats{}, ErrOther
	}
	return s.stats(), nil
}

func (t *tunnel) NetworkChanged() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	switch {
	case t.closed:
		return ErrStopped
	case t.ended():
		return ErrEnded
	}
	if err := t.BindUpdate(); err != nil {
		return code(err) // (it has no sockets now, so nothing goes out until the next change)
	}
	// so that the server learns the new address now, not with the next packet
	t.SendKeepalivesToPeersWithCurrentKeypair()
	return nil
}

func (t *tunnel) Close() error {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.closed = true
	t.engine.Close() // (does nothing the second time)
	return nil
}

// tally reads the numbers out of what a device says of itself. The keys are in there too, and stay there.
type tally struct {
	received, sent, sec, answered int64
}

func (t *tally) Write(b []byte) (int, error) {
	for l := range bytes.Lines(b) {
		k, v, _ := bytes.Cut(bytes.TrimSuffix(l, []byte("\n")), []byte("="))
		switch string(k) {
		case "rx_bytes":
			t.received += number(v)
		case "tx_bytes":
			t.sent += number(v)
		case "last_handshake_time_sec":
			t.sec = number(v)
		case "last_handshake_time_nsec": // (after the seconds, always)
			t.answered = max(t.answered, t.sec*1000+number(v)/1e6)
		}
	}
	return len(b), nil
}

func (t *tally) stats() Stats { return Stats{Received: t.received, Sent: t.sent, Answered: t.answered} }

func number(b []byte) int64 {
	n, _ := strconv.ParseInt(string(b), 10, 64)
	return n
}
