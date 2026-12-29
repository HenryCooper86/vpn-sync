package main

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"net/netip"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// What goes between the app's side and the service, and what the service keeps: all of it is a first line, then a line
// "name=value" for each thing, each once and only those that belong there; then, where there is one, an empty line and the profile.

const (
	requestMark = "VPNSYNC-REQUEST-1"
	keptMark    = "VPNSYNC-KEPT-1"
)

var idForm = regexp.MustCompile(`^[0-9a-f]{32}$`)

func readFields(text, mark string, names ...string) (map[string]string, string, error) {
	head, rest, _ := strings.Cut(text, "\n\n")
	lines := strings.Split(strings.TrimSuffix(head, "\n"), "\n")
	bad := errors.New("it isn't in the form it should have")
	if lines[0] != mark {
		return nil, "", bad
	}
	v := map[string]string{}
	for _, l := range lines[1:] {
		k, x, has := strings.Cut(l, "=")
		if _, twice := v[k]; !has || twice || !slices.Contains(names, k) {
			return nil, "", bad
		}
		v[k] = x
	}
	if len(v) != len(names) {
		return nil, "", bad
	}
	return v, rest, nil
}

func yes(b bool) string {
	if b {
		return "yes"
	}
	return "no"
}

func isYes(s string) (bool, bool) { return s == "yes", s == "yes" || s == "no" }

// request is what the app's side asks of the service, by a file in the drop folder.
type request struct {
	id, do       string // do: connect, disconnect, start
	block, start bool
	profile      string
}

func (r request) text() string {
	return fmt.Sprintf("%s\nid=%s\ndo=%s\nblock=%s\nstart=%s\n\n%s", requestMark, r.id, r.do, yes(r.block), yes(r.start), r.profile)
}

func readRequest(text string) (r request, err error) {
	v, rest, err := readFields(text, requestMark, "id", "do", "block", "start")
	if err != nil {
		return r, err
	}
	var ok1, ok2 bool
	r = request{id: v["id"], do: v["do"], profile: rest}
	r.block, ok1 = isYes(v["block"])
	r.start, ok2 = isYes(v["start"])
	if !idForm.MatchString(r.id) || !ok1 || !ok2 || !slices.Contains([]string{"connect", "disconnect", "start"}, r.do) || r.do != "connect" && rest != "" {
		return request{}, errors.New("it isn't in the form it should have")
	}
	return r, nil
}

// kept is what the service connects with: checked, and with the address the server's name had.
type kept struct {
	id           string // of the request it came with
	block, start bool
	at           netip.Addr
	profile      *profile
}

func (k *kept) text() string {
	return fmt.Sprintf("%s\nid=%s\nblock=%s\nstart=%s\nat=%s\n\n%s", keptMark, k.id, yes(k.block), yes(k.start), k.at, k.profile.text())
}

func readKept(text string) (*kept, error) {
	v, rest, err := readFields(text, keptMark, "id", "block", "start", "at")
	if err != nil {
		return nil, err
	}
	k := &kept{id: v["id"]}
	var ok1, ok2, ok3 bool
	k.block, ok1 = isYes(v["block"])
	k.start, ok2 = isYes(v["start"])
	k.at, ok3 = hostAddress(v["at"])
	if !idForm.MatchString(k.id) || !ok1 || !ok2 || !ok3 {
		return nil, errors.New("it isn't in the form it should have")
	}
	if k.profile, err = readProfile(rest); err != nil {
		return nil, err
	}
	_, err = k.profile.tunnel(k.block, k.at)
	return k, err
}

// status is for everyone to read. It is written before anything is put up and goes after it was taken down; whether it
// still holds is for who reads it to compare with the service (statusNow): one that was ended by force can't tidy up.
type status struct {
	pid          uint32 // the service's process; 0: nothing is up, and what follows is what the next start of the computer does
	id           string
	block, start bool
	peer         string
	since        int64 // 0: not up yet
}

func (s status) text() string {
	return fmt.Sprintf("pid=%d\nid=%s\nblock=%s\nstart=%s\npeer=%s\nsince=%d\n", s.pid, s.id, yes(s.block), yes(s.start), s.peer, s.since)
}

func readStatus(text string) (s status, ok bool) {
	var block, start string
	n, _ := fmt.Sscanf(text, "pid=%d\nid=%s\nblock=%s\nstart=%s\npeer=%s\nsince=%d\n", &s.pid, &s.id, &block, &start, &s.peer, &s.since)
	s.block, s.start = block == "yes", start == "yes"
	return s, n == 6
}

type result struct {
	id   string
	code int
	text string
}

func readResult(text string) (r result, ok bool) {
	l := strings.Split(text, "\n")
	if len(l) != 4 {
		return r, false
	}
	n, _ := fmt.Sscanf(l[1], "code=%d", &r.code)
	r.id, r.text = strings.TrimPrefix(l[0], "id="), strings.TrimPrefix(l[2], "text=")
	return r, n == 1 && idForm.MatchString(r.id)
}

