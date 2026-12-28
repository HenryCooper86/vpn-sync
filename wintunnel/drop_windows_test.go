package main

import (
	"bytes"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"golang.org/x/sys/windows"
)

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

func TestDrop(t *testing.T) {
	d := t.TempDir()
	at, other := filepath.Join(d, "request"), filepath.Join(d, "other")
	take := func(name, want, wrong string) {
		t.Helper()
		text, found, err := takeDrop(at, me(t))
		if wrong == "" && (err != nil || !found || text != want) || wrong != "" && (err == nil || !found || text != "" || !strings.Contains(err.Error(), wrong)) {
			t.Errorf("%s: %q %v %v, expected %q [%s]", name, text, found, err, want, wrong)
		}
		if _, err := os.Lstat(at); err == nil {
			t.Errorf("%s: it's still there", name)
		}
		os.RemoveAll(at)
	}
	put := func(path, text string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(text), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if _, found, err := takeDrop(at, me(t)); found || err != nil {
		t.Errorf("nothing there: %v %v", found, err)
	}
	put(at, "hello")
	take("a plain file", "hello", "")
	put(at, strings.Repeat("a", maxBytes+1024))
	take("as long as it may be", strings.Repeat("a", maxBytes+1024), "")
	put(at, strings.Repeat("a", maxBytes+1025))
	take("too long", "", "it's too long")
	put(at, "hello")
	os.Chmod(at, 0o400)
	take("not to be written", "hello", "")

	put(other, "secret")
	if err := os.Link(other, at); err != nil {
		t.Fatal(err)
	}
	take("a file with a second name", "", "it has another name too")
	if err := os.Symlink(other, at); err != nil {
		t.Fatal(err)
	}
	take("a link to a file", "", "it's a link")
	if b, _ := os.ReadFile(other); string(b) != "secret" {
		t.Error("what a link leads to was deleted with it")
	}
	// (a folder can't be opened like a file: refused with whatever Windows says, and it stays, which hurts nobody but its owner)
	os.Mkdir(at, 0o700)
	if text, found, err := takeDrop(at, me(t)); err == nil || !found || text != "" {
		t.Errorf("a folder: %q %v %v", text, found, err)
	}
	os.Remove(at)
	cmd(t, "mklink", "/J", at, d)
	if text, found, err := takeDrop(at, me(t)); err == nil || !found || text != "" {
		t.Errorf("a junction: %q %v %v", text, found, err)
	}
	os.Remove(at)

	// somebody still has it open to write: not read
	put(at, "hello")
	n, _ := windows.UTF16PtrFromString(at)
	f, err := windows.CreateFile(n, windows.GENERIC_READ|windows.GENERIC_WRITE, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	if text, _, err := takeDrop(at, me(t)); err != windows.ERROR_SHARING_VIOLATION || text != "" {
		t.Errorf("open by somebody, who lets others do anything with it: %q %v", text, err)
	}
	windows.CloseHandle(f)
	take("  closed again", "hello", "")

	// another person's
	put(at, "hello")
	guest, err := windows.StringToSid("S-1-5-32-546")
	if err != nil {
		t.Fatal(err)
	}
	privilege(t, "SeRestorePrivilege")
	if err := windows.SetNamedSecurityInfo(at, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION, guest, nil, nil, nil); err != nil {
		t.Fatal(err)
	}
	take("somebody else's", "", "it's somebody else's")
}

func privilege(t *testing.T, name string) {
	var luid windows.LUID
	n, _ := windows.UTF16PtrFromString(name)
	var token windows.Token
	if err := windows.LookupPrivilegeValue(nil, n, &luid); err != nil {
		t.Fatal(err)
	}
	if err := windows.OpenProcessToken(windows.CurrentProcess(), windows.TOKEN_ADJUST_PRIVILEGES|windows.TOKEN_QUERY, &token); err != nil {
		t.Fatal(err)
	}
	defer token.Close()
	p := windows.Tokenprivileges{PrivilegeCount: 1, Privileges: [1]windows.LUIDAndAttributes{{Luid: luid, Attributes: windows.SE_PRIVILEGE_ENABLED}}}
	if err := windows.AdjustTokenPrivileges(token, false, &p, 0, nil, nil); err != nil {
		t.Fatal(err)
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

// A folder others made first is not used: it goes, with what is in it, also when that is a link; what a link leads to stays.
func TestNewDrop(t *testing.T) {
	d := t.TempDir()
	drop, other := filepath.Join(d, "drop"), filepath.Join(d, "other")
	os.Mkdir(other, 0o700)
	os.WriteFile(filepath.Join(other, "mine"), []byte("x"), 0o600)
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
		if e, err := os.ReadDir(drop); err != nil || len(e) != 0 {
			t.Errorf("there is %v, %v", e, err)
		}
		if i, _ := os.Lstat(drop); !i.IsDir() {
			t.Error("it isn't a folder of its own")
		}
		sd, err := windows.GetNamedSecurityInfo(drop, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION)
		if err != nil {
			t.Fatal(err)
		}
		// (by way of Windows, which has short names for some accounts)
		want, err := windows.SecurityDescriptorFromString("O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x1200ab;;;" + me(t).String() + ")(A;OIIO;0x13019f;;;" + me(t).String() + ")")
		if err != nil {
			t.Fatal(err)
		}
		if got := strings.Replace(sd.String(), "D:PAI(", "D:P(", 1); got != want.String() {
			t.Errorf("who may what in it: %s, expected %s", got, want)
		}
		if err := os.RemoveAll(drop); err != nil {
			t.Fatal(err)
		}
	}
	if b, _ := os.ReadFile(filepath.Join(other, "mine")); string(b) != "x" {
		t.Error("what a link led to was deleted")
	}
}
