// Package tools is what the tests on Windows need to be somebody else: a person without administrator's rights, made for the
// test, and the few things such a person does that no program of Windows' does for them. The tests' own programs do those, when
// they are started with "tools" (Main).
package tools

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Main does one of them, and ends, when this program was started for that: the last line says "done", or why not.
func Main() {
	a := os.Args[1:]
	if len(a) < 3 || a[0] != "tools" {
		return
	}
	var err error
	switch a[1] {
	case "link": // a folder made a link to another
		err = MakeLink(a[2], a[3])
	case "hold": // a file nobody else can open, until this is ended
		var h windows.Handle
		if h, err = hold(a[2]); err == nil {
			os.WriteFile(a[3], []byte("held"), 0o666)
			time.Sleep(5 * time.Minute)
			windows.CloseHandle(h)
		}
	case "out": // to an address outside, by this program
		var c net.Conn
		if c, err = net.DialTimeout("tcp4", a[2], 2*time.Second); err == nil {
			c.Close()
		}
	default:
		err = fmt.Errorf("no %s", a[1])
	}
	if err != nil {
		fmt.Println(err)
		os.Exit(1)
	}
	fmt.Println("done")
	os.Exit(0)
}

func hold(path string) (windows.Handle, error) {
	n, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return 0, err
	}
	return windows.CreateFile(n, windows.GENERIC_READ|windows.GENERIC_WRITE, 0, nil, windows.OPEN_ALWAYS, windows.FILE_ATTRIBUTE_NORMAL, 0)
}

