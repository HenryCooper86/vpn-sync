package core

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	awg "github.com/amnezia-vpn/amneziawg-go/v3/conn"
	"golang.org/x/sys/unix"
)

// ---- what stands in for Android: a tun is one end of a pair of sockets, a packet a message

type end struct {
	t    *testing.T
	file *os.File
}

func newPair(t *testing.T) (fd int, other end) {
	t.Helper()
	p, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_DGRAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	unix.SetNonblock(p[1], true)
	f := os.NewFile(uintptr(p[1]), "the phone's end")
	t.Cleanup(func() { f.Close() })
	return p[0], end{t, f}
}

// packet is an IPv4 packet with text in it.
func packet(from, to, text string) []byte {
	b := make([]byte, 20, 20+len(text))
	b[0], b[8], b[9] = 0x45, 64, 17
	binary.BigEndian.PutUint16(b[2:], uint16(20+len(text)))
	copy(b[12:], net.ParseIP(from).To4())
	copy(b[16:], net.ParseIP(to).To4())
	return append(b, text...)
}

func (e end) send(p []byte) {
	e.t.Helper()
	if _, err := e.file.Write(p); err != nil {
		e.t.Fatal(err)
	}
}

func (e end) expect(p []byte) {
	e.t.Helper()
	e.file.SetReadDeadline(time.Now().Add(15 * time.Second))
	b := make([]byte, 2048)
	n, err := e.file.Read(b)
	if err != nil {
		e.t.Fatalf("nothing came out: %v", err)
	}
	if !bytes.Equal(b[:n], p) {
		e.t.Fatalf("came out as %x, not %x", b[:n], p)
	}
}

func open(fd int) bool { _, err := unix.FcntlInt(uintptr(fd), unix.F_GETFD, 0); return err == nil }

func yes(int) bool { return true }

// ---- keys and settings

type keys struct{ private, public string }

func newKeys(t *testing.T) keys {
	k, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return keys{hex.EncodeToString(k.Bytes()), hex.EncodeToString(k.PublicKey().Bytes())}
}

// freePort is a port that nothing has, over UDP or over TCP: the system gives one that is free over UDP, and a
// connection of a test before may still have the same number over TCP for a minute after it was closed.
func freePort(t *testing.T) int {
	t.Helper()
	for range 100 {
		c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		port := c.LocalAddr().(*net.UDPAddr).Port
		l, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: port})
		c.Close()
		if err == nil {
			l.Close()
			return port
		}
	}
	t.Fatal("no port that is free over UDP and TCP")
	return 0
}

// settings are me's, for the one server (or device) other.
func settings(me, other keys, disguise string, listen, port int, allowed string) string {
	s := "private_key=" + me.private + "\n" + disguise
	if listen != 0 {
		s += fmt.Sprintf("listen_port=%d\n", listen)
	}
	return s + fmt.Sprintf("replace_peers=true\npublic_key=%s\nallowed_ip=%s\nendpoint=127.0.0.1:%d\npreshared_key=%064x\n", other.public, allowed, port, 7)
}

const golden = "../testdata/amneziawg/"

