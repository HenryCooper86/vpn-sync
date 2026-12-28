//go:build trial

// The whole of it, for real, on a Windows that may be thrown away (GitHub's; tests.yml's job "wintunnel"):
//
//	TRIAL_FOLDER=<vpn-sync-tunnel.exe and wireguard.dll> go test -tags trial -v -count 1 ./trial
//
// It installs the service for a person without administrator's rights, made for it, and connects as that person to a WireGuard
// server on this computer, which is another process of this test: a page and a name server that are only in the tunnel. Whether
// the block holds is asked by going past the tunnel on purpose, from the network card's own address; without the block that
// gets out, which is looked at first, or none of it would say anything. While it's blocked this computer can't reach GitHub:
// each such time is short, and ends by force when it isn't.
package trial

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const (
	service = "WireGuardTunnel$vpnsync"
	program = `C:\Program Files\VPN Sync Tunnel`
	drop    = `C:\ProgramData\VPN Sync Tunnel`
	exe     = program + `\vpn-sync-tunnel.exe`
	outside = "1.1.1.1"
)

// ---- the server: this program again, told by its environment

func TestMain(m *testing.M) {
	if keys := os.Getenv("TRIAL_SERVER"); keys != "" {
		serve(strings.Split(keys, ","))
		return
	}
	os.Exit(m.Run())
}

func serve(keys []string) { // its own key, the other's, the shared one, the port
	check := func(err error) {
		if err != nil {
			fmt.Println("server:", err)
			os.Exit(1)
		}
	}
	inside := netip.MustParseAddr("10.66.0.1")
	tn, stack, err := netstack.CreateNetTUN([]netip.Addr{inside, netip.MustParseAddr("198.51.100.7"), netip.MustParseAddr("fd66::1")}, nil, 1380)
	check(err)
	// (not the default way of receiving on Windows: that one stops for good after some errors, and a client that is ended by force
	// makes them)
	d := device.NewDevice(tn, conn.NewStdNetBind(), device.NewLogger(device.LogLevelVerbose, "server: "))
	check(d.IpcSet(fmt.Sprintf("private_key=%s\nlisten_port=%s\npublic_key=%s\npreshared_key=%s\nallowed_ip=10.66.0.2/32\nallowed_ip=fd66::2/128\n", keys[0], keys[3], keys[1], keys[2])))
	check(d.Up())
	names, err := stack.ListenUDP(&net.UDPAddr{Port: 53})
	check(err)
	go func() { // every name is the server, but "nowhere"
		b := make([]byte, 1500)
		for {
			n, who, err := names.ReadFrom(b)
			if err != nil {
				return
			}
			if n < 17 {
				continue
			}
			end := 12
			for end < n && b[end] != 0 {
				end += int(b[end]) + 1
			}
			if end+5 > n {
				continue
			}
			q := b[12 : end+5]
			four := binary.BigEndian.Uint16(b[end+1:]) == 1
			r := append([]byte{b[0], b[1], 0x85, 0x80, 0, 1, 0, 0, 0, 0, 0, 0}, q...)
			if bytes.Contains(q, []byte("nowhere")) {
				r[3] = 0x83
			} else if four {
				r[7] = 1
				r = append(r, 0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 1, 0, 4)
				r = append(r, inside.AsSlice()...)
			}
			names.WriteTo(r, who)
		}
	}()
	l, err := stack.ListenTCP(&net.TCPAddr{Port: 80})
	check(err)
	fmt.Println("ready")
	http.Serve(l, http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) { io.WriteString(w, "inside") }))
}

// ---- what it's asked with

func is(t *testing.T, name string, got, want any) bool {
	t.Helper()
	if fmt.Sprint(got) == fmt.Sprint(want) {
		t.Logf("ok   %s: %v", name, got)
		return true
	}
	t.Errorf("FAIL %s: expected [%v] got [%v]", name, want, got)
	return false
}

// see shows what was said, when it isn't as it should be
func see(t *testing.T, ok bool, what string) {
	t.Helper()
	if !ok {
		t.Log(what)
	}
}

func admin(args ...string) (string, int) {
	c := exec.Command(args[0], args[1:]...)
	c.SysProcAttr = &syscall.SysProcAttr{CmdLine: line(args)}
	return ran(c)
}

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

func ran(c *exec.Cmd) (string, int) {
	b, err := c.CombinedOutput()
	if err != nil && c.ProcessState == nil {
		return err.Error(), -1
	}
	return strings.TrimSpace(strings.ReplaceAll(string(b), "\r", "")), c.ProcessState.ExitCode()
}

type person struct{ name, password, sid string }

func newPerson(t *testing.T, name string) *person {
	b := make([]byte, 12)
	rand.Read(b)
	p := &person{name: name, password: "Aa1!" + hex.EncodeToString(b)[:10]}
	admin("net", "user", name, "/delete")
	if out, code := admin("net", "user", name, p.password, "/add"); code != 0 {
		t.Fatalf("no account %s: %s", name, out)
	}
	t.Cleanup(func() { admin("net", "user", name, "/delete") })
	sid, _, _, err := windows.LookupSID("", name)
	if err != nil {
		t.Fatal(err)
	}
	p.sid = sid.String()
	return p
}

var withLogon = windows.NewLazySystemDLL("advapi32.dll").NewProc("CreateProcessWithLogonW")

