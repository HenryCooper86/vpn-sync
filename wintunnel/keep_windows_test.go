package main

import (
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// The status is read while the service writes it anew. Windows refuses to open a file in the moment it is replaced, and a refusal
// isn't "nothing is up": connect once took a tunnel that had just come up for another's, and stopped it.
func TestStatusRead(t *testing.T) {
	dir := t.TempDir()
	k := &keeper{data: dir, public: dir}
	s := status{pid: 7, id: strings.Repeat("a", 32), peer: "p", since: 1}
	if err := k.say(s); err != nil {
		t.Fatal(err)
	}
	var written atomic.Int64
	done := make(chan struct{})
	go func() {
		defer close(done)
		for end := time.Now().Add(4 * time.Second); time.Now().Before(end); {
			s.since++
			if k.say(s) == nil {
				written.Add(1)
			}
		}
	}()
	reads, missed := 0, 0
	for over := false; !over; reads++ {
		select {
		case <-done:
			over = true
		default:
		}
		if _, ok := k.status(); !ok {
			missed++
		}
	}
	t.Logf("written %d times, read %d times", written.Load(), reads)
	if written.Load() < 100 {
		t.Fatal("it was hardly written meanwhile: this says nothing")
	}
	if missed > 0 {
		t.Errorf("%d of %d times the status wasn't read while it was written anew", missed, reads)
	}
}
