package core

import (
	"os"
	"sync"

	"golang.org/x/sys/unix"
)

// The MTU when the tun can't say its own: WireGuard's.
const usualMTU = 1420

// tun is the descriptor that Android made, as both libraries want it (each has an Event type of its own: E). Theirs
// leave it open, or to the garbage collector, when they can't use it; and one that is closed twice may be another's by
// then. An Android tun has no offloads, so there is nothing else that theirs would do.
type tun[E any] struct {
	file   *os.File
	mtu    int
	events chan E
	once   sync.Once
	err    error
}

// newTun takes fd over: it is closed when there's an error.
func newTun[E any](fd int) (*tun[E], error) {
	if err := unix.SetNonblock(fd, true); err != nil { // (else a Read wouldn't end when it is closed)
		CloseFd(fd)
		return nil, ErrTun
	}
	mtu := mtuOf(fd)
	return &tun[E]{file: os.NewFile(uintptr(fd), "tun"), mtu: mtu, events: make(chan E)}, nil
}

func (t *tun[E]) File() *os.File        { return t.file }
func (t *tun[E]) MTU() (int, error)     { return t.mtu, nil }
func (t *tun[E]) Name() (string, error) { return "tun", nil }
func (t *tun[E]) Events() <-chan E      { return t.events } // (nothing comes: Android has it up already)
func (t *tun[E]) BatchSize() int        { return 1 }

func (t *tun[E]) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	n, err := t.file.Read(bufs[0][offset:])
	if err != nil {
		return 0, err
	}
	sizes[0] = n
	return 1, nil
}

func (t *tun[E]) Write(bufs [][]byte, offset int) (int, error) {
	done, failed := 0, error(nil)
	for _, b := range bufs {
		if _, err := t.file.Write(b[offset:]); err != nil {
			failed = err // (one that the tun doesn't take doesn't hold up the others)
		} else {
			done++
		}
	}
	return done, failed
}

func (t *tun[E]) Close() error {
	t.once.Do(func() {
		close(t.events)
		t.err = t.file.Close()
	})
	return t.err
}