// keeper is the service's hands on its files. In data, which only SYSTEM and administrators can open: next, a profile that
// was accepted and waits for the service to start with it; profile, what it is or was up with. In public, which everybody
// can read: status and result, the answer to the last request.
type keeper struct {
	data, public string
	pid          uint32
	lookup       func(context.Context, string) ([]netip.Addr, error)
}

type why int

const (
	asked   why = iota // somebody started the service
	boot               // the computer did
	crashed            // Windows did, after it had ended by itself
)

func (k *keeper) next() string    { return filepath.Join(k.data, "next") }
func (k *keeper) profile() string { return filepath.Join(k.data, "profile") }

// write puts a file in place of another at once: whoever reads finds the one or the other, whole.
func write(path, text string) error {
	tmp := path + ".new"
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_TRUNC, 0o600)
	if err == nil {
		_, err = f.WriteString(text)
		err = errors.Join(err, f.Sync(), f.Close())
	}
	for i := 0; err == nil; i++ {
		// (Windows refuses while somebody reads the old one: for a moment only)
		if err = os.Rename(tmp, path); err == nil || i == 40 {
			break
		}
		err = nil
		time.Sleep(25 * time.Millisecond)
	}
	if err != nil {
		os.Remove(tmp)
	}
	return err
}

// read reads what write may be putting there anew just now. Windows refuses that for a moment, and a refusal isn't "there is
// none": connect took a tunnel that had just come up for another's, and stopped it.
func read(path string) []byte {
	for i := 0; ; i++ {
		b, err := os.ReadFile(path)
		if err == nil || errors.Is(err, fs.ErrNotExist) || i == 40 {
			return b
		}
		time.Sleep(25 * time.Millisecond)
	}
}

func remove(path string) error {
	err := os.Remove(path)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	return err
}

func load(path string) *kept {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	k, err := readKept(string(b))
	if err != nil {
		return nil
	}
	return k
}

func (k *keeper) answer(id string, err error) {
	r := result{id: id, text: "done"}
	if err != nil {
		r.code, r.text = codeOf(err), err.Error()
	}
	write(filepath.Join(k.public, "result"), fmt.Sprintf("id=%s\ncode=%d\ntext=%s\n", r.id, r.code, r.text))
}

func (k *keeper) status() (status, bool) {
	return readStatus(string(read(filepath.Join(k.public, "status"))))
}
func (k *keeper) say(s status) error { return write(filepath.Join(k.public, "status"), s.text()) }

// take does what a request asks for, as far as it can be done without touching the tunnel. up: whether this process has one up.
// A profile is refused here, before anything of what is up is changed.
func (k *keeper) take(r request, up bool) error {
	switch r.do {
	case "connect":
		p, err := readProfile(r.profile)
		if err != nil {
			return err
		}
		n := &kept{id: r.id, block: r.block, start: r.start, profile: p}
		if n.at, err = k.find(p.host, 8*time.Second); err != nil {
			return err
		}
		if _, err = p.tunnel(r.block, n.at); err != nil {
			return err
		}
		// (what is accepted now has to be taken at the computer's next start too: read again as it will be then)
		if err = write(k.next(), n.text()); err == nil {
			if again := load(k.next()); again == nil || again.text() != n.text() {
				err = errors.New("read back, it's another")
			}
		}
		if err != nil {
			remove(k.next())
			return fail(codeFailed, "the profile can't be kept: is the disk full?")
		}
		return nil
	case "disconnect":
		return k.forget()
	default:
		had := load(k.profile())
		if !up {
			if r.start {
				return fail(codeFailed, "nothing is connected")
			}
			return k.forget()
		}
		if had == nil {
			return fail(codeFailed, "nothing is connected")
		}
		had.start = r.start
		if write(k.profile(), had.text()) != nil {
			return fail(codeFailed, "nothing can be written: is the disk full?")
		}
		if s, ok := k.status(); ok && s.pid == k.pid {
			s.start = r.start
			if k.say(s) != nil {
				return fail(codeFailed, "nothing can be written: is the disk full?")
			}
		}
		return nil
	}
}

// find is where the server is. No answer: the address its name had the last time (with a dead tunnel, or everything blocked,
// nothing can be asked).
func (k *keeper) find(host string, wait time.Duration) (netip.Addr, error) {
	if a, ok := hostAddress(host); ok {
		return a, nil
	}
	ctx, stop := context.WithTimeout(context.Background(), wait)
	defer stop()
	list, _ := k.lookup(ctx, host)
	var six netip.Addr
	for _, a := range list {
		if a = a.Unmap(); !canHave(a) {
			continue
		}
		if a.Is4() {
			return a, nil
		}
		if !six.IsValid() {
			six = a
		}
	}
	if six.IsValid() {
		return six, nil
	}
	if had := load(k.profile()); had != nil && had.profile.host == host {
		return had.at, nil
	}
	return netip.Addr{}, fail(codeName, "the server's name wasn't found")
}

