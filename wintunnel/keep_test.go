package main

import (
	"context"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const id1, id2 = "0123456789abcdef0123456789abcdef", "fedcba9876543210fedcba9876543210"

// a service's process with its folders; names are what can be looked up
func newKeeper(t *testing.T, names map[string]string) *keeper {
	d := t.TempDir()
	k := &keeper{data: filepath.Join(d, "data"), public: filepath.Join(d, "public"), pid: 100}
	for _, f := range []string{k.data, k.public} {
		if err := os.Mkdir(f, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	k.lookup = func(_ context.Context, n string) ([]netip.Addr, error) {
		if a, ok := names[n]; ok {
			var l []netip.Addr
			for _, s := range strings.Split(a, " ") {
				l = append(l, netip.MustParseAddr(s))
			}
			return l, nil
		}
		return nil, errors.New("not found")
	}
	return k
}

func files(t *testing.T, k *keeper) string {
	var l []string
	for _, d := range []string{k.data, k.public} {
		e, err := os.ReadDir(d)
		if err != nil {
			t.Fatal(err)
		}
		for _, f := range e {
			l = append(l, f.Name())
		}
	}
	return strings.Join(l, " ")
}

func asks(id string, block, start bool, profile string) request {
	return request{id: id, do: "connect", block: block, start: start, profile: profile}
}

var here = map[string]string{"server.example": "2001:db8::9 192.0.2.9"}

func TestRequests(t *testing.T) {
	for _, r := range []request{asks(id1, true, false, good), asks(id1, false, true, ""), {id: id2, do: "disconnect"}, {id: id2, do: "start", start: true}} {
		if again, err := readRequest(r.text()); err != nil || again != r {
			t.Errorf("%+v read as %+v, %v", r, again, err)
		}
	}
	g := asks(id1, true, false, good).text()
	for name, text := range map[string]string{
		"nothing":                    "",
		"only the mark":              requestMark,
		"another mark":               strings.Replace(g, "REQUEST-1", "REQUEST-2", 1),
		"an id with a path":          strings.Replace(g, id1, "../../0123456789abcdef0123456789a", 1),
		"an id in capitals":          strings.Replace(g, id1, strings.ToUpper(id1), 1),
		"no id":                      strings.Replace(g, "id="+id1+"\n", "", 1),
		"something nobody knows":     strings.Replace(g, "block=", "run=calc.exe\nblock=", 1),
		"something twice":            strings.Replace(g, "block=yes", "block=yes\nblock=no", 1),
		"another thing to do":        strings.Replace(g, "do=connect", "do=remove", 1),
		"neither yes nor no":         strings.Replace(g, "start=no", "start=maybe", 1),
		"lines as Windows ends them": strings.ReplaceAll(g, "\n", "\r\n"),
		"a profile to disconnect":    strings.Replace(g, "do=connect", "do=disconnect", 1),
	} {
		if text == g {
			t.Fatalf("%s: nothing is wrong with it", name)
		}
		if r, err := readRequest(text); err == nil {
			t.Errorf("%s: taken as %+v", name, r)
		}
	}
}

func TestConnect(t *testing.T) {
	k := newKeeper(t, here)
	if err := k.take(asks(id1, true, true, good), false); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(k.next()); strings.Contains(string(b), "# this computer") {
		t.Error("the profile was passed on as it came")
	}
	n := k.begin(asked)
	if n == nil || n.id != id1 || !n.block || !n.start || n.at.String() != "192.0.2.9" {
		t.Fatalf("begins with %+v", n)
	}
	k.say(status{pid: k.pid, id: id1, block: true, start: true, peer: keyB})
	if f := files(t, k); f != "profile status" {
		t.Errorf("there is %s", f)
	}
	// what is refused leaves what is up
	before, _ := os.ReadFile(k.profile())
	for _, h := range hostile() {
		if err := k.take(asks(id2, false, false, h.text), true); codeOf(err) != codeProfile || err == nil {
			t.Errorf("%s: %v", h.name, err)
		}
	}
	if err := k.take(asks(id2, true, false, is("AllowedIPs", "10.0.0.0/8")), true); err == nil || codeOf(err) != codeBlock {
		t.Errorf("a block that can't be: %v", err)
	}
	if err := k.take(asks(id2, true, false, is("Endpoint", "nowhere.example:1")), true); err == nil || codeOf(err) != codeName {
		t.Errorf("a name that isn't found: %v", err)
	}
	after, _ := os.ReadFile(k.profile())
	if string(before) != string(after) || files(t, k) != "profile status" {
		t.Errorf("what is up was changed, or something is left: %s", files(t, k))
	}
	// the same name, while nothing can be looked up: its last address. Another one: not
	k.lookup = func(context.Context, string) ([]netip.Addr, error) { return nil, errors.New("blocked") }
	if err := k.take(asks(id2, false, false, good), true); err != nil {
		t.Errorf("by the last address: %v", err)
	}
	if n := load(k.next()); n == nil || n.at.String() != "192.0.2.9" || n.id != id2 {
		t.Errorf("next is %+v", n)
	}
}

// What a name says may be another computer's lie: an address no server has isn't taken.
func TestLookedUp(t *testing.T) {
	for said, want := range map[string]string{"127.0.0.1": "", "::1": "", "0.0.0.0": "", "::ffff:127.0.0.1": "", "224.0.0.1 ::": "", "2001:db8::9": "2001:db8::9", "127.0.0.1 192.0.2.7": "192.0.2.7", "::ffff:192.0.2.7": "192.0.2.7"} {
		a, err := newKeeper(t, map[string]string{"server.example": said}).find("server.example", 1e9)
		if (err == nil) != (want != "") || err == nil && a.String() != want {
			t.Errorf("%s: %v, %v", said, a, err)
		}
	}
}

func TestStart(t *testing.T) {
	// up prepares a service that connected with it, and whose process went as said
	up := func(start, block bool) *keeper {
		k := newKeeper(t, here)
		if err := k.take(asks(id1, block, start, good), false); err != nil {
			t.Fatal(err)
		}
		if k.begin(asked) == nil {
			t.Fatal("not up")
		}
		k.say(status{pid: k.pid, id: id1, block: block, start: start, peer: keyB, since: 5})
		return k
	}
	for _, start := range []bool{true, false} {
		k := up(start, false)
		k.ended(asked, true) // (the computer goes down)
		if s, ok := k.status(); ok != start || ok && (s.pid != 0 || !s.start) {
			t.Errorf("start %v, down: the status is %+v %v", start, s, ok)
		}
		k.pid++
		if n := k.begin(boot); (n != nil) != start {
			t.Errorf("start %v: at the computer's start it begins with %v", start, n)
		}
		k = up(start, false) // (ended by force: no tidying up)
		k.pid++
		if k.begin(crashed) == nil {
			t.Error("ended by force: Windows starts it again, and it doesn't connect")
		}
		k = up(start, false)
		k.ended(asked, true)
		if k.begin(asked) != nil {
			t.Error("started by hand, it connects without being asked to")
		}
	}
	// at the start the address may be another; with the block nothing is asked before the tunnel is there
	for _, block := range []bool{true, false} {
		k := up(true, block)
		asks := 0
		k.lookup = func(context.Context, string) ([]netip.Addr, error) {
			asks++
			return []netip.Addr{netip.MustParseAddr("192.0.2.77")}, nil
		}
		want := map[bool]string{true: "192.0.2.9", false: "192.0.2.77"}[block]
		if n := k.begin(boot); n == nil || n.at.String() != want || (asks == 0) != block || load(k.profile()).at != n.at {
			t.Errorf("block %v: begins with %+v after %d questions", block, n, asks)
		}
	}
	// switched while it's up
	k := up(false, true)
	if err := k.take(request{id: id2, do: "start", start: true}, true); err != nil || !load(k.profile()).start {
		t.Errorf("start on: %v", err)
	}
	if s, _ := k.status(); !s.start || !s.block || s.since != 5 {
		t.Errorf("the status is %+v", s)
	}
	if err := k.take(request{id: id2, do: "start"}, true); err != nil || load(k.profile()).start {
		t.Errorf("start off: %v", err)
	}
	// with nothing up
	k = newKeeper(t, here)
	if err := k.take(request{id: id2, do: "start", start: true}, false); err == nil || codeOf(err) != codeFailed {
		t.Errorf("start on, with nothing connected: %v", err)
	}
	if err := k.take(request{id: id2, do: "start"}, false); err != nil {
		t.Errorf("start off, with nothing connected: %v", err)
	}
}

func TestDisconnect(t *testing.T) {
	k := newKeeper(t, here)
	k.take(asks(id1, true, true, good), false)
	k.begin(asked)
	k.say(status{pid: k.pid, id: id1, block: true, start: true, peer: keyB, since: 5})
	os.WriteFile(k.conf(), []byte("x"), 0o600)
	k.take(asks(id2, true, true, good), true)
	if err := k.take(request{id: id2, do: "disconnect"}, true); err != nil {
		t.Fatal(err)
	}
	// (the block still holds until the service has stopped, and the status says so)
	if s, ok := k.status(); !ok || !s.block || s.start {
		t.Errorf("before it has stopped the status is %+v, %v", s, ok)
	}
	k.ended(asked, true)
	if f := files(t, k); f != "" {
		t.Errorf("left: %s", f)
	}
	for _, w := range []why{asked, boot, crashed} {
		if k.begin(w) != nil {
			t.Errorf("it connects again (%d)", w)
		}
	}
	// after one that was ended by force: another process does it
	k.take(asks(id1, true, true, good), false)
	k.begin(asked)
	k.say(status{pid: 55, id: id1, block: true, start: true, peer: keyB, since: 5})
	os.WriteFile(k.profile()+".new", []byte("half"), 0o600)
	if err := k.take(request{id: id2, do: "disconnect"}, false); err != nil || files(t, k) != "" {
		t.Errorf("after one ended by force: %v, left: %s", err, files(t, k))
	}
}

func TestFailedAndReplaced(t *testing.T) {
	k := newKeeper(t, here)
	k.take(asks(id1, false, true, good), false)
	k.begin(asked)
	k.say(status{pid: k.pid, id: id1, start: true, peer: keyB})
	k.ended(asked, false)
	if f := files(t, k); f != "" {
		t.Errorf("Connect that didn't work leaves %s", f)
	}
	// the next process was faster: the one before touches nothing of it
	k.take(asks(id2, true, true, good), false)
	k.begin(asked)
	k.say(status{pid: 200, id: id2, block: true, start: true, peer: keyB})
	k.ended(asked, false)
	if f := files(t, k); f != "profile status" {
		t.Errorf("of the next one there is %s", f)
	}
}

// Ended by force between any two steps: the computer's next start finds the profile that was up, whole, or the new one,
// whole, and `disconnect` clears it.
func TestCutShort(t *testing.T) {
	for i, left := range []func(k *keeper){
		func(k *keeper) { os.WriteFile(k.next()+".new", []byte(keptMark), 0o600) },
		func(k *keeper) { os.WriteFile(k.next(), []byte(keptMark+"\nid="), 0o600) },
		func(k *keeper) { k.take(asks(id2, false, true, good), true) },
		func(k *keeper) { k.take(asks(id2, false, true, good), true); os.Rename(k.next(), k.profile()) },
		func(k *keeper) { os.WriteFile(k.conf(), []byte("half"), 0o600) },
		func(k *keeper) { os.Remove(filepath.Join(k.public, "status")) },
	} {
		k := newKeeper(t, here)
		k.take(asks(id1, false, true, good), false)
		k.begin(asked)
		k.say(status{pid: k.pid, id: id1, start: true, peer: keyB})
		left(k)
		k.pid++
		// (accepted but never begun with, in the third: that isn't what it was up with)
		if n := k.begin(boot); n == nil || n.id != map[bool]string{true: id2, false: id1}[i == 3] {
			t.Errorf("%d: the next start connects with %+v", i, n)
		}
		if err := k.take(request{id: id2, do: "disconnect"}, false); err != nil || files(t, k) != "" {
			t.Errorf("disconnect: %v, left: %s", err, files(t, k))
		}
	}
	// what is kept was damaged: nothing is connected with it, and it goes
	k := newKeeper(t, here)
	k.take(asks(id1, false, true, good), false)
	k.begin(asked)
	b, _ := os.ReadFile(k.profile())
	for name, text := range map[string]string{
		"half": string(b[:len(b)/2]), "PostUp in it": strings.Replace(string(b), "Address", "PostUp = calc.exe\nAddress", 1),
		"another address": strings.Replace(string(b), "at=192.0.2.9", "at=127.0.0.1", 1), "a block that can't be": strings.Replace(strings.Replace(string(b), "block=no", "block=yes", 1), "0.0.0.0/0, ::/0", "10.0.0.0/8", 1),
	} {
		if text == string(b) {
			t.Fatal(name)
		}
		os.WriteFile(k.profile(), []byte(text), 0o600)
		if k.begin(boot) != nil || files(t, k) != "" {
			t.Errorf("%s: connects, or is left: %s", name, files(t, k))
		}
	}
}

func TestAnswers(t *testing.T) {
	k := newKeeper(t, here)
	k.answer(id1, refuse("it's too long"))
	b, _ := os.ReadFile(filepath.Join(k.public, "result"))
	if r, ok := readResult(string(b)); !ok || r != (result{id1, 10, "this profile can't be used: it's too long"}) {
		t.Errorf("%+v %v", r, ok)
	}
	k.answer(id2, nil)
	b, _ = os.ReadFile(filepath.Join(k.public, "result"))
	if r, ok := readResult(string(b)); !ok || r.code != 0 || r.id != id2 {
		t.Errorf("%+v %v", r, ok)
	}
	for _, s := range []status{{}, {pid: 7, id: id1, block: true, peer: keyB, since: 1798500000}, {id: id2, start: true, peer: keyA}} {
		if again, ok := readStatus(s.text()); s.id != "" && (!ok || again != s) {
			t.Errorf("%+v read as %+v", s, again)
		}
	}
}

// The secret keys are in no file that everyone can read.
func TestSecrets(t *testing.T) {
	k := newKeeper(t, here)
	k.take(asks(id1, true, true, good), false)
	k.begin(asked)
	k.say(status{pid: k.pid, id: id1, peer: load(k.profile()).profile.public})
	k.take(asks(id2, true, true, is("PublicKey", keyA+"x")), true)
	k.answer(id2, k.take(asks(id2, true, true, is("PrivateKey", keyA+"x")), true))
	e, _ := os.ReadDir(k.public)
	for _, f := range e {
		if b, _ := os.ReadFile(filepath.Join(k.public, f.Name())); strings.Contains(string(b), keyA[:40]) {
			t.Errorf("a key is in %s", f.Name())
		}
	}
	if len(e) != 2 {
		t.Errorf("%d files looked at", len(e))
	}
}

// The app is gone only when the folder it was put in is there and it isn't: not when more is missing, or can't be looked at.
func TestLook(t *testing.T) {
	d, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	is := func(name, app string, want where) {
		t.Helper()
		if got := look(app); got != want {
			t.Errorf("%s: %v, expected %v", name, got, want)
		}
	}
	home := filepath.Join(d, "home")
	app := filepath.Join(home, "VPN Sync", "VPN Sync.exe")
	is("the person's folder isn't there yet", app, unsure)
	os.Mkdir(home, 0o700)
	is("its own folder is gone", app, gone)
	os.Mkdir(filepath.Dir(app), 0o700)
	is("its program is gone", app, gone)
	os.WriteFile(app, nil, 0o600)
	is("it's there", app, there)
	is("none was told of", "", there)
	for _, p := range []string{"VPN Sync.exe", filepath.Dir(app) + "/../x/VPN Sync.exe", `\\server.example\share\VPN Sync.exe`, `\\?\C:\nowhere\x.exe`} {
		is(p, p, unsure)
	}
	link := filepath.Join(d, "link")
	if err := os.Symlink(home, link); err != nil {
		t.Skip("no links can be made here: ", err)
	}
	by := filepath.Join(link, "VPN Sync", "VPN Sync.exe")
	is("by a link", by, there)
	os.RemoveAll(filepath.Dir(app))
	is("by a link, gone", by, gone)
	os.Remove(home)
	is("by a link that leads nowhere", by, unsure)
	os.Remove(link)
	os.Symlink(link, link)
	is("by a link to itself", by, unsure)
}

// Once more: what didn't come up is the next to connect with again; not over a newer one, and not another's.
func TestAgain(t *testing.T) {
	k := newKeeper(t, here)
	if err := k.take(asks(id1, true, true, good), false); err != nil {
		t.Fatal(err)
	}
	if k.again(id1) {
		t.Error("before it was begun with")
	}
	if n := k.begin(asked); n == nil || n.id != id1 {
		t.Fatalf("begins with %+v", n)
	}
	if k.again(id2) {
		t.Error("another's")
	}
	if !k.again(id1) || load(k.profile()) != nil {
		t.Error("isn't the next")
	}
	k.undo(id2)
	if load(k.next()) == nil {
		t.Error("another's was undone")
	}
	k.undo(id1)
	if load(k.next()) != nil || load(k.profile()) == nil {
		t.Error("isn't undone")
	}
	if !k.again(id1) {
		t.Error("isn't the next, the second time")
	}
	if n := k.begin(asked); n == nil || n.id != id1 || !n.block || !n.start {
		t.Errorf("begins again with %+v", n)
	}
	if err := k.take(asks(id2, false, false, good), true); err != nil {
		t.Fatal(err)
	}
	if k.again(id1) || load(k.next()).id != id2 {
		t.Error("over a newer one")
	}
}

// Stopped by something else, and started with nothing asked: it doesn't connect, and keeps the profile only when it's to connect
// at the computer's next start.
func TestKeptForTheStart(t *testing.T) {
	for _, start := range []bool{true, false} {
		k := newKeeper(t, here)
		if err := k.take(asks(id1, true, start, good), false); err != nil {
			t.Fatal(err)
		}
		if k.begin(asked) == nil {
			t.Fatal("doesn't begin")
		}
		k.ended(asked, true)
		if k.begin(asked) != nil {
			t.Errorf("start %v: connects though nobody asked", start)
		}
		if has := load(k.profile()) != nil; has != start {
			t.Errorf("start %v: the profile is there: %v", start, has)
		}
	}
}