func disguise(t *testing.T, name string) string {
	t.Helper()
	b, err := os.ReadFile(golden + name + ".uapi")
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func start(t *testing.T, k Kind, s string) (Core, end) {
	t.Helper()
	fd, e := newPair(t)
	c, err := Start(k, fd, s, yes)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	return c, e
}

// pair is two devices with a tunnel between them, over this computer's own network.
func pair(t *testing.T, k Kind, disguise string) (phone Core, inside end, server Core, there end) {
	t.Helper()
	a, b := newKeys(t), newKeys(t)
	pa, pb := freePort(t), freePort(t)
	server, there = start(t, k, settings(b, a, disguise, pb, pa, "10.9.0.2/32"))
	phone, inside = start(t, k, settings(a, b, disguise, pa, pb, "0.0.0.0/0"))
	return
}

func talks(t *testing.T, k Kind, disguise string) {
	phone, inside, server, there := pair(t, k, disguise)
	before := time.Now().Add(-time.Second)
	if s, err := phone.Stats(); err != nil || s.Answered != 0 || s.Received != 0 {
		t.Fatalf("before anything was sent: %+v %v", s, err)
	}
	for i := range 5 {
		there2 := packet("10.9.0.2", "1.1.1.1", fmt.Sprintf("question %d", i))
		inside.send(there2)
		there.expect(there2)
		back := packet("1.1.1.1", "10.9.0.2", fmt.Sprintf("answer %d", i))
		there.send(back)
		inside.expect(back)
	}
	for name, c := range map[string]Core{"phone": phone, "server": server} {
		s, err := c.Stats()
		if err != nil || s.Received < 100 || s.Sent < 100 {
			t.Errorf("%s: %+v %v", name, s, err)
		}
		if at := time.UnixMilli(s.Answered); at.Before(before) || at.After(time.Now().Add(time.Second)) {
			t.Errorf("%s: answered at %v", name, at)
		}
	}
	// and still after the network was another one
	if err := phone.NetworkChanged(); err != nil {
		t.Fatal(err)
	}
	p := packet("10.9.0.2", "1.1.1.1", "from the other network")
	inside.send(p)
	there.expect(p)
}

func TestWireGuardPair(t *testing.T)       { talks(t, WireGuard, "") }
func TestAmneziaStandardPair(t *testing.T) { talks(t, AmneziaWG, disguise(t, "standard")) }
func TestAmneziaStrongerPair(t *testing.T) { talks(t, AmneziaWG, disguise(t, "stronger")) }
func TestAmneziaVersion2Pair(t *testing.T) { talks(t, AmneziaWG, disguise(t, "stronger-version2")) }

// The disguise is on the wire, and not only taken: WireGuard's first packet, 148 bytes that begin with a 1, isn't seen.
func TestTheDisguiseIsOnTheWire(t *testing.T) {
	for name, c := range map[string]struct {
		k     Kind
		plain bool
	}{"": {WireGuard, true}, "standard": {AmneziaWG, false}, "stronger": {AmneziaWG, false}, "stronger-version2": {AmneziaWG, false}} {
		srv, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		defer srv.Close()
		d := ""
		if name != "" {
			d = disguise(t, name)
		}
		_, inside := start(t, c.k, settings(newKeys(t), newKeys(t), d, 0, srv.LocalAddr().(*net.UDPAddr).Port, "0.0.0.0/0"))
		inside.send(packet("10.9.0.2", "1.1.1.1", "hello"))
		seen, packets := false, 0
		b := make([]byte, 2048)
		srv.SetReadDeadline(time.Now().Add(5 * time.Second))
		for {
			n, err := srv.Read(b)
			if err != nil {
				break
			}
			packets++
			seen = seen || n == 148 && bytes.Equal(b[:4], []byte{1, 0, 0, 0})
			srv.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
		}
		if packets == 0 || seen != c.plain {
			t.Errorf("%q: %d packets, WireGuard's own among them: %v", name, packets, seen)
		}
	}
}

// Every profile that the server writes, with its disguise's lines after the private key as the app puts them there.
func TestGoldenSettingsAreAccepted(t *testing.T) {
	confs, _ := filepath.Glob(golden + "*.conf")
	if len(confs) < 3 {
		t.Fatalf("the profiles aren't there: %v", confs)
	}
	for _, f := range confs {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		name := strings.TrimSuffix(filepath.Base(f), ".conf")
		c, _ := start(t, AmneziaWG, asTheAppDoes(t, string(b), disguise(t, name)))
		// what it took, in its own words
		var took bytes.Buffer
		if err := c.(*tunnel).IpcGetOperation(&took); err != nil {
			t.Fatal(err)
		}
		for _, l := range strings.Fields(strings.ReplaceAll(disguise(t, name), "random_trailers=true", "random_trailers=1")) {
			if !strings.Contains("\n"+took.String(), "\n"+l+"\n") {
				t.Errorf("%s: %s wasn't taken", name, strings.SplitN(l, "=", 2)[0])
			}
		}
		c.Close()
		// and plain WireGuard doesn't take it for its own
		fd, _ := newPair(t)
		if _, err := Start(WireGuard, fd, asTheAppDoes(t, string(b), disguise(t, name)), yes); err != ErrSettings {
			t.Errorf("%s as WireGuard: %v", name, err)
		}
	}
}

// asTheAppDoes is what com.wireguard.config.Config makes of the profile without its disguise, with uapi put in.
func asTheAppDoes(t *testing.T, conf, uapi string) string {
	key := func(s string) string {
		b, err := base64.StdEncoding.DecodeString(s)
		if err != nil || len(b) != 32 {
			t.Fatalf("not a key: %v", err)
		}
		return hex.EncodeToString(b)
	}
	v := map[string]string{}
	for _, l := range strings.Split(conf, "\n") {
		if k, x, ok := strings.Cut(l, " = "); ok {
			v[k] = x
		}
	}
	s := "private_key=" + key(v["PrivateKey"]) + "\n" + uapi + "replace_peers=true\npublic_key=" + key(v["PublicKey"]) + "\n"
	for _, a := range strings.Split(v["AllowedIPs"], ", ") {
		s += "allowed_ip=" + strings.ReplaceAll(a, "::", "0:0:0:0:0:0:0:0") + "\n"
	}
	return s + "endpoint=" + v["Endpoint"] + "\npersistent_keepalive_interval=" + v["PersistentKeepalive"] + "\npreshared_key=" + key(v["PresharedKey"]) + "\n"
}

func TestEveryBindIsProtected(t *testing.T) {
	for _, k := range []Kind{WireGuard, AmneziaWG} {
		// (it has something to send at once: the keepalive)
		srv, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
		if err != nil {
			t.Fatal(err)
		}
		defer srv.Close()
		s := settings(newKeys(t), newKeys(t), "", 0, srv.LocalAddr().(*net.UDPAddr).Port, "0.0.0.0/0") + "persistent_keepalive_interval=25\n"

		quiet := func() bool { // nothing has been sent so far
			srv.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
			_, err := srv.Read(make([]byte, 2048))
			return errors.Is(err, os.ErrDeadlineExceeded)
		}
		var asked []int
		families := map[int]bool{}
		early := false
		answer := true
		protect := func(fd int) bool {
			asked = append(asked, fd)
			a, err := unix.Getsockname(fd)
			if err != nil {
				t.Errorf("%d isn't a socket: %v", fd, err)
			}
			switch a.(type) {
			case *unix.SockaddrInet4:
				families[4] = true
			case *unix.SockaddrInet6:
				families[6] = true
			}
			early = early || !quiet()
			return answer
		}
		fd, _ := newPair(t)
		c, err := Start(k, fd, s, protect)
		if err != nil {
			t.Fatal(err)
		}
		if len(asked) != 2 || !families[4] || !families[6] || early {
			t.Errorf("%v: asked for %v (%v), something sent before: %v", k, asked, families, early)
		}
		if quiet() {
			t.Errorf("%v: it doesn't send anything, so this shows nothing", k)
		}
		for !quiet() {
		}

		asked, families = nil, map[int]bool{}
		if err := c.NetworkChanged(); err != nil {
			t.Fatal(err)
		}
		if len(asked) != 2 || !families[4] || !families[6] {
			t.Errorf("%v: asked for %v (%v) after the network changed", k, asked, families)
		}

		// a no: nothing goes out any more, and the next yes puts it right
		answer = false
		if err := c.NetworkChanged(); err != ErrProtect {
			t.Errorf("%v: %v", k, err)
		}
		if open(asked[len(asked)-1]) {
			t.Errorf("%v: the socket that wasn't protected is still open", k)
		}
		answer = true
		if err := c.NetworkChanged(); err != nil {
			t.Errorf("%v: %v", k, err)
		}
		c.Close()

		answer = false
		fd, _ = newPair(t)
		if _, err := Start(k, fd, s, protect); err != ErrProtect || open(fd) {
			t.Errorf("%v: with a no: %v, tun open: %v", k, err, open(fd))
		}
	}
}

// A bind for a system without IPv6, or without both: the library's own panics then.
type half struct{ four, six bool }

func (h half) PeekLookAtSocketFd4() (int, error) { return peek(44, h.four) }
func (h half) PeekLookAtSocketFd6() (int, error) { return peek(66, h.six) }
func peek(fd int, there bool) (int, error) {
	if !there {
		var c *net.UDPConn
		_, err := c.SyscallConn()
		return -1, err
	}
	return fd, nil
}

func TestASocketThatIsntThere(t *testing.T) {
	for _, c := range []struct {
		bind  any
		n     int // what it said that it opened
		asked string
		want  error
	}{
		{half{true, true}, 2, "[44 66]", nil},
		{half{true, false}, 1, "[44]", nil},
		{half{false, true}, 1, "[66]", nil},
		{half{true, false}, 2, "[]", ErrProtect},
		{half{false, false}, 0, "[]", ErrProtect},
		{awg.NewStdNetBind(), 0, "[]", ErrProtect},
		{awg.NewStdNetBind(), 1, "[]", ErrProtect},
	} {
		asked := []int{}
		err := guard(func(fd int) bool { asked = append(asked, fd); return true }).all(c.bind, 1, c.n)
		if err != c.want || fmt.Sprint(asked) != c.asked {
			t.Errorf("%+v: asked for %v, %v", c, asked, err)
		}
	}
}

func TestCloseIsFinal(t *testing.T) {
	for _, k := range []Kind{WireGuard, AmneziaWG} {
		before := settle(0)
		fd, _ := newPair(t)
		asked := 0
		c, err := Start(k, fd, settings(newKeys(t), newKeys(t), "", 0, freePort(t), "0.0.0.0/0"), func(int) bool { asked++; return true })
		if err != nil {
			t.Fatal(err)
		}
		if err := c.Close(); err != nil || open(fd) {
			t.Fatalf("closed: %v, tun open: %v", err, open(fd))
		}
		// the number is another file's now, which has to stay open
		other, err := unix.FcntlInt(0, unix.F_DUPFD, fd)
		if err != nil || other != fd {
			t.Fatalf("the test needs %d, and got %d (%v)", fd, other, err)
		}
		was := asked
		c.Close()
		runtime.GC()
		runtime.GC()
		time.Sleep(50 * time.Millisecond)
		if !open(fd) {
			t.Errorf("%v: closed twice", k)
		}
		unix.Close(other)
		if _, err := c.Stats(); err != ErrStopped {
			t.Errorf("%v: stats: %v", k, err)
		}
		if err := c.NetworkChanged(); err != ErrStopped || asked != was {
			t.Errorf("%v: another network: %v, asked %d times", k, err, asked-was)
		}
		if after := settle(before); after > before {
			b := make([]byte, 1<<20)
			t.Errorf("%v: %d goroutines before, %d after\n%s", k, before, after, b[:runtime.Stack(b, true)])
		}
	}
}

// settle waits until there are no more goroutines than want, or for five seconds, and says how many there are.
func settle(want int) int {
	n := runtime.NumGoroutine()
	for i := 0; i < 100 && n > want && want > 0; i++ {
		time.Sleep(50 * time.Millisecond)
		n = runtime.NumGoroutine()
	}
	return n
}

// Everything at once, for the race detector.
func TestClosedWhileItIsUsed(t *testing.T) {
	for _, k := range []Kind{WireGuard, AmneziaWG} {
		for range 10 {
			phone, inside, _, _ := pair(t, k, "")
			done := make(chan bool)
			use := func(f func()) {
				go func() {
					for range 20 {
						f()
					}
					done <- true
				}()
			}
			use(func() { phone.Stats() })
			use(func() { phone.NetworkChanged() })
			use(func() { inside.file.Write(packet("10.9.0.2", "1.1.1.1", "x")) })
			use(func() { phone.Close() })
			for range 4 {
				select {
				case <-done:
				case <-time.After(20 * time.Second):
					t.Fatal("it hangs")
				}
			}
			if _, err := phone.Stats(); err != ErrStopped {
				t.Errorf("%v: %v", k, err)
			}
		}
	}
}

// Android takes the tun away when another VPN app is started.
func TestATunThatGoesAway(t *testing.T) {
	for _, k := range []Kind{WireGuard, AmneziaWG} {
		p, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM, 0)
		if err != nil {
			t.Fatal(err)
		}
		fd := p[0]
		c, err := Start(k, fd, settings(newKeys(t), newKeys(t), "", 0, freePort(t), "0.0.0.0/0"), yes)
		if err != nil {
			t.Fatal(err)
		}
		unix.Close(p[1]) // (reading the other end fails from here on, as when the tun is gone)
		for i := 0; ; i++ {
			if _, err = c.Stats(); err != nil || i == 100 {
				break
			}
			time.Sleep(50 * time.Millisecond)
		}
		if err != ErrEnded || open(fd) {
			t.Errorf("%v: %v, tun open: %v", k, err, open(fd))
		}
		if err := c.NetworkChanged(); err != ErrEnded {
			t.Errorf("%v: %v", k, err)
		}
		c.Close()
		if _, err := c.Stats(); err != ErrStopped {
			t.Errorf("%v: %v", k, err)
		}
	}
}