// begin says what the service connects with now; nil: with nothing.
func (k *keeper) begin(w why) *kept {
	if w == boot {
		remove(k.next()) // (accepted, but the computer went down before: not what it was up with)
	}
	if n := load(k.next()); n != nil {
		if os.Rename(k.next(), k.profile()) == nil {
			return n
		}
	}
	had := load(k.profile())
	if had == nil || w == asked || w == boot && !had.start {
		if had == nil || !had.start {
			k.forget() // (nothing would ever connect with it again)
		}
		return nil
	}
	// The address may be another by now. With the block nothing goes out before the tunnel is there, so the last one is taken
	if w == boot && !had.block {
		if a, err := k.find(had.profile.host, 5*time.Second); err == nil && a != had.at {
			had.at = a
			write(k.profile(), had.text())
		}
	}
	return had
}

// again makes what it was asked to connect with, and didn't come up, the next thing to connect with, unless there is a newer one.
func (k *keeper) again(id string) bool {
	if _, err := os.Lstat(k.next()); err == nil {
		return false
	}
	had := load(k.profile())
	return had != nil && had.id == id && os.Rename(k.profile(), k.next()) == nil
}

// undo is again's other way: it isn't tried once more after all.
func (k *keeper) undo(id string) {
	if n := load(k.next()); n != nil && n.id == id {
		os.Rename(k.next(), k.profile())
	}
}

// forget: nothing to connect with is left, now or at the computer's next start.
func (k *keeper) forget() error {
	err := errors.Join(remove(k.next()), remove(k.profile()), remove(k.conf()))
	for _, f := range []string{k.next(), k.profile()} {
		remove(f + ".new")
	}
	if s, ok := k.status(); ok && s.pid == k.pid && s.pid != 0 {
		// (the tunnel is still there until the service has stopped)
		s.start = false
		k.say(s)
	} else if ok && err == nil {
		remove(filepath.Join(k.public, "status"))
	}
	if err != nil {
		return fail(codeFailed, "what it connects with can't be removed")
	}
	return nil
}

// ended tidies up after the tunnel, when no newer process has begun. came: whether it was ever up.
func (k *keeper) ended(w why, came bool) {
	if s, ok := k.status(); !ok || s.pid != k.pid {
		return
	}
	remove(k.conf())
	if w == asked && !came {
		remove(k.profile())
	}
	remove(filepath.Join(k.public, "status"))
	if had := load(k.profile()); had != nil && had.start {
		k.say(status{id: had.id, block: had.block, start: true, peer: had.profile.public})
	}
}

const tunnelName = "vpnsync"

// conf is the file WireGuard's service reads; its name is the tunnel's.
func (k *keeper) conf() string { return filepath.Join(k.data, tunnelName+".conf") }

type where int

const (
	there  where = iota
	gone         // for certain: the folder it was installed in, or its program, is missing where it was, and all above that is there
	unsure       // its disk isn't there, or its person's folder, or something can't be looked at
)

// look says whether the app that installed this is still there. When it's gone the service removes itself, so that has to be
// certain. A person's own folder may come only when they sign in (from another computer, or out of a file of its own): the
// service starts before that, and then more is missing than the app. Links are followed from here, on this computer's disks
// only, and never by Windows, which one could lead to another computer.
func look(app string) where {
	if app == "" {
		return there // (`install` wasn't told of one: there is nothing to look at)
	}
	return lookAt(app, 0)
}

func lookAt(app string, links int) where {
	vol := filepath.VolumeName(app)
	if strings.HasPrefix(vol, `\\`) || !filepath.IsAbs(app) || filepath.Clean(app) != app || links > 8 {
		return unsure
	}
	at := vol + string(filepath.Separator)
	if _, err := os.Lstat(at); err != nil {
		return unsure
	}
	parts := strings.Split(strings.TrimPrefix(app, at), string(filepath.Separator))
	for n, part := range parts {
		at = filepath.Join(at, part)
		i, err := os.Lstat(at)
		if errors.Is(err, fs.ErrNotExist) && n >= len(parts)-2 {
			return gone
		}
		if err != nil {
			return unsure
		}
		if i.Mode()&(fs.ModeSymlink|fs.ModeIrregular) != 0 {
			to, err := os.Readlink(at)
			if err != nil {
				return unsure
			}
			if !filepath.IsAbs(to) {
				to = filepath.Join(filepath.Dir(at), to)
			}
			return lookAt(filepath.Join(append([]string{to}, parts[n+1:]...)...), links+1)
		}
	}
	return there
}