// MakeLink makes a folder that is there a link to another, with no more rights to it than to put a file in it.
func MakeLink(folder, to string) error {
	n, err := windows.UTF16PtrFromString(folder)
	if err != nil {
		return err
	}
	h, err := windows.CreateFile(n, windows.FILE_WRITE_DATA|windows.SYNCHRONIZE, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS|windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return fmt.Errorf("the folder can't be opened: %w", err)
	}
	defer windows.CloseHandle(h)
	real, _ := windows.UTF16FromString(`\??\` + to)
	shown, _ := windows.UTF16FromString(to)
	names := append(real, shown...)
	var b struct {
		tag                                      uint32
		length, reserved                         uint16
		realAt, realLength, shownAt, shownLength uint16
		names                                    [512]uint16
	}
	b.tag, b.length = windows.IO_REPARSE_TAG_MOUNT_POINT, uint16(8+2*len(names))
	b.realLength, b.shownAt, b.shownLength = uint16(2*len(real)-2), uint16(2*len(real)), uint16(2*len(shown)-2)
	copy(b.names[:], names)
	var got uint32
	return windows.DeviceIoControl(h, windows.FSCTL_SET_REPARSE_POINT, (*byte)(unsafe.Pointer(&b)), 8+uint32(b.length), nil, 0, &got, nil)
}

// Privilege switches on one that administrators have.
func Privilege(t testing.TB, name string) {
	t.Helper()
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

// Admin runs a program as who runs the test: what it said, and its exit code.
func Admin(args ...string) (string, int) {
	c := exec.Command(args[0], args[1:]...)
	c.SysProcAttr = &syscall.SysProcAttr{CmdLine: line(args)}
	b, err := c.CombinedOutput()
	if err != nil && c.ProcessState == nil {
		return err.Error(), -1
	}
	return said(b), c.ProcessState.ExitCode()
}

func said(b []byte) string { return strings.TrimSpace(strings.ReplaceAll(string(b), "\r", "")) }

// line: cmd.exe takes everything after /c as it is, between one pair of quotes; others as Go says it
func line(args []string) string {
	if args[0] == "cmd.exe" {
		return `cmd.exe /d /s /c "` + args[2] + `"`
	}
	l := make([]string, len(args))
	for i, a := range args {
		l[i] = syscall.EscapeArg(a)
	}
	return strings.Join(l, " ")
}

type Person struct{ Name, Password, SID string }

func NewPerson(t testing.TB, name string) *Person {
	t.Helper()
	b := make([]byte, 12)
	rand.Read(b)
	p := &Person{Name: name, Password: "Aa1!" + hex.EncodeToString(b)[:10]}
	Admin("net", "user", name, "/delete")
	if out, code := Admin("net", "user", name, p.Password, "/add"); code != 0 {
		t.Fatalf("no account %s: %s", name, out)
	}
	t.Cleanup(func() { Admin("net", "user", name, "/delete") })
	sid, _, _, err := windows.LookupSID("", name)
	if err != nil {
		t.Fatal(err)
	}
	p.SID = sid.String()
	return p
}

var withLogon = windows.NewLazySystemDLL("advapi32.dll").NewProc("CreateProcessWithLogonW")

// Start starts a command as that person, signed in with name and password as `runas` does. What it says is in the file out.
func (p *Person) Start(t testing.TB, stdin string, args ...string) (process windows.Handle, out string) {
	t.Helper()
	d := t.TempDir()
	in, out := filepath.Join(d, "in"), filepath.Join(d, "out")
	os.WriteFile(in, []byte(stdin), 0o600)
	open := func(path string, access uint32, how uint32) windows.Handle {
		n, _ := windows.UTF16PtrFromString(path)
		sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), InheritHandle: 1}
		h, err := windows.CreateFile(n, access, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, sa, how, 0, 0)
		if err != nil {
			t.Fatal(err)
		}
		return h
	}
	hin, hout := open(in, windows.GENERIC_READ, windows.OPEN_EXISTING), open(out, windows.GENERIC_WRITE, windows.CREATE_ALWAYS)
	si := windows.StartupInfo{Flags: windows.STARTF_USESTDHANDLES | windows.STARTF_USESHOWWINDOW, StdInput: hin, StdOutput: hout, StdErr: hout}
	si.Cb = uint32(unsafe.Sizeof(si))
	var pi windows.ProcessInformation
	w := func(s string) uintptr { u, _ := windows.UTF16PtrFromString(s); return uintptr(unsafe.Pointer(u)) }
	r, _, err := withLogon.Call(w(p.Name), w("."), w(p.Password), 0, 0, w(line(args)), windows.CREATE_NO_WINDOW, 0, w(`C:\`), uintptr(unsafe.Pointer(&si)), uintptr(unsafe.Pointer(&pi)))
	windows.CloseHandle(hin)
	windows.CloseHandle(hout)
	if r == 0 {
		t.Fatalf("%s can't run %v: %v", p.Name, args, err)
	}
	windows.CloseHandle(pi.Thread)
	return pi.Process, out
}

// As runs one to its end, for 100 seconds at most.
func (p *Person) As(t testing.TB, stdin string, args ...string) (string, int) {
	t.Helper()
	h, out := p.Start(t, stdin, args...)
	defer windows.CloseHandle(h)
	if e, _ := windows.WaitForSingleObject(h, 100000); e != windows.WAIT_OBJECT_0 {
		End(h)
		t.Errorf("%v: doesn't end", args)
	}
	var code uint32
	windows.GetExitCodeProcess(h, &code)
	b, _ := os.ReadFile(out)
	return said(b), int(int32(code))
}

// Hold has that person keep a file open (tool: this test's program, where they can run it) until what it returns is called.
func (p *Person) Hold(t testing.TB, tool, file string) (letGo func()) {
	t.Helper()
	d, err := os.MkdirTemp(filepath.Dir(tool), "held")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(d)
	Admin("icacls", d, "/grant", "*"+p.SID+":(OI)(CI)M")
	sign := filepath.Join(d, "held")
	h, out := p.Start(t, "", tool, "tools", "hold", file, sign)
	for range 100 {
		if _, err := os.Stat(sign); err == nil {
			return func() { End(h); windows.CloseHandle(h) }
		}
		time.Sleep(50 * time.Millisecond)
	}
	End(h)
	b, _ := os.ReadFile(out)
	t.Fatalf("%s isn't held: %s", file, b)
	return nil
}

// End ends a process by force, and waits until it's gone.
func End(h windows.Handle) {
	windows.TerminateProcess(h, 99)
	windows.WaitForSingleObject(h, 10000)
}

// Tool copies this test's own program to a folder where everybody can run it.
func Tool(t testing.TB, folder string) string {
	t.Helper()
	os.MkdirAll(folder, 0o755)
	me, err := os.Open(os.Args[0])
	if err != nil {
		t.Fatal(err)
	}
	defer me.Close()
	to := filepath.Join(folder, "tool.exe")
	f, err := os.Create(to)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = io.Copy(f, me); err != nil {
		t.Fatal(err)
	}
	f.Close()
	t.Cleanup(func() { os.RemoveAll(folder) })
	return to
}
