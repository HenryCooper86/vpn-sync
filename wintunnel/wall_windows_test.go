package main

import (
	"os"
	"testing"
	"time"

	"vpnsync/wintunnel/trial/tools"
)

// The block of this program's own lets the service through, and nobody else who runs the same program. (Here who runs the test is
// the service, and there is no tunnel. While it's up this computer reaches nothing: for some seconds.)
func TestWall(t *testing.T) {
	other := tools.NewPerson(t, "vpnsync-w")
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	if out, code := tools.Admin("icacls", exe, "/grant", "*"+other.SID+":RX"); code != 0 {
		t.Fatal(out)
	}
	copied := tools.Tool(t, `C:\trial-wall`)
	const to = "1.1.1.1:443"
	mine := func(program string) bool { _, code := tools.Admin(program, "tools", "out", to); return code == 0 }
	theirs := func() bool {
		out, code := other.As(t, "", exe, "tools", "out", to)
		if code != 0 && code != 1 {
			t.Fatalf("it doesn't run: %d %s", code, out)
		}
		return code == 0
	}
	if !mine(exe) || !mine(copied) || !theirs() {
		t.Fatal("the outside isn't reached without the block: nothing below would say anything")
	}
	w, err := nothingPast(0x1234, me(t))
	if err != nil {
		t.Fatal(err)
	}
	stop := time.AfterFunc(30*time.Second, func() { os.Exit(3) })
	a, b, c, missing := mine(exe), mine(copied), theirs(), w.missing()
	w.down()
	stop.Stop()
	if !a {
		t.Error("the service itself is blocked")
	}
	if b {
		t.Error("another program gets out")
	}
	if c {
		t.Error("another person gets out with the service's program")
	}
	if missing != nil {
		t.Errorf("its rules aren't in Windows' filter: %v", missing)
	}
	if !theirs() {
		t.Error("still blocked when it's down")
	}
}

// Rules that are gone from Windows' filter are noticed, and end the service as a crash does.
func TestGuard(t *testing.T) {
	ended := false
	was := die
	die = func() { ended = true }
	defer func() { die = was }()
	w, err := onlyTheseNames(nil) // (rules like the block's, that block less)
	if err != nil {
		t.Fatal(err)
	}
	defer w.down()
	s := &service{block: true, came: true, hold: w}
	if s.guard(); ended {
		t.Fatal("ended with all rules there")
	}
	if err = w.s.DeleteRule(w.rules[len(w.rules)-1]); err != nil {
		t.Fatal(err)
	}
	if s.guard(); !ended {
		t.Error("a rule is gone, and it goes on")
	}
	ended = false
	for name, s := range map[string]*service{"without the block": {came: true, hold: w}, "not up yet": {block: true, hold: w}, "over": {block: true, came: true, over: true, hold: w}} {
		if s.guard(); ended {
			t.Errorf("%s: ended", name)
		}
	}
}