func TestBadSettingsGiveTheCode(t *testing.T) {
	good := settings(newKeys(t), newKeys(t), "", 0, 51820, "0.0.0.0/0")
	without := func(k string) string {
		var s string
		for _, l := range strings.SplitAfter(good, "\n") {
			if !strings.HasPrefix(l, k+"=") {
				s += l
			}
		}
		return s
	}
	with := func(from, to string) string {
		if !strings.Contains(good, from) {
			t.Fatalf("no %q in it", from)
		}
		return strings.Replace(good, from, to, 1)
	}
	strong := func(from, to string) string {
		d := disguise(t, "stronger")
		if !strings.Contains(d, from) {
			t.Fatalf("no %q in it", from)
		}
		return with("replace_peers", strings.Replace(d, from, to, 1)+"replace_peers")
	}
	both := []Kind{WireGuard, AmneziaWG}
	awg := both[1:]
	for name, c := range map[string]struct {
		kinds []Kind
		s     string
		want  Code
	}{
		"nothing":               {both, "", ErrSettings},
		"a profile":             {both, "[Interface]\nPrivateKey = x\n", ErrSettings},
		"no private key":        {both, without("private_key"), ErrSettings},
		"no server":             {both, without("public_key"), ErrSettings},
		"half a key":            {both, with("preshared_key=00", "preshared_key="), ErrSettings},
		"an unknown key":        {both, with("replace_peers", "post_up=reboot\nreplace_peers"), ErrSettings},
		"an empty line":         {both, with("replace_peers", "\nreplace_peers"), ErrSettings},
		"a bad route":           {both, with("0.0.0.0/0", "0.0.0.0/33"), ErrSettings},
		"no address":            {both, without("endpoint"), ErrEndpoint},
		"a name":                {both, with("127.0.0.1:", "vpn.example.org:"), ErrEndpoint},
		"no port":               {both, with(":51820", ""), ErrEndpoint},
		"port 0":                {both, with(":51820", ":0"), ErrEndpoint},
		"overlapping types":     {awg, strong("h2=2", "h2=1-3"), ErrSettings},
		"jmin above jmax":       {awg, strong("jmin=62", "jmin=1000"), ErrSettings},
		"too short for a nonce": {awg, strong("s3=31", "s3=11"), ErrSettings},
		"base64 instead of hex": {awg, strong("header_protection_key=081a", "header_protection_key=CBpY"), ErrSettings},
		"on, as in the profile": {awg, strong("random_trailers=true", "random_trailers=on"), ErrSettings},
	} {
		for _, k := range c.kinds {
			fd, _ := newPair(t)
			got, err := Start(k, fd, c.s, yes)
			if err != c.want || got != nil {
				t.Errorf("%s, %v: %v", name, k, err)
			}
			if open(fd) {
				t.Errorf("%s, %v: the tun is still open", name, k)
			}
			if err != nil && strings.Contains(err.Error(), "=") {
				t.Errorf("%s: says %q", name, err)
			}
		}
	}
	for _, k := range []Kind{0, 4, -1} {
		fd, _ := newPair(t)
		if _, err := Start(k, fd, good, yes); err != ErrKind || open(fd) {
			t.Errorf("kind %d: %v", k, err)
		}
	}
	for _, k := range both {
		if _, err := Start(k, -1, good, yes); err != ErrTun {
			t.Errorf("no tun: %v", err)
		}
		if _, err := Start(k, 3999, good, yes); err != ErrTun {
			t.Errorf("a tun that isn't open: %v", err)
		}
	}
}

func TestCodes(t *testing.T) {
	for c := Code(-1); c >= -9; c-- {
		if c.Error() == "" || CodeOf(fmt.Errorf("x: %w", c)) != c {
			t.Errorf("%d: %q", c, c.Error())
		}
	}
	if CodeOf(nil) != 0 || CodeOf(errors.New("private_key=00")) != ErrOther {
		t.Error("CodeOf")
	}
}
