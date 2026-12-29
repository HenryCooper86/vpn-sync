//go:build trial

// What the service has to hold out against, each by itself: installed, tried, removed. needed.sh takes each defence out of the
// program and looks that the test here notices.
package trial

import (
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"

	"vpnsync/wintunnel/trial/tools"
)

const (
	serviceKey = `SYSTEM\CurrentControlSet\Services\` + service
	toolsAt    = `C:\trial-tools`
	outsideAt  = `C:\trial-outside`
)

// bench is a person, a server, and the program that is tried.
type bench struct {
	a          *person
	mine, tool string
	profile    func(ways string) string
	secret     string // the profile's key
}

func newBench(t *testing.T) *bench {
	t.Helper()
	folder := os.Getenv("TRIAL_FOLDER")
	b := &bench{mine: filepath.Join(folder, "vpn-sync-tunnel.exe"), a: newPerson(t, "vpnsync-a"), tool: tools.Tool(t, toolsAt)}
	if _, err := os.Stat(b.mine); err != nil {
		t.Fatal("TRIAL_FOLDER: ", err)
	}
	findCard(t)
	client, _ := ecdh.X25519().GenerateKey(rand.Reader)
	server, _ := ecdh.X25519().GenerateKey(rand.Reader)
	shared := make([]byte, 32)
	rand.Read(shared)
	free, err := net.ListenPacket("udp", ":0")
	if err != nil {
		t.Fatal(err)
	}
	port := free.LocalAddr().(*net.UDPAddr).Port
	free.Close()
	var said words
	peer := startServer(t, hexKey(server.Bytes())+","+hexKey(client.PublicKey().Bytes())+","+hexKey(shared)+","+fmt.Sprint(port), &said)
	t.Cleanup(func() { peer.Process.Kill() })
	b64 := base64.StdEncoding.EncodeToString
	b.secret = b64(client.Bytes())
	b.profile = func(ways string) string {
		return fmt.Sprintf("[Interface]\nAddress = 10.66.0.2/24\nDNS = 10.66.0.1\nPrivateKey = %s\n\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s\nEndpoint = %v:%d\n",
			b.secret, b64(server.PublicKey().Bytes()), b64(shared), ways, card.addr, port)
	}
	t.Cleanup(func() {
		if t.Failed() {
			t.Log(admin(exe, "log"))
			t.Log(admin("sc.exe", "queryex", service))
			t.Log(admin("powershell", "-NoProfile", "-Command", `Get-Content C:\Windows\INF\setupapi.dev.log -Tail 60`))
			t.Log(admin("cmd.exe", "/c", `dir /s /a "`+program+`"`))
		}
		at := time.Now()
		out, code := admin(b.mine, "remove")
		t.Logf("     removed: %d %s, %.1f s", code, out, time.Since(at).Seconds())
	})
	return b
}

func outcome(out string, code int) string { return fmt.Sprintf("%d,%s", code, out) }

func last(out string, code int) string {
	l := strings.Split(out, "\n")
	return fmt.Sprintf("%d,%s", code, l[len(l)-1])
}

func (b *bench) install(t *testing.T, app string) bool {
	t.Helper()
	args := []string{b.mine, "install", "--user", b.a.SID}
	if app != "" {
		args = append(args, "--app", app)
	}
	return is(t, "install", outcome(admin(args...)), "0,INSTALLED")
}

func (b *bench) connect(t *testing.T, ways string, flags ...string) string {
	t.Helper()
	return outcome(b.a.as(t, b.profile(ways), append([]string{exe, "connect"}, flags...)...))
}

// until waits for a state, ten seconds at most, and says the last there was.
func (b *bench) until(t *testing.T, state string) string {
	t.Helper()
	s := ""
	for end := time.Now().Add(10 * time.Second); time.Now().Before(end); time.Sleep(100 * time.Millisecond) {
		if s = b.a.status(t)["state"]; s == state {
			break
		}
	}
	return s
}

func (b *bench) stop(t *testing.T) {
	t.Helper()
	admin("sc.exe", "stop", service)
	b.until(t, "off")
}

// boot starts the service as the computer does: what Windows forgets when it goes down is forgotten.
func boot() {
	admin("reg.exe", "delete", `HKLM\`+serviceKey+`\Started`, "/f")
	admin("reg.exe", "delete", `HKLM\`+serviceKey+`\Up`, "/f")
	admin("sc.exe", "start", service)
}

// down disconnects, which takes a moment.
func (b *bench) down(t *testing.T) {
	t.Helper()
	at := time.Now()
	got := outcome(b.a.as(t, "", exe, "disconnect"))
	is(t, fmt.Sprintf("  disconnect (%.1f s)", time.Since(at).Seconds()), fmt.Sprint(got, " ", time.Since(at) < 15*time.Second), "0,DOWN true")
}

// atNextStart does what Windows does when the computer starts, before anything else runs: what is registered to be deleted then
// is. Only this program's; what there was to delete, whether or not it was still there.
func atNextStart(t *testing.T) (registered []string) {
	t.Helper()
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, `SYSTEM\CurrentControlSet\Control\Session Manager`, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil {
		t.Fatal(err)
	}
	defer k.Close()
	// (pairs, "" for: deleted; Go's own reader stops at the first "")
	n, _, err := k.GetValue("PendingFileRenameOperations", nil)
	if err != nil {
		return nil
	}
	b := make([]byte, n)
	if _, _, err = k.GetValue("PendingFileRenameOperations", b); err != nil {
		t.Fatal(err)
	}
	u := make([]uint16, 0, n/2)
	for i := 0; i+1 < len(b); i += 2 {
		u = append(u, uint16(b[i])|uint16(b[i+1])<<8)
	}
	var l []string
	for at := 0; at < len(u); {
		end := at
		for end < len(u) && u[end] != 0 {
			end++
		}
		l = append(l, windows.UTF16ToString(u[at:end]))
		at = end + 1
	}
	for i := 0; i+1 < len(l); i += 2 {
		// (newer Windows write "*1" before it)
		if _, p, _ := strings.Cut(l[i], `\??\`); l[i+1] == "" && strings.Contains(p, "VPN Sync Tunnel") {
			os.Remove(p)
			registered = append(registered, p)
		}
	}
	return registered
}

// ---- anybody could have been there first

func TestSquat(t *testing.T) {
	b, other := newBench(t), newPerson(t, "vpnsync-b")
	const before = `C:\ProgramData\VPN Sync Tunnel`
	is(t, "somebody else makes a folder of that name where they can", last(other.as(t, "", "cmd.exe", "/c", `mkdir "`+before+`" && echo done`)), "0,done")
	defer os.RemoveAll(before)
	letGo := other.Hold(t, b.tool, before+`\x`)
	defer letGo()
	out, code := other.as(t, "", "cmd.exe", "/c", `mkdir "`+program+`"`)
	see(t, is(t, "  where it's installed they can't", code != 0 && strings.Contains(out, "denied"), true), out)
	if b.install(t, "") {
		is(t, "  and the person it's for connects", b.connect(t, "10.66.0.0/24"), "0,UP")
	}
}

// ---- the drop folder, and one above it, made a link to somewhere else

// lay puts two files that a service which follows a link would take and delete, as the person's own.
func (b *bench) lay(t *testing.T, folder string) {
	t.Helper()
	src := filepath.Join(toolsAt, "src")
	os.WriteFile(src, []byte("theirs"), 0o644)
	os.Chtimes(src, time.Now().Add(-time.Hour), time.Now().Add(-time.Hour))
	is(t, "  files laid out in "+folder, last(b.a.as(t, "", "cmd.exe", "/c", `copy /b /y "`+src+`" "`+folder+`\request" >nul && copy /b /y "`+src+`" "`+folder+`\request.old" >nul && echo done`)), "0,done")
}

func untouched(folder string) string {
	var l []string
	for _, f := range []string{"request", "request.old"} {
		x, _ := os.ReadFile(filepath.Join(folder, f))
		l = append(l, string(x))
	}
	return strings.Join(l, " ")
}

func TestFolder(t *testing.T) {
	b := newBench(t)
	if !b.install(t, "") {
		return
	}
	is(t, "all of it that the person may delete, deleted: something stays", last(b.a.as(t, "", "cmd.exe", "/c", `del /f /q "`+drop+`\*" 2>nul & dir /b /a "`+drop+`"`)), "0,keep")
	os.Mkdir(outsideAt, 0o755)
	defer os.RemoveAll(outsideAt)
	admin("icacls", outsideAt, "/grant", "*"+b.a.SID+":(OI)(CI)M")
	is(t, "so the person can't make the folder a link", last(b.a.as(t, "", b.tool, "tools", "link", drop, outsideAt)), "1,The directory is not empty.")

	// (as if it could be done after all: by an administrator, with what keeps it a folder taken away)
	os.Remove(drop + `\keep`)
	if err := tools.MakeLink(drop, outsideAt); err != nil && !is(t, "the folder is made a link", err, nil) {
		return
	}
	b.lay(t, outsideAt)
	start := func() {
		admin("sc.exe", "start", service)
		time.Sleep(3 * time.Second)
	}
	start()
	is(t, "the service started, with the drop folder a link: nothing outside is touched", untouched(outsideAt), "theirs theirs")
	log, _ := admin(exe, "log")
	see(t, is(t, "  and it says so", strings.Contains(log, "What is in the drop folder isn't taken"), true), log)
	at := time.Now()
	out, code := b.a.as(t, b.profile("10.66.0.0/24"), exe, "connect")
	see(t, is(t, "  connect puts nothing there, and says so at once", fmt.Sprint(code, " ", untouched(outsideAt), " ", time.Since(at) < 5*time.Second), "14 theirs theirs true"), out)
	b.install(t, "")
	i, err := os.Lstat(drop)
	is(t, "  installed again: a folder of its own, and nothing outside is touched", fmt.Sprint(err, " ", err == nil && i.Mode().Type() == os.ModeDir, " ", untouched(outsideAt)), "<nil> true theirs theirs")
	is(t, "  and the person connects", b.connect(t, "10.66.0.0/24"), "0,UP")
	b.down(t)

	// one above it
	const moved = `C:\trial-moved`
	b.until(t, "off")
	time.Sleep(time.Second)
	if err := os.Rename(program, moved); err != nil {
		t.Fatal(err)
	}
	back := func() { os.Remove(program); os.Rename(moved, program) }
	defer back()
	os.Mkdir(program, 0o755)
	if err := tools.MakeLink(program, moved); err != nil {
		t.Fatal(err)
	}
	real := moved + `\Requests`
	b.lay(t, real)
	start()
	is(t, "the service started, with the folder above it a link: nothing is touched", untouched(real), "theirs theirs")
	out, code = admin(b.mine, "install", "--user", b.a.SID)
	see(t, is(t, "  install doesn't go through it", fmt.Sprint(code, " ", untouched(real)), "14 theirs theirs"), out)
	out, code = admin(b.mine, "remove")
	_, err = os.Stat(moved + `\vpn-sync-tunnel.exe`)
	see(t, is(t, "  remove neither", fmt.Sprint(code, " ", untouched(real), " ", err), "14 theirs theirs <nil>"), out)
	back()
}

// ---- installed again before the computer starts

func TestRestart(t *testing.T) {
	b := newBench(t)
	app := toolsAt + `\VPN Sync\VPN Sync.exe`
	os.Mkdir(filepath.Dir(app), 0o755)
	os.WriteFile(app, nil, 0o644)
	if !b.install(t, app) {
		return
	}
	os.RemoveAll(filepath.Dir(app))
	admin("sc.exe", "start", service)
	is(t, "the app was deleted: so is the service", deleted(), true)
	_, err := os.Stat(program)
	is(t, "  and its folder, at once", os.IsNotExist(err), true)
	b.install(t, "")
	is(t, "installed again before the computer starts, and connected", b.connect(t, "10.66.0.0/24", "--start"), "0,UP")
	b.stop(t)
	gone := atNextStart(t)
	t.Log("to be deleted at the computer's start: ", gone)
	is(t, "  something was to go then, and nothing where it's installed", fmt.Sprint(len(gone) > 0, " ", strings.Contains(strings.Join(gone, "\n"), program+`\`)), "true false")
	boot()
	is(t, "  the computer starts: it's there and connects", b.until(t, "on"), "on")
	b.down(t)
}

func deleted() bool {
	for range 80 {
		if out, _ := admin("sc.exe", "query", service); strings.Contains(out, "1060") {
			return true
		}
		time.Sleep(250 * time.Millisecond)
	}
	return false
}

// ---- the app was deleted while it was to connect at every start

func TestAppGone(t *testing.T) {
	b := newBench(t)
	home := `C:\trial-home`
	app := home + `\VPN Sync\VPN Sync.exe`
	os.MkdirAll(filepath.Dir(app), 0o755)
	defer os.RemoveAll(home)
	os.WriteFile(app, nil, 0o644)
	if !b.install(t, app) {
		return
	}
	blocked(t, "with the app there", func() {
		is(t, "connect --block --start", b.connect(t, "0.0.0.0/0", "--block", "--start"), "0,UP")
		b.stop(t)
		boot()
		is(t, "the computer starts, with the app there: it connects", b.until(t, "on"), "on")
		b.stop(t)
	})
	blocked(t, "with the folder above the app's gone", func() {
		os.RemoveAll(home)
		boot()
		time.Sleep(3 * time.Second)
		is(t, "the person's folder isn't there: it doesn't connect, and stays, for when it is", b.a.says(t, "installed", "state", "block", "start")+fmt.Sprintf(" %v %s", adapter(), out()), "installed=yes state=off block=no start=yes false out")
	})
	blocked(t, "with the app gone", func() {
		os.Mkdir(home, 0o755)
		boot()
		time.Sleep(2 * time.Second)
		is(t, "that is there and the app isn't: it doesn't connect", fmt.Sprintf("%v %s", adapter(), out()), "false out")
		is(t, "  and removes itself", deleted(), true)
	})
	_, err := os.Stat(program)
	is(t, "  with its folder, the rules and the driver", fmt.Sprint(os.IsNotExist(err), " ", rules(), " ", driverThere()), "true WireGuard's false, ours false among Windows' drivers false, running false")
}

// ---- a request that is held open

func TestStuck(t *testing.T) {
	b := newBench(t)
	if !b.install(t, "") {
		return
	}
	is(t, "connect --start", b.connect(t, "10.66.0.0/24", "--start"), "0,UP")
	b.stop(t)
	letGo := b.a.Hold(t, b.tool, drop+`\request`)
	at := time.Now()
	boot()
	on := b.until(t, "on")
	is(t, fmt.Sprintf("the computer starts while a request is held open: it connects (%.1f s)", time.Since(at).Seconds()), on, "on")
	letGo()
	os.Remove(drop + `\request`)
	t.Log("  let go: it listens again")
	b.down(t)
}

// ---- a service that hangs

var suspend, resume = windows.NewLazySystemDLL("ntdll.dll").NewProc("NtSuspendProcess"), windows.NewLazySystemDLL("ntdll.dll").NewProc("NtResumeProcess")

func TestInTime(t *testing.T) {
	b := newBench(t)
	if !b.install(t, "") {
		return
	}
	// (without the VPN's name server: to that one every name is its own server, and this tunnel stays up for two minutes and a
	// half. Whatever on this computer asked for one of GitHub's names in that time got that answer: twice the job was cancelled
	// in the middle of this test, and nowhere else)
	with := b.profile
	b.profile = func(ways string) string { return strings.Replace(with(ways), "DNS = 10.66.0.1\n", "", 1) }
	if !is(t, "connect", b.connect(t, "10.66.0.0/24"), "0,UP") {
		return
	}
	names, _ := net.LookupHost("github.com")
	is(t, "  the computer's names stay its own to ask for: "+strings.Join(names, " "), len(names) > 0 && !strings.Contains(strings.Join(names, " "), "10.66.0."), true)
	tools.Privilege(t, "SeDebugPrivilege")
	h, err := windows.OpenProcess(windows.PROCESS_SUSPEND_RESUME, false, uint32(number(pid())))
	if err != nil {
		t.Fatal(err)
	}
	defer windows.CloseHandle(h)
	suspend.Call(uintptr(h))
	defer resume.Call(uintptr(h))
	second := make(chan string)
	go func() {
		time.Sleep(3 * time.Second)
		at := time.Now()
		got := b.connect(t, "10.66.0.0/24")
		second <- fmt.Sprint(got, " ", time.Since(at) < 77*time.Second)
	}()
	at := time.Now()
	got := b.connect(t, "10.66.0.0/24")
	took := time.Since(at)
	is(t, fmt.Sprintf("the service hangs: connect says so in time (%.1f s)", took.Seconds()), fmt.Sprint(got, " ", took < 77*time.Second), "14,vpn-sync-tunnel: the tunnel didn't come up in time true")
	is(t, "  and another at the same time", <-second, "15,vpn-sync-tunnel: another change is still going on true")
	left, _ := filepath.Glob(drop + `\*`)
	for _, f := range left {
		x, _ := os.ReadFile(f)
		is(t, "  no key is left in "+f, strings.Contains(string(x), b.secret), false)
	}
	at = time.Now()
	got = outcome(b.a.as(t, "", exe, "disconnect"))
	took = time.Since(at)
	is(t, fmt.Sprintf("  disconnect says so in time too: %s (%.1f s)", got, took.Seconds()), !strings.HasPrefix(got, "0,") && took < 77*time.Second, true)
	resume.Call(uintptr(h))
	t.Log("it goes on")
	b.down(t)
}

// ---- another driver in the place of WireGuard's

func TestOtherDriver(t *testing.T) {
	b := newBench(t)
	if !b.install(t, "") {
		return
	}
	dll := program + `\wireguard.dll`
	x, err := os.ReadFile(dll)
	if err != nil {
		t.Fatal(err)
	}
	x[len(x)/2] ^= 1
	if err = os.WriteFile(dll, x, 0o644); err != nil {
		t.Fatal(err)
	}
	is(t, "the driver was changed after it was installed: it isn't loaded", b.connect(t, "10.66.0.0/24"), "14,vpn-sync-tunnel: the tunnel didn't come up (wireguard.dll: it isn't the one WireGuard signed)")
	is(t, "  and nothing is up", fmt.Sprintf("%v %s", adapter(), driverThere()), "false among Windows' drivers false, running false")
	b.install(t, "")
	is(t, "  installed again: it connects", b.connect(t, "10.66.0.0/24"), "0,UP")
	b.down(t)
}