// as runs a command as that person, signed in with name and password as `runas` does.
func (p *person) as(t *testing.T, stdin string, args ...string) (string, int) {
	t.Helper()
	d := t.TempDir()
	in, out := filepath.Join(d, "in"), filepath.Join(d, "out")
	os.WriteFile(in, []byte(stdin), 0o600)
	open := func(path string, access uint32, how uint32) windows.Handle {
		n, _ := windows.UTF16PtrFromString(path)
		sa := &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), InheritHandle: 1}
		h, err := windows.CreateFile(n, access, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE, sa, how, 0, 0)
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
	r, _, err := withLogon.Call(w(p.name), w("."), w(p.password), 0, 0, w(line(args)), windows.CREATE_NO_WINDOW, 0, w(`C:\`), uintptr(unsafe.Pointer(&si)), uintptr(unsafe.Pointer(&pi)))
	windows.CloseHandle(hin)
	windows.CloseHandle(hout)
	if r == 0 {
		t.Fatalf("%s can't run %v: %v", p.name, args, err)
	}
	defer windows.CloseHandle(pi.Process)
	windows.CloseHandle(pi.Thread)
	if e, _ := windows.WaitForSingleObject(pi.Process, 100000); e != windows.WAIT_OBJECT_0 {
		windows.TerminateProcess(pi.Process, 99)
		t.Errorf("%v: doesn't end", args)
	}
	var code uint32
	windows.GetExitCodeProcess(pi.Process, &code)
	b, _ := os.ReadFile(out)
	return strings.TrimSpace(strings.ReplaceAll(string(b), "\r", "")), int(int32(code))
}

func (p *person) status(t *testing.T) map[string]string {
	t.Helper()
	out, code := p.as(t, "", exe, "status")
	m := map[string]string{"code": fmt.Sprint(code)}
	for _, l := range strings.Split(out, "\n") {
		k, v, _ := strings.Cut(l, "=")
		m[k] = v
	}
	return m
}

func (p *person) says(t *testing.T, keys ...string) string {
	t.Helper()
	m, l := p.status(t), []string{}
	for _, k := range keys {
		l = append(l, k+"="+m[k])
	}
	return strings.Join(l, " ")
}

// page: what a page says; nothing when it can't be reached
func page(url string) string { return pageIn(url, 4*time.Second) }

func pageIn(url string, most time.Duration) string {
	c := http.Client{Timeout: most, Transport: &http.Transport{DisableKeepAlives: true}}
	r, err := c.Get(url)
	if err != nil {
		return ""
	}
	defer r.Body.Close()
	b, _ := io.ReadAll(r.Body)
	return string(b)
}

// named: a page by its name, which only the VPN's name server knows, as soon as it's up; and that server itself is asked.
func named(t *testing.T, told func()) {
	t.Helper()
	at := time.Now()
	got := pageIn(fmt.Sprintf("http://a%d.example/", at.UnixNano()), 12*time.Second)
	took := time.Since(at)
	c, err := net.Dial("udp4", "10.66.0.1:53")
	said := fmt.Sprint(err)
	if err == nil {
		b := make([]byte, 1500)
		c.SetDeadline(time.Now().Add(2 * time.Second))
		c.Write([]byte(question))
		n, err := c.Read(b)
		said = fmt.Sprint(n > 40, " ", err)
		c.Close()
	}
	is(t, "  the VPN's name server, asked directly", said, "true <nil>")
	if !is(t, fmt.Sprintf("  a page by its name, at once (%.2f s)", took.Seconds()), fmt.Sprint(got, " ", took < 2*time.Second), "inside true") {
		told()
		out, _ := admin("powershell", "-NoProfile", "-Command", "Get-DnsClientServerAddress | Format-Table -AutoSize | Out-String -Width 200; Get-NetIPInterface | Format-Table ifIndex,InterfaceAlias,AddressFamily,InterfaceMetric,ConnectionState -AutoSize | Out-String -Width 200; Get-DnsClientNrptPolicy | Out-String; Get-Date -Format o; (Measure-Command { Resolve-DnsName b1.example -DnsOnly -ErrorAction SilentlyContinue | Out-Default }).TotalSeconds; (Measure-Command { Resolve-DnsName b2.example -Server 10.66.0.1 -DnsOnly -ErrorAction SilentlyContinue | Out-Default }).TotalSeconds; (Measure-Command { Resolve-DnsName b3.example -DnsOnly -ErrorAction SilentlyContinue | Out-Default }).TotalSeconds")
		t.Log(out)
	}
}

const question = "\x12\x34\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00\x07example\x03com\x00\x00\x01\x00\x01"

var card struct {
	addr  netip.Addr
	index int
}

// past goes out by the network card itself, whatever way everything else goes: "out" when it gets there.
func past(network, to string, wait time.Duration) string {
	d := net.Dialer{Timeout: wait, Control: func(_, _ string, c syscall.RawConn) error {
		var err error
		c.Control(func(h uintptr) {
			var b [4]byte
			binary.BigEndian.PutUint32(b[:], uint32(card.index))
			err = windows.SetsockoptInt(windows.Handle(h), windows.IPPROTO_IP, 31 /* IP_UNICAST_IF */, int(*(*int32)(unsafe.Pointer(&b[0]))))
		})
		return err
	}}
	if network == "tcp4" {
		d.LocalAddr = &net.TCPAddr{IP: card.addr.AsSlice()}
	} else {
		d.LocalAddr = &net.UDPAddr{IP: card.addr.AsSlice()}
	}
	c, err := d.Dial(network, to)
	if err != nil {
		return ""
	}
	defer c.Close()
	if network == "udp4" { // a question for a name
		c.SetDeadline(time.Now().Add(wait))
		c.Write([]byte(question))
		if n, err := c.Read(make([]byte, 1500)); err != nil || n < 12 {
			return ""
		}
	}
	return "out"
}

// around: everything that would get out without the block: "" when nothing does
func around() string {
	var l []string
	for _, x := range [][2]string{{"tcp4", outside + ":443"}, {"tcp4", "8.8.8.8:443"}, {"tcp4", outside + ":53"}, {"udp4", outside + ":53"}, {"udp4", "8.8.8.8:53"}} {
		if past(x[0], x[1], 1500*time.Millisecond) != "" {
			l = append(l, x[0]+" "+x[1])
		}
	}
	if c, err := net.DialTimeout("tcp4", outside+":443", 1500*time.Millisecond); err == nil {
		c.Close()
		l = append(l, "the usual way")
	}
	return strings.Join(l, ", ")
}

// probe tries to get out past the tunnel, as often as it goes, until it's told to stop: how often, and how often it did.
// When it did is written to the test's output.
func probe() (stop func() (tries, got int)) {
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan bool)
	tries, got := 0, 0
	go func() {
		for ctx.Err() == nil {
			tries++
			if past("tcp4", outside+":443", 250*time.Millisecond) != "" {
				if got++; got <= 5 {
					fmt.Println("     it got out at", time.Now().UTC().Format("15:04:05.000"))
				}
			}
			time.Sleep(5 * time.Millisecond)
		}
		close(done)
	}()
	return func() (int, int) { cancel(); <-done; return tries, got }
}

func out() string {
	for range 20 {
		if c, err := net.DialTimeout("tcp4", outside+":443", 2*time.Second); err == nil {
			c.Close()
			return "out"
		}
		time.Sleep(500 * time.Millisecond)
	}
	return ""
}

// way: whether an IPv6 address outside is reached through the tunnel
func way6() string {
	i, err := net.InterfaceByName("vpnsync")
	if err != nil {
		return err.Error()
	}
	var best uint32
	if err := windows.GetBestInterfaceEx(&windows.SockaddrInet6{Addr: netip.MustParseAddr("2001:4860:4860::8888").As16()}, &best); err != nil {
		return err.Error()
	}
	if int(best) == i.Index {
		return "the tunnel"
	}
	return fmt.Sprintf("interface %d, not %d", best, i.Index)
}

func rules() string {
	b, err := exec.Command("netsh", "wfp", "show", "filters", "file=-").Output()
	if err != nil || len(b) < 1000 {
		return fmt.Sprintf("Windows doesn't say: %v", err)
	}
	return fmt.Sprintf("WireGuard's %v, ours %v", bytes.Contains(b, []byte("WireGuard")), bytes.Contains(b, []byte("VPN Sync: ")))
}

func pid() string {
	out, _ := admin("sc.exe", "queryex", service)
	if m := regexp.MustCompile(`PID\s*: (\d+)`).FindStringSubmatch(out); m != nil {
		return m[1]
	}
	return ""
}

func adapter() bool { _, err := net.InterfaceByName("vpnsync"); return err == nil }

// blocked runs what is done with the block on: after 20 seconds it is ended by force. (within: the same without the block, when
// everything goes into a tunnel that leads nowhere.)
func blocked(t *testing.T, name string, f func()) { t.Helper(); within(t, 20, name, f) }

func within(t *testing.T, most time.Duration, name string, f func()) {
	t.Helper()
	at := time.Now()
	stop := time.AfterFunc(most*time.Second, func() {
		t.Errorf("FAIL %s: longer than %d seconds, ended by force", name, most)
		admin("sc.exe", "delete", service)
		admin("taskkill", "/F", "/IM", "vpn-sync-tunnel.exe")
	})
	defer stop.Stop()
	defer func() { t.Logf("     %s: %.1f s", name, time.Since(at).Seconds()) }()
	f()
}

func hexKey(b []byte) string { return hex.EncodeToString(b) }

func Test(t *testing.T) {
	folder := os.Getenv("TRIAL_FOLDER")
	mine := filepath.Join(folder, "vpn-sync-tunnel.exe")
	if _, err := os.Stat(mine); err != nil {
		t.Fatal("TRIAL_FOLDER: ", err)
	}
	// ---- before
	c, err := net.Dial("udp4", outside+":443")
	if err != nil {
		t.Fatal(err)
	}
	card.addr = netip.MustParseAddrPort(c.LocalAddr().String()).Addr()
	c.Close()
	ifs, _ := net.Interfaces()
	for _, i := range ifs {
		as, _ := i.Addrs()
		for _, a := range as {
			if strings.HasPrefix(a.String(), card.addr.String()+"/") {
				card.index = i.Index
			}
		}
	}
	t.Logf("this computer: %v, interface %d", card.addr, card.index)
	if !is(t, "before: the outside is reached, the usual way and by the network card itself", around(), "tcp4 1.1.1.1:443, tcp4 8.8.8.8:443, tcp4 1.1.1.1:53, udp4 1.1.1.1:53, udp4 8.8.8.8:53, the usual way") {
		t.Fatal("nothing below would say anything")
	}
	is(t, "  no rules of ours in Windows' filter", rules(), "WireGuard's false, ours false")

	// ---- keys and the server
	client, _ := ecdh.X25519().GenerateKey(rand.Reader)
	server, _ := ecdh.X25519().GenerateKey(rand.Reader)
	shared := make([]byte, 32)
	rand.Read(shared)
	b64 := base64.StdEncoding.EncodeToString
	free, err := net.ListenPacket("udp", ":0") // (Windows keeps some ports for itself, others every time)
	if err != nil {
		t.Fatal(err)
	}
	port := free.LocalAddr().(*net.UDPAddr).Port
	free.Close()
	var said struct {
		sync.Mutex
		lines []string
	}
	startServer := func() *exec.Cmd {
		c := exec.Command(os.Args[0])
		c.Env = append(os.Environ(), "TRIAL_SERVER="+hexKey(server.Bytes())+","+hexKey(client.PublicKey().Bytes())+","+hexKey(shared)+","+fmt.Sprint(port))
		p, _ := c.StdoutPipe()
		if err := c.Start(); err != nil {
			t.Fatal(err)
		}
		l := bufio.NewScanner(p)
		for l.Scan() && l.Text() != "ready" {
		}
		if l.Text() != "ready" {
			t.Fatalf("the server ended: %s", l.Text())
		}
		go func() { // (one whose words nobody reads stops at some point)
			for l.Scan() {
				said.Lock()
				said.lines = append(said.lines, l.Text())
				said.Unlock()
			}
		}()
		return c
	}
	peer := startServer()
	defer func() { peer.Process.Kill() }()
	profile := func(endpoint, ways string) string {
		return fmt.Sprintf("[Interface]\n# this computer\nAddress = 10.66.0.2/24, fd66::2/64\nDNS = 10.66.0.1\nPrivateKey = %s\n\n[Peer]\nPublicKey = %s\nPresharedKey = %s\nAllowedIPs = %s\nEndpoint = %s\nPersistentKeepalive = 25\n",
			b64(client.Bytes()), b64(server.PublicKey().Bytes()), b64(shared), ways, endpoint)
	}
	here := fmt.Sprintf("%v:%d", card.addr, port)
	good := profile(here, "0.0.0.0/0, ::/0")
	// (by name too, which only this computer knows)
	const hosts = `C:\Windows\System32\drivers\etc\hosts`
	known, err := os.ReadFile(hosts)
	if err != nil {
		t.Fatal(err)
	}
	os.WriteFile(hosts, append(append([]byte{}, known...), "\r\n"+card.addr.String()+" server.trial\r\n"...), 0o644)
	defer os.WriteFile(hosts, known, 0o644)
	byName := profile(fmt.Sprintf("server.trial:%d", port), "0.0.0.0/0, ::/0")

	// ---- install
	a, b := newPerson(t, "vpnsync-a"), newPerson(t, "vpnsync-b")
	outcome := func(out string, code int) string { return fmt.Sprintf("%d,%s", code, out) }
	last := func(out string, code int) string {
		l := strings.Split(out, "\n")
		return fmt.Sprintf("%d,%s", code, l[len(l)-1])
	}
	is(t, "somebody else made the drop folder first", last(b.as(t, "", "cmd.exe", "/c", `mkdir "`+drop+`" && echo x> "`+drop+`\request" && echo done`)), "0,done")
	defer func() { admin(mine, "remove") }()
	bad := filepath.Join(t.TempDir(), "bad")
	os.Mkdir(bad, 0o700)
	x, _ := os.ReadFile(mine)
	os.WriteFile(filepath.Join(bad, "vpn-sync-tunnel.exe"), x, 0o700)
	is(t, "install without the driver", last(admin(filepath.Join(bad, "vpn-sync-tunnel.exe"), "install")), "13,vpn-sync-tunnel: wireguard.dll isn't beside this program")
	y, _ := os.ReadFile(filepath.Join(folder, "wireguard.dll"))
	y[len(y)/2] ^= 1
	os.WriteFile(filepath.Join(bad, "wireguard.dll"), y, 0o700)
	is(t, "install with another driver in its place", last(admin(filepath.Join(bad, "vpn-sync-tunnel.exe"), "install")), "13,vpn-sync-tunnel: wireguard.dll isn't the one WireGuard signed")
	is(t, "install for everybody", last(admin(mine, "install", "--user", "S-1-1-0")), "2,vpn-sync-tunnel: --user isn't a person's account")
	_, err = os.Stat(program)
	is(t, "  nothing was installed by any of them", os.IsNotExist(err), true)
	appFile := `C:\trial-app\VPN Sync.exe`
	os.Mkdir(filepath.Dir(appFile), 0o755)
	os.WriteFile(appFile, []byte("x"), 0o700)
	defer os.RemoveAll(filepath.Dir(appFile))
	if !is(t, "install", outcome(admin(mine, "install", "--user", a.sid, "--app", appFile)), "0,INSTALLED") {
		t.FailNow()
	}
	is(t, "  and once more, over it", outcome(admin(mine, "install", "--user", a.sid, "--app", appFile)), "0,INSTALLED")
	conf, _ := admin("sc.exe", "qc", service)
	see(t, is(t, "  the service's program is said with quotes, runs as SYSTEM, and starts with the computer", fmt.Sprint(strings.Contains(conf, `: "`+exe+`" service`), strings.Contains(conf, "LocalSystem"), strings.Contains(conf, "AUTO_START")), "true true true"), conf)
	kind, _ := admin("sc.exe", "qsidtype", service)
	is(t, "  as WireGuard's service needs it", strings.Contains(kind, "UNRESTRICTED"), true)
	acl, _ := admin("icacls", program)
	t.Log(acl)
	acl, _ = admin("icacls", drop)
	t.Log(acl)
	is(t, "  WireGuard's licence is beside it", fileSum(program+`\wireguard-dll-LICENSE.txt`) == fileSum(filepath.Join(folder, "wireguard-dll-LICENSE.txt")), true)

	// ---- who may what
	is(t, "status, nothing up", a.says(t, "code", "installed", "mine", "state", "block", "start"), "code=0 installed=yes mine=yes state=off block=no start=no")
	is(t, "  for the other person", b.says(t, "installed", "mine", "state"), "installed=yes mine=no state=off")
	is(t, "  who can't connect", last(b.as(t, good, exe, "connect")), "16,vpn-sync-tunnel: another person installed it")
	denied := func(p *person, name string, args ...string) {
		t.Helper()
		out, code := p.as(t, "", args...)
		see(t, is(t, p.name+" may not: "+name, code != 0 && regexp.MustCompile(`(?i)denied|FAILED 5`).MatchString(out), true), out)
	}
	denied(a, "change the service's program", "sc.exe", "config", service, "binPath=", `C:\Windows\System32\cmd.exe`)
	denied(a, "change who may what with it", "sc.exe", "sdset", service, "D:(A;;GA;;;WD)")
	denied(a, "delete it", "sc.exe", "delete", service)
	denied(a, "write beside its program", "cmd.exe", "/c", `echo x> "`+program+`\version.dll"`)
	denied(a, "write over its program", "cmd.exe", "/c", `echo x> "`+exe+`"`)
	denied(a, "delete its driver", "cmd.exe", "/c", `del "`+program+`\wireguard.dll" & if exist "`+program+`\wireguard.dll" exit 1`)
	denied(a, "read what it keeps", "cmd.exe", "/c", `type "`+program+`\Data\owner"`)
	denied(a, "change who may use the drop folder", "icacls", drop, "/grant", "*S-1-1-0:F")
	denied(a, "make a folder in it", "cmd.exe", "/c", `mkdir "`+drop+`\x"`)
	os.WriteFile(drop+`\probe`, []byte("x"), 0o600)
	denied(b, "read what is in the drop folder", "cmd.exe", "/c", `type "`+drop+`\probe"`)
	os.Remove(drop + `\probe`)
	denied(b, "put anything in it", "cmd.exe", "/c", `echo x> "`+drop+`\request"`)
	denied(b, "start the service", "sc.exe", "start", service)
	is(t, "vpnsync-a may not: install", outcome(a.as(t, "", exe, "install")), "2,vpn-sync-tunnel: install has to be run as an administrator")
	is(t, "vpnsync-a may not: remove", outcome(a.as(t, "", exe, "remove")), "2,vpn-sync-tunnel: remove has to be run as an administrator")
	is(t, "vpnsync-a may: put a file in it, and delete it", last(a.as(t, "", "cmd.exe", "/c", `echo x> "`+drop+`\mine" && del "`+drop+`\mine" && echo done`)), "0,done")
	for name, age := range map[string]time.Duration{"old": time.Hour, "new": 0} { // (a copy keeps the time)
		f := `C:\trial-app\` + name
		os.WriteFile(f, []byte("x"), 0o644)
		os.Chtimes(f, time.Now().Add(-age), time.Now().Add(-age))
		is(t, "vpnsync-a left half a request: "+name, last(a.as(t, "", "cmd.exe", "/c", `copy /b "`+f+`" "`+drop+`\request.`+name+`" >nul && echo done`)), "0,done")
	}
	is(t, "vpnsync-a may: start the service, which has nothing to do", last(a.as(t, "", "cmd.exe", "/c", `sc.exe start `+service+` >nul && echo done`)), "0,done")
	time.Sleep(2 * time.Second)
	is(t, "  and ended", a.says(t, "state"), "state=off")
	halves, _ := filepath.Glob(drop + `\request.*`)
	is(t, "  and deleted the old half of a request, not the new", halves, []string{drop + `\request.new`})
	os.Remove(drop + `\request.new`)

	// ---- without the block
	told := func() {
		out, _ := admin(exe, "log")
		if len(out) > 9000 {
			out = out[len(out)-9000:]
		}
		t.Log("---- the service's log\n" + out)
		said.Lock()
		t.Log("---- the server's\n" + strings.Join(said.lines[max(0, len(said.lines)-40):], "\n"))
		said.Unlock()
	}
	up := func(name, profile string, flags ...string) bool {
		t.Helper()
		at := time.Now()
		ok := is(t, name, outcome(a.as(t, profile, append([]string{exe, "connect"}, flags...)...)), "0,UP")
		t.Logf("     %.1f s", time.Since(at).Seconds())
		if !ok {
			told()
		}
		return ok
	}
	down := func(name string) {
		t.Helper()
		at := time.Now()
		is(t, name, outcome(a.as(t, "", exe, "disconnect")), "0,DOWN")
		t.Logf("     %.1f s", time.Since(at).Seconds())
	}
	diagnose := func() {
		for _, c := range [][]string{{exe, "log"}, {"sc.exe", "queryex", service}, {"route", "print"}, {"powershell", "-NoProfile", "-Command", "Get-WinEvent -LogName System -MaxEvents 40 | Format-List TimeCreated,ProviderName,Message; Get-Content C:\\Windows\\INF\\setupapi.dev.log -Tail 120"}} {
			out, _ := admin(c...)
			t.Logf("---- %v\n%s", c, out)
		}
	}
	tunnelled := false
	within(t, 45, "connected, without the block", func() {
		if !up("connect: the driver loads, and the tunnel comes up", good) {
			return
		}
		if !is(t, "  a page through the tunnel: the server's own address, one beyond it", page("http://10.66.0.1/")+" "+page("http://198.51.100.7/"), "inside inside") {
			return
		}
		tunnelled = true
		named(t, told)
		is(t, "  status", a.says(t, "state", "block", "start", "peer"), "state=on block=no start=no peer="+b64(server.PublicKey().Bytes()))
		m := a.status(t)
		page("http://198.51.100.7/")
		n := a.status(t)
		is(t, fmt.Sprintf("  its numbers go up: %s to %s received, %s to %s sent", m["rx"], n["rx"], m["tx"], n["tx"]), number(n["rx"]) > number(m["rx"]) && number(n["tx"]) > number(m["tx"]) && number(m["rx"]) > 0, true)
		is(t, "  without the block a program can go past it", past("tcp4", outside+":443", 3*time.Second), "out")
		is(t, "  but no question for a name", past("udp4", outside+":53", 1500*time.Millisecond)+past("tcp4", outside+":53", 1500*time.Millisecond), "")
		is(t, "  IPv6 goes through it", way6(), "the tunnel")
		is(t, "  the rules in Windows' filter", rules(), "WireGuard's true, ours true")
	})
	if !tunnelled {
		diagnose()
		down("disconnect")
		t.FailNow()
	}
	within(t, 45, "a profile that is refused, and a name that isn't found, while it's up", func() {
		was := pid()
		is(t, "PostUp in the profile", last(a.as(t, strings.Replace(good, "DNS =", "PostUp = calc.exe\nDNS =", 1), exe, "connect")), "10,vpn-sync-tunnel: this profile can't be used: it has a setting that isn't used here")
		is(t, "a name that isn't found", last(a.as(t, profile("nowhere.example:1", "0.0.0.0/0"), exe, "connect")), "11,vpn-sync-tunnel: the server's name wasn't found")
		is(t, "the block with a profile for some addresses only", last(a.as(t, profile(here, "10.66.0.0/24"), exe, "connect", "--block")), "12,vpn-sync-tunnel: this profile doesn't send everything through the VPN, so nothing outside it can be blocked")
		// the service itself, without the command's own look at it
		is(t, "PostUp, put in the drop folder by hand", dropped(t, a, "connect", strings.Replace(good, "DNS =", "PostUp = calc.exe\nDNS =", 1)), "code=10 text=this profile can't be used: it has a setting that isn't used here")
		is(t, "a second [Peer], by hand", dropped(t, a, "connect", good+"[Peer]\nPublicKey = "+b64(client.PublicKey().Bytes())+"\nAllowedIPs = 10.0.0.0/8\n"), "code=10 text=this profile can't be used: it has two [Peer] parts")
		is(t, "  what was up still is, and wasn't begun again", fmt.Sprint(page("http://198.51.100.7/"), " ", was != "" && was == pid()), "inside true")
		down("disconnect")
	})
	is(t, "  the outside is there again", out()+" "+past("udp4", outside+":53", 3*time.Second), "out out")
	is(t, "  status, adapter, rules", a.says(t, "state", "block", "start")+fmt.Sprintf(" %v ", adapter())+rules(), "state=off block=no start=no false WireGuard's false, ours false")
	down("  disconnect once more, with nothing up")

	// ---- with it
	four := profile(here, "0.0.0.0/0") // (IPv4 only, as most servers give it)
	blocked(t, "connected, with the block", func() {
		up("connect --block, with a profile for IPv4 only", four, "--block")
		is(t, "  the page through the tunnel", page("http://198.51.100.7/"), "inside")
		named(t, told)
		is(t, "  nothing gets out past it", around(), "")
		is(t, "  IPv6 doesn't either", way6(), "the tunnel")
		is(t, "  status", a.says(t, "state", "block"), "state=on block=yes")
	})
	blocked(t, "connecting again, with the block", func() {
		stop := probe()
		was := pid()
		up("connect --block, over the one that is up", four, "--block")
		tries, got := stop()
		is(t, fmt.Sprintf("  it's another process now, and of %d tries to get out meanwhile none did", tries), fmt.Sprint(was != pid(), tries > 20, got), "true true 0")
		is(t, "  the page through the tunnel", page("http://198.51.100.7/"), "inside")
	})
	blocked(t, "the server is gone, with the block", func() {
		peer.Process.Kill()
		peer.Wait()
		is(t, "the server is gone: no page", page("http://198.51.100.7/"), "")
		is(t, "  and still nothing gets out", around(), "")
		down("  disconnect, without the server")
	})
	is(t, "  the outside is there again", out()+" "+past("tcp4", outside+":443", 3*time.Second), "out out")
	is(t, "  status, adapter, rules", a.says(t, "state", "block", "start")+fmt.Sprintf(" %v ", adapter())+rules(), "state=off block=no start=no false WireGuard's false, ours false")

	// ---- ended by force
	peer = startServer()
	blocked(t, "ended by force", func() {
		up("connect --block --start", good, "--block", "--start")
		is(t, "  status", a.says(t, "state", "block", "start"), "state=on block=yes start=yes")
		was := pid()
		admin("taskkill", "/F", "/PID", was)
		is(t, "ended by force: the status doesn't say it blocks", a.status(t)["block"] != "yes", true)
		for range 40 {
			if a.status(t)["state"] == "on" {
				break
			}
			time.Sleep(200 * time.Millisecond)
		}
		is(t, "  Windows starts it again, and it's up and blocks by itself", fmt.Sprint(was != pid(), " ", a.says(t, "state", "block"), " ", page("http://198.51.100.7/"), around()), "true state=on block=yes inside")
		admin("taskkill", "/F", "/PID", pid())
		down("  ended by force again, and disconnected at once")
	})
	time.Sleep(8 * time.Second)
	is(t, "  it doesn't come again", a.says(t, "state", "block", "start")+fmt.Sprintf(" %v %s", adapter(), out()), "state=off block=no start=no false out")

	// ---- with the computer's start
	is(t, "start on, with nothing connected", last(a.as(t, "", exe, "start", "on")), "14,vpn-sync-tunnel: nothing is connected")
	within(t, 45, "start on and off", func() {
		up("connect, by the server's name", byName)
		named(t, told)
		is(t, "  start on", outcome(a.as(t, "", exe, "start", "on"))+" "+a.says(t, "state", "start"), "0,START\ton state=on start=yes")
		is(t, "  start off", outcome(a.as(t, "", exe, "start", "off"))+" "+a.says(t, "state", "start"), "0,START\toff state=on start=no")
		is(t, "  start on again", outcome(a.as(t, "", exe, "start", "on")), "0,START\ton")
		admin("sc.exe", "stop", service)
		for range 50 {
			if a.status(t)["state"] == "off" {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
	})
	is(t, "  stopped by something else: it's to connect at the next start, and says so", a.says(t, "state", "block", "start"), "state=off block=no start=yes")
	admin("sc.exe", "start", service)
	time.Sleep(3 * time.Second)
	is(t, "  started by hand, with nothing asked: it doesn't connect", a.says(t, "state", "start"), "state=off start=yes")
	// (what Windows forgets when the computer goes down, forgotten: this is how its start looks to the service)
	const key = `HKLM\SYSTEM\CurrentControlSet\Services\` + service
	marks, _ := admin("reg.exe", "query", key)
	is(t, "  it remembers that it started, not that it's up", fmt.Sprint(strings.Contains(marks, `\Started`), strings.Contains(marks, `\Up`)), "true false")
	admin("reg.exe", "delete", key+`\Started`, "/f")
	within(t, 45, "the computer starts", func() {
		admin("sc.exe", "start", service)
		for range 100 {
			if a.status(t)["state"] == "on" {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
		is(t, "  started as with the computer: it connects by itself", a.says(t, "state", "block", "start")+" "+page("http://198.51.100.7/"), "state=on block=no start=yes inside")
		admin("sc.exe", "stop", service)
		for range 50 {
			if a.status(t)["state"] == "off" {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
	})
	is(t, "  start off, with nothing up", outcome(a.as(t, "", exe, "start", "off"))+" "+a.says(t, "state", "start"), "0,START\toff state=off start=no")
	keptFiles, _ := admin("cmd.exe", "/c", `dir /b "`+program+`\Data"`)
	is(t, "  and it keeps no profile", regexp.MustCompile(`(?m)^(profile|next|vpnsync\.conf)`).MatchString(keptFiles), false)
	is(t, "  (it was looked at)", strings.Contains(keptFiles, "owner"), true)

	// ---- as often as it takes to see what comes up only now and then
	// (WireGuard's service may end by itself a moment after it was up, and Windows starts it again: nothing gets out then either)
	for i := range 4 {
		blocked(t, fmt.Sprintf("time %d", i+1), func() {
			if !up(fmt.Sprintf("connect --block, time %d", i+1), good, "--block") {
				return
			}
			stop := probe()
			is(t, "  the page through the tunnel", page("http://198.51.100.7/"), "inside")
			up("  and over it", good, "--block")
			time.Sleep(2 * time.Second)
			tries, got := stop()
			is(t, fmt.Sprintf("  of %d tries to get out none did", tries), fmt.Sprint(tries > 20, " ", got), "true 0")
			is(t, "  it's up, and the page is there", a.says(t, "state", "block")+" "+page("http://198.51.100.7/"), "state=on block=yes inside")
			down("  disconnect")
		})
	}
	// WireGuard's service ends with an error, made to: its adapter loses IPv4, another gets its address, and it can't have it back.
	// Windows starts it again, and again it can't, until the address is free.
	blocked(t, "ended with an error", func() {
		if !up("connect --block, to be ended with an error", good, "--block") {
			return
		}
		was, stop := pid(), probe()
		o1, _ := admin("powershell", "-NoProfile", "-Command", "Disable-NetAdapterBinding -Name vpnsync -ComponentID ms_tcpip; netsh interface ipv4 add address 'Loopback Pseudo-Interface 1' 10.66.0.2 255.255.255.255; Enable-NetAdapterBinding -Name vpnsync -ComponentID ms_tcpip")
		fmt.Println("     its address is another's since", time.Now().UTC().Format("15:04:05.000"))
		time.Sleep(2 * time.Second)
		during := a.says(t, "state", "block")
		o2, _ := admin("netsh", "interface", "ipv4", "delete", "address", "Loopback Pseudo-Interface 1", "10.66.0.2")
		for range 60 {
			if a.says(t, "state") == "state=on" && page("http://198.51.100.7/") == "inside" {
				break
			}
			time.Sleep(100 * time.Millisecond)
		}
		tries, got := stop()
		log, _ := admin(exe, "log")
		errors := strings.Count(log, "Unable to configure")
		t.Logf("     meanwhile: %s; %d errors in the log; %s %s", during, errors, o1, o2)
		told()
		is(t, "  it ended with an error, and is another process", fmt.Sprint(errors > 0, " ", was != pid()), "true true")
		is(t, fmt.Sprintf("  of %d tries to get out none did", tries), fmt.Sprint(tries > 20, " ", got), "true 0")
		is(t, "  it's up again by itself", a.says(t, "state", "block")+" "+page("http://198.51.100.7/"), "state=on block=yes inside")
		down("  disconnect")
	})
	is(t, "  the outside is there again", out(), "out")
	for i := range 3 {
		within(t, 45, fmt.Sprintf("time %d, without the block", i+1), func() {
			if up(fmt.Sprintf("connect, time %d", i+1), good) {
				named(t, told)
			}
			down("  disconnect")
		})
	}
	log, _ := admin(exe, "log")
	t.Logf("in the service's log so far: adapters' settings made %d times, up %d times, ended by itself %d times, tried once more %d times", strings.Count(log, "Setting device"), strings.Count(log, "Startup complete"), strings.Count(log, "Unable to configure"), strings.Count(log, "Windows wasn't ready"))
	told()

	// ---- the app is gone
	admin("sc.exe", "start", service)
	time.Sleep(2 * time.Second)
	is(t, "the app is there: so is the service", a.says(t, "installed"), "installed=yes")
	os.Remove(appFile)
	admin("sc.exe", "start", service)
	var gone string
	for range 60 {
		if gone, _ = admin("sc.exe", "query", service); strings.Contains(gone, "1060") {
			break
		}
		time.Sleep(250 * time.Millisecond)
	}
	see(t, is(t, "the app was deleted: the service deletes itself", strings.Contains(gone, "1060"), true), gone)
	_, err = os.Stat(drop)
	is(t, "  and the drop folder", os.IsNotExist(err), true)
	left, _ := admin("reg.exe", "query", `HKLM\SYSTEM\CurrentControlSet\Control\Session Manager`, "/v", "PendingFileRenameOperations")
	see(t, is(t, "  the rest goes when the computer starts again", strings.Contains(left, "VPN Sync Tunnel"), true), left)

	// ---- removed while it blocks
	is(t, "install again", outcome(admin(mine, "install", "--user", a.sid)), "0,INSTALLED")
	blocked(t, "removed while it blocks", func() {
		up("connect --block --start", good, "--block", "--start")
		is(t, "  nothing gets out", around(), "")
		is(t, "remove", outcome(admin(mine, "remove")), "0,REMOVED")
	})
	is(t, "  the outside is there again", out(), "out")
	gone, _ = admin("sc.exe", "query", service)
	is(t, "  no service", strings.Contains(gone, "1060"), true)
	for _, f := range []string{program, drop} {
		_, err := os.Stat(f)
		is(t, "  no "+f, os.IsNotExist(err), true)
	}
	is(t, "  no adapter, no rules", fmt.Sprintf("%v ", adapter())+rules(), "false WireGuard's false, ours false")
	drv, _ := admin("pnputil.exe", "/enum-drivers")
	is(t, "  no driver among Windows' drivers", fmt.Sprint(strings.Contains(strings.ToLower(drv), "wireguard"), len(drv) > 200), "false true")
	drv, _ = admin("sc.exe", "query", "WireGuard")
	is(t, "  none running", strings.Contains(drv, "RUNNING"), false)
	t.Log("what Windows still has of it:\n" + drv)
	is(t, "  remove once more", outcome(admin(mine, "remove")), "0,REMOVED")
}

// dropped hands the service a request as any program of that person's could, and says what it answers.
func dropped(t *testing.T, p *person, do, profile string) string {
	t.Helper()
	b := make([]byte, 16)
	rand.Read(b)
	id := hex.EncodeToString(b)
	from := `C:\trial-app\request`
	if err := os.WriteFile(from, fmt.Appendf(nil, "VPNSYNC-REQUEST-1\nid=%s\ndo=%s\nblock=no\nstart=no\n\n%s", id, do, profile), 0o644); err != nil {
		t.Fatal(err)
	}
	if out, code := p.as(t, "", "cmd.exe", "/c", `copy /b "`+from+`" "`+drop+`\r" && ren "`+drop+`\r" request`); code != 0 {
		return "not put there: " + out
	}
	for range 60 {
		r, _ := os.ReadFile(program + `\result`)
		if l := strings.Split(string(r), "\n"); len(l) > 2 && l[0] == "id="+id {
			return l[1] + " " + l[2]
		}
		time.Sleep(50 * time.Millisecond)
	}
	return "no answer"
}

func number(s string) (n int64) { fmt.Sscan(s, &n); return n }

func fileSum(path string) string {
	b, err := os.ReadFile(path)
	if err != nil {
		return err.Error()
	}
	return string(b)
}
