package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"

	"vpnsync/wintunnel/trial/tools"
)

// (this program is also what another person runs, in TestWall)
func TestMain(m *testing.M) {
	tools.Main()
	os.Exit(m.Run())
}

func me(t *testing.T) *windows.SID {
	u, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		t.Fatal(err)
	}
	return u.User.Sid
}

func cmd(t *testing.T, args ...string) {
	if out, err := exec.Command("cmd.exe", append([]string{"/c"}, args...)...).CombinedOutput(); err != nil {
		t.Fatalf("%v: %v %s", args, err, out)
	}
}

// open opens a folder for a test, as the service does
func open(t *testing.T, path string) windows.Handle {
	t.Helper()
	d, err := openFolder(path, 0)
	if err != nil {
		t.Fatalf("%s: %v", path, err)
	}
	t.Cleanup(func() { windows.CloseHandle(d) })
	return d
}

func lay(t *testing.T, path, text string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestDrop(t *testing.T) {
	d := t.TempDir()
	dir := open(t, d)
	at, other := filepath.Join(d, "request"), filepath.Join(d, "other")
	// (stays: what isn't as it should be isn't deleted)
	take := func(name, want, wrong string, stays bool) {
		t.Helper()
		text, found, err := takeDrop(dir, "request", me(t))
		if wrong == "" && (err != nil || !found || text != want) || wrong != "" && (err == nil || !found || text != "" || !strings.Contains(err.Error(), wrong)) {
			t.Errorf("%s: %q %v %v, expected %q [%s]", name, text, found, err, want, wrong)
		}
		if _, err := os.Lstat(at); (err == nil) != stays {
			t.Errorf("%s: it's still there: %v", name, err == nil)
		}
		os.RemoveAll(at)
	}
	if _, found, err := takeDrop(dir, "request", me(t)); found || err != nil {
		t.Errorf("nothing there: %v %v", found, err)
	}
	lay(t, at, "hello")
	take("a plain file", "hello", "", false)
	lay(t, at, strings.Repeat("a", maxBytes+1024))
	take("as long as it may be", strings.Repeat("a", maxBytes+1024), "", false)
	lay(t, at, strings.Repeat("a", maxBytes+1025))
	take("too long", "", "it's too long", false)
	lay(t, at, "hello")
	os.Chmod(at, 0o400)
	take("not to be written", "hello", "", false)

	lay(t, other, "secret")
	if err := os.Link(other, at); err != nil {
		t.Fatal(err)
	}
	take("a file with a second name", "", "it has another name too", true)
	if err := os.Symlink(other, at); err != nil {
		t.Fatal(err)
	}
	take("a link to a file", "", "it's a link", true)
	if b, _ := os.ReadFile(other); string(b) != "secret" {
		t.Error("what a link leads to was deleted with it")
	}
	// (a folder can't be opened like a file: refused with whatever Windows says)
	os.Mkdir(at, 0o700)
	take("a folder", "", " ", true)
	cmd(t, "mklink", "/J", at, d)
	if text, found, err := takeDrop(dir, "request", me(t)); err == nil || !found || text != "" {
		t.Errorf("a junction: %q %v %v", text, found, err)
	}
	os.Remove(at)

	// somebody still has it open to write: not read, and not waited for
	lay(t, at, "hello")
	f := held(t, at, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE)
	if text, _, err := takeDrop(dir, "request", me(t)); err != windows.ERROR_SHARING_VIOLATION || text != "" {
		t.Errorf("open by somebody, who lets others do anything with it: %q %v", text, err)
	}
	windows.CloseHandle(f)
	take("  closed again", "hello", "", false)

	// another person's
	lay(t, at, "hello")
	guest, err := windows.StringToSid("S-1-5-32-546")
	if err != nil {
		t.Fatal(err)
	}
	tools.Privilege(t, "SeRestorePrivilege")
	if err := windows.SetNamedSecurityInfo(at, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION, guest, nil, nil, nil); err != nil {
		t.Fatal(err)
	}
	take("somebody else's", "", "it's somebody else's", true)
}

// held is a file that is open.
func held(t *testing.T, path string, share uint32) windows.Handle {
	t.Helper()
	n, _ := windows.UTF16PtrFromString(path)
	f, err := windows.CreateFile(n, windows.GENERIC_READ|windows.GENERIC_WRITE, share, nil, windows.OPEN_EXISTING, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	return f
}

// The drop folder is a link, or one above it is: nothing is taken, swept or cleared where it leads to.
func TestDropLink(t *testing.T) {
	d := t.TempDir()
	real, link := filepath.Join(d, "real"), filepath.Join(d, "link")
	inside := filepath.Join(real, "drop")
	os.MkdirAll(inside, 0o700)
	for _, dir := range []string{real, inside} {
		for _, f := range []string{"request", "request.old"} {
			lay(t, filepath.Join(dir, f), "theirs")
			os.Chtimes(filepath.Join(dir, f), time.Now().Add(-time.Hour), time.Now().Add(-time.Hour))
		}
	}
	whole := func(name string) {
		t.Helper()
		for _, dir := range []string{real, inside} {
			for _, f := range []string{"request", "request.old"} {
				if b, _ := os.ReadFile(filepath.Join(dir, f)); string(b) != "theirs" {
					t.Errorf("%s: %s was touched in %s", name, f, dir)
					lay(t, filepath.Join(dir, f), "theirs")
					os.Chtimes(filepath.Join(dir, f), time.Now().Add(-time.Hour), time.Now().Add(-time.Hour))
				}
			}
		}
	}
	os.Mkdir(link, 0o700)
	if err := tools.MakeLink(link, real); err != nil {
		t.Fatal(err)
	}
	for name, drop := range map[string]string{"the folder itself": link, "one above it": filepath.Join(link, "drop")} {
		s := &service{p: paths{program: d, data: d, drop: drop}, k: &keeper{data: t.TempDir(), public: t.TempDir()}, owner: me(t)}
		if any, _ := s.drain(false); any || s.wrong == "" {
			t.Errorf("%s: something was taken (%s)", name, s.wrong)
		}
		whole(name + ", taken")
		if err := sweepDrop(drop, me(t)); err != windows.ERROR_REPARSE_POINT_ENCOUNTERED {
			t.Errorf("%s: swept: %v", name, err)
		}
		whole(name + ", swept")
	}
	if err := newDrop(filepath.Join(link, "drop"), me(t).String()); err != windows.ERROR_REPARSE_POINT_ENCOUNTERED {
		t.Errorf("made new below a link: %v", err)
	}
	whole("one above it, made new")
	if err := clearDrop(link); err != nil {
		t.Error(err)
	}
	whole("the folder itself, cleared")
	if _, err := os.Lstat(link); err == nil {
		t.Error("the link stays")
	}
	// (what isn't a link is swept: or none of this would say anything)
	if err := sweepDrop(real, me(t)); err != nil {
		t.Error(err)
	}
	if _, err := os.Lstat(filepath.Join(real, "request.old")); err == nil {
		t.Error("an old half of a request isn't swept")
	}
}

// A request that somebody holds open: nobody waits for it, and the next is taken when that one is let go.
func TestStuck(t *testing.T) {
	d := t.TempDir()
	s := &service{p: paths{drop: d}, k: &keeper{data: t.TempDir(), public: t.TempDir()}, owner: me(t)}
	at := filepath.Join(d, "request")
	lay(t, at, request{id: id1, do: "disconnect"}.text())
	f := held(t, at, 0)
	began := time.Now()
	any, stuck := s.settle(false)
	if took := time.Since(began); any || !stuck || took > 1500*time.Millisecond {
		t.Errorf("held open: taken %v, stuck %v, after %v", any, stuck, took)
	}
	windows.CloseHandle(f)
	if any, stuck = s.settle(false); !any || stuck {
		t.Errorf("let go: taken %v, stuck %v", any, stuck)
	}
	if r, ok := s.k.result(); !ok || r.id != id1 || r.code != 0 {
		t.Errorf("answered: %+v", r)
	}
}

// A request on its way holds a key: it's gone with whoever writes it, and only there for good once it's handed over.
func TestHalf(t *testing.T) {
	d := t.TempDir()
	a := &app{p: paths{drop: d}, id: id1}
	names := func() string {
		l := []string{}
		e, _ := os.ReadDir(d)
		for _, f := range e {
			l = append(l, f.Name())
		}
		return strings.Join(l, " ")
	}
	r := request{id: id1, do: "connect", profile: good}
	h, err := a.half(r)
	if err != nil {
		t.Fatal(err)
	}
	if names() != "request."+id1 {
		t.Errorf("there is %q", names())
	}
	windows.CloseHandle(h) // (as Windows does with a process that is ended by force)
	if names() != "" {
		t.Errorf("a half of a request stays: %q", names())
	}
	lay(t, filepath.Join(d, "request"), "an older one")
	if err = a.ask(r); err != nil {
		t.Fatal(err)
	}
	if b, _ := os.ReadFile(filepath.Join(d, "request")); names() != "request" || string(b) != r.text() {
		t.Errorf("handed over: %q, %q", names(), b)
	}
	(&app{p: a.p, id: id2}).takeBack()
	if names() != "request" {
		t.Error("another command's was taken back")
	}
	a.takeBack()
	if names() != "" {
		t.Error("it isn't taken back")
	}
}

// The program copies itself as an administrator, out of a folder its user can write to. This test's own program is moved aside
// while it runs, and another put in its place: that one isn't taken for it.
func TestOwnImage(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	real, err := ownImage()
	if err != nil {
		t.Fatalf("the running program isn't known: %v", err)
	}
	b, err := os.ReadFile(exe)
	if err != nil || !bytes.Equal(b, real) || len(b) == 0 {
		t.Fatalf("it reads as another: %v", err)
	}
	away := exe + ".away"
	if err := os.Rename(exe, away); err != nil {
		t.Fatal(err)
	}
	defer func() { os.Remove(exe); os.Rename(away, exe) }()
	for name, other := range map[string][]byte{"another program": []byte("MZ, somebody else's"), "the same bytes in another file": b} {
		if err := os.WriteFile(exe, other, 0o700); err != nil {
			t.Fatal(err)
		}
		if got, err := ownImage(); err == nil || got != nil || !strings.Contains(err.Error(), "it isn't the program that is running") {
			t.Errorf("%s in its place: taken (%v)", name, err)
		}
	}
	if _, err := readShut(away, windows.FILE_EXECUTE|windows.SYNCHRONIZE, isRunning); err != nil {
		t.Errorf("where it was moved to it isn't known: %v", err)
	}
}

func TestPeople(t *testing.T) {
	for _, s := range []string{"S-1-1-0", "S-1-5-32-545", "S-1-5-32-544", "S-1-5-11", "S-1-5-18", "Everyone", "x", "S-1-5-21-1-2-3-4"} {
		if who, err := person(s); err == nil || codeOf(err) != codeUsage {
			t.Errorf("%s is taken for a person: %v %v", s, who, err)
		}
	}
	if who, err := person(""); err != nil || !who.Equals(me(t)) {
		t.Errorf("who runs this: %v %v", who, err)
	}
	for p, want := range map[string]bool{
		`C:\Users\a b\AppData\Local\VPN Sync\VPN Sync.exe`: true, `\\server\share\a.exe`: false, `\\?\C:\a.exe`: false, `C:a.exe`: false, `C:\a\..\b.exe`: false,
		`a.exe`: false, ``: false, `C:\`: false, "C:\\a\nsid=x": false, `/a/b`: false, `1:\a.exe`: false,
	} {
		if localPath(p) != want {
			t.Errorf("%q: not %v", p, want)
		}
	}
}

// One that is there goes, with what is in it, also when that is a link; what a link leads to stays. And who may put files in the
// new one can't make it a link: it's never empty for them.
func TestNewDrop(t *testing.T) {
	d := t.TempDir()
	drop, other := filepath.Join(d, "drop"), filepath.Join(d, "other")
	os.Mkdir(other, 0o700)
	os.WriteFile(filepath.Join(other, "mine"), []byte("x"), 0o600)
	who := func(path string) string {
		t.Helper()
		sd, err := windows.GetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
		if err != nil {
			t.Fatal(err)
		}
		return strings.Replace(sd.String(), "D:PAI(", "D:P(", 1)
	}
	for _, before := range []func(){
		func() {},
		func() {
			os.Mkdir(drop, 0o777)
			os.WriteFile(filepath.Join(drop, "request"), []byte("x"), 0o666)
			cmd(t, "mklink", "/J", filepath.Join(drop, "j"), other)
		},
		func() { cmd(t, "mklink", "/J", drop, other) },
	} {
		before()
		if err := newDrop(drop, me(t).String()); err != nil {
			t.Fatal(err)
		}
		if e, err := os.ReadDir(drop); err != nil || len(e) != 1 || e[0].Name() != keepName {
			t.Errorf("there is %v, %v", e, err)
		}
		if i, _ := os.Lstat(drop); !i.IsDir() {
			t.Error("it isn't a folder of its own")
		}
		// (by way of Windows, which has short names for some accounts)
		want, err := windows.SecurityDescriptorFromString("O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x1200ab;;;" + me(t).String() + ")(A;OIIO;0x13019f;;;" + me(t).String() + ")")
		if err != nil {
			t.Fatal(err)
		}
		if got := who(drop); got != want.String() {
			t.Errorf("who may what in it: %s, expected %s", got, want)
		}
		if got := who(filepath.Join(drop, keepName)); got != "O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)" {
			t.Errorf("who may what with what keeps it a folder: %s", got)
		}
		if err := tools.MakeLink(drop, other); err != windows.ERROR_DIR_NOT_EMPTY {
			t.Errorf("made a link: %v", err)
		}
		if err := clearDrop(drop); err != nil {
			t.Fatal(err)
		}
		if _, err := os.Lstat(drop); err == nil {
			t.Error("it's still there")
		}
	}
	if b, _ := os.ReadFile(filepath.Join(other, "mine")); string(b) != "x" {
		t.Error("what a link led to was deleted")
	}
	// somebody has a file in it open: it can't go, says so, and is nobody's but the administrators' from then on
	if err := newDrop(drop, me(t).String()); err != nil {
		t.Fatal(err)
	}
	lay(t, filepath.Join(drop, "request"), "x")
	f := held(t, filepath.Join(drop, "request"), 0)
	if err := clearDrop(drop); err == nil {
		t.Error("cleared, though somebody has a file in it open")
	}
	windows.CloseHandle(f)
	if got := who(drop); got != "O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)" {
		t.Errorf("who may what in what stays: %s", got)
	}
	if err := clearDrop(drop); err != nil {
		t.Error(err)
	}
}

// What is in use when all is removed goes at the computer's next start, but never by a path that is used again: a program that is
// installed there before that start would go instead.
func TestClear(t *testing.T) {
	d := t.TempDir()
	p := paths{program: filepath.Join(d, "program"), data: filepath.Join(d, "program", "Data"), drop: filepath.Join(d, "program", dropName)}
	os.MkdirAll(p.data, 0o700)
	lay(t, p.owner(), "x")
	lay(t, p.dll(), "x")
	if err := newDrop(p.drop, me(t).String()); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(os.Getenv("SystemRoot"), "System32", "ping.exe"))
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(p.exe(), b, 0o700); err != nil {
		t.Fatal(err)
	}
	run := exec.Command(p.exe(), "-n", "60", "127.0.0.1")
	if err = run.Start(); err != nil {
		t.Fatal(err)
	}
	defer run.Wait()
	defer run.Process.Kill()
	later, err := clear(p)
	if err != nil || !later {
		t.Errorf("with its program running: later %v, %v", later, err)
	}
	if _, err := os.Lstat(p.program); err == nil {
		t.Error("its folder is still there")
	}
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, `SYSTEM\CurrentControlSet\Control\Session Manager`, registry.QUERY_VALUE)
	if err != nil {
		t.Fatal(err)
	}
	defer k.Close()
	n, _, err := k.GetValue("PendingFileRenameOperations", nil)
	if err != nil {
		t.Fatal(err)
	}
	raw := make([]byte, n)
	k.GetValue("PendingFileRenameOperations", raw)
	all := strings.ToLower(strings.ReplaceAll(string(raw), "\x00", "")) // (UTF-16, of plain letters)
	own := strings.ToLower(filepath.Base(d))
	if !strings.Contains(all, own+`\program.old-`) {
		t.Error("nothing is to be deleted at the next start")
	}
	if strings.Contains(all, own+`\program\`) || strings.Contains(all, own+`\program\??`) {
		t.Error("something is to be deleted where it's installed")
	}
}

// The driver is loaded only when it's the one: this is another of Windows' own libraries, which would load.
func TestLoadDriver(t *testing.T) {
	d := t.TempDir()
	p := paths{program: d}
	b, err := os.ReadFile(filepath.Join(os.Getenv("SystemRoot"), "System32", "version.dll"))
	if err != nil {
		t.Fatal(err)
	}
	lay(t, p.dll(), string(b))
	if err := loadDLL(p); err == nil || !strings.Contains(err.Error(), "it isn't the one WireGuard signed") {
		t.Errorf("another library is loaded: %v", err)
		freeDLL()
	}
	n, _ := windows.UTF16PtrFromString(dllName)
	var h windows.Handle
	if windows.GetModuleHandleEx(windows.GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, n, &h) == nil {
		t.Error("it's there")
	}
}
