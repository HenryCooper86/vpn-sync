//go:debug x509usefallbackroots=1

package core

import (
	"bufio"
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	gotls "crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	xcore "github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/infra/conf/serial"
	xtun "github.com/xtls/xray-core/proxy/tun"
	"golang.org/x/sys/unix"
	"google.golang.org/protobuf/proto"
)

// ---- a real Xray as the server, all of it. It's in a process of its own, this program again: what Xray keeps for a whole
// process (who opens sockets, above all) is then the phone's alone.

const serverHere = "VPNSYNC_TEST_XRAY_SERVER"

func TestMain(m *testing.M) {
	if os.Getenv(serverHere) != "" {
		if err := serve(); err != nil {
			fmt.Println("failed:", err)
			os.Exit(1)
		}
		os.Exit(0)
	}
	// (nothing here has to do with the names of the world: whoever looks one up is wrong)
	net.DefaultResolver = &net.Resolver{PreferGo: true, Dial: func(_ context.Context, network, address string) (net.Conn, error) {
		lookups.Add(1)
		return nil, fmt.Errorf("a name was looked up, at %s %s", network, address)
	}}
	// (the site that Reality hides behind has a certificate that the world trusts, as a real one: see cover)
	var der []byte
	coverCert, der = newCertificate()
	c, err := x509.ParseCertificate(der)
	if err != nil {
		panic(err)
	}
	trusted := x509.NewCertPool()
	trusted.AddCert(c)
	x509.SetFallbackRoots(trusted)
	os.Exit(m.Run())
}

var coverCert gotls.Certificate

var lookups atomic.Int64

func serve() error {
	in := bufio.NewReader(os.Stdin)
	line, err := in.ReadString('\n')
	if err != nil {
		return err
	}
	c, err := serial.LoadJSONConfig(strings.NewReader(line))
	if err != nil {
		return err
	}
	s, err := xcore.New(c)
	if err != nil {
		return err
	}
	if err := s.Start(); err != nil {
		return err
	}
	fmt.Println("up")
	io.Copy(io.Discard, in) // (until the test is over, however it ends)
	return s.Close()
}

type remote struct {
	stop func()
}

func newRemote(t *testing.T, config string) remote {
	t.Helper()
	c := exec.Command(os.Args[0])
	c.Env = append(os.Environ(), serverHere+"=1")
	in, err := c.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := c.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	c.Stderr = os.Stderr
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	stop := sync.OnceFunc(func() { in.Close(); c.Wait() })
	t.Cleanup(stop)
	fmt.Fprintln(in, strings.ReplaceAll(config, "\n", " "))
	r := bufio.NewReader(out)
	for {
		l, err := r.ReadString('\n')
		if err != nil {
			t.Fatalf("the server didn't start: %v", err)
		}
		if l == "up\n" {
			break
		}
		t.Log("server: ", l)
	}
	go io.Copy(io.Discard, r)
	return remote{stop}
}

// world is what is beyond the server: whatever address is asked for, it's this. A name server, and an echo.
type world struct {
	port  int
	asked atomic.Int64 // questions
	mute  atomic.Bool  // takes them, and says nothing
	wrong atomic.Bool  // answers another question
	six   atomic.Int64 // what came from the phone's IPv6: it says "six"
}

func newWorld(t *testing.T) *world {
	t.Helper()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	w := &world{port: l.Addr().(*net.TCPAddr).Port}
	u, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: w.port})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close(); u.Close() })
	go func() {
		b := make([]byte, 2048)
		for {
			n, a, err := u.ReadFrom(b)
			if err != nil {
				return
			}
			if bytes.HasPrefix(b[:n], []byte("six")) {
				w.six.Add(1)
			}
			u.WriteTo(b[:n], a)
		}
	}()
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			go w.talk(c)
		}
	}()
	return w
}

func (w *world) talk(c net.Conn) {
	defer c.Close()
	r := bufio.NewReader(c)
	first, err := r.Peek(2)
	if err != nil {
		return
	}
	n := int(binary.BigEndian.Uint16(first))
	if n < 12 || n > 100 { // (not a question)
		if string(first) == "si" {
			w.six.Add(1)
		}
		io.Copy(c, r)
		return
	}
	b := make([]byte, 2+n)
	if _, err := io.ReadFull(r, b); err != nil {
		return
	}
	w.asked.Add(1)
	if w.mute.Load() {
		io.Copy(io.Discard, r)
		return
	}
	b[4] |= 0x80
	if w.wrong.Load() {
		b[3]++
	}
	c.Write(b)
}

// ---- the three types: what the server has, and what the phone gets

const (
	site     = "www.example.com"
	user     = "6e64f4c1-8b0e-4d5c-9d0b-2f1f6a1f0c11"
	password = "a password"
	obfs     = "0123456789abcdef"
)

type kind struct {
	name     string
	server   string // Xray's settings for it, on port %d
	settings func(port int) string
	seen     *atomic.Int64 // who came to the site that Reality hides behind
}

func xraySettingsFor(outbound string) string {
	return `{"log":{"loglevel":"none","access":"none"},
 "stats":{}, "policy":{"system":{"statsInboundUplink":true,"statsInboundDownlink":true}},
 "inbounds":[{"tag":"tun","protocol":"tun","settings":{"name":"tun0","mtu":1500}}],
 "outbounds":[` + outbound + `]}`
}

func newCertificate() (gotls.Certificate, []byte) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		panic(err)
	}
	c := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: site}, DNSNames: []string{site},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), IsCA: true, BasicConstraintsValid: true}
	der, err := x509.CreateCertificate(rand.Reader, c, c, key.Public(), key)
	if err != nil {
		panic(err)
	}
	return gotls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, der
}

// certificate is one as the server makes it for itself, as Xray's settings have it, and its SHA-256.
func certificate() (asJSON, pin string) {
	c, der := newCertificate()
	k, _ := x509.MarshalPKCS8PrivateKey(c.PrivateKey)
	lines := func(what string, b []byte) string {
		j, _ := json.Marshal(strings.Split(strings.TrimSpace(string(pem.EncodeToMemory(&pem.Block{Type: what, Bytes: b}))), "\n"))
		return string(j)
	}
	sum := sha256.Sum256(der)
	return `{"certificate":` + lines("CERTIFICATE", der) + `,"key":` + lines("PRIVATE KEY", k) + `}`, hex.EncodeToString(sum[:])
}

// cover is the site that Reality hides behind, and what a stranger gets to see.
func cover(t *testing.T) (address string, seen *atomic.Int64) {
	t.Helper()
	seen = new(atomic.Int64)
	s := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		seen.Add(1)
		io.WriteString(w, `<a href="/more">hello</a>`)
	}))
	s.TLS = &gotls.Config{Certificates: []gotls.Certificate{coverCert}, MinVersion: gotls.VersionTLS13, NextProtos: []string{"h2", "http/1.1"}}
	s.EnableHTTP2 = true
	s.Config.ErrorLog = log.New(io.Discard, "", 0) // (Reality asks it things, and hangs up)
	s.StartTLS()
	t.Cleanup(s.Close)
	return s.Listener.Addr().String(), seen
}

func realityKey(t *testing.T) (private, public string) {
	k, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return base64.RawURLEncoding.EncodeToString(k.Bytes()), base64.RawURLEncoding.EncodeToString(k.PublicKey().Bytes())
}

func realityTo(port int, public string) string {
	return xraySettingsFor(fmt.Sprintf(`{"tag":"proxy","protocol":"vless",
  "settings":{"address":"127.0.0.1","port":%d,"id":"%s","encryption":"none","flow":"xtls-rprx-vision"},
  "streamSettings":{"network":"tcp","security":"reality",
   "realitySettings":{"serverName":"%s","fingerprint":"chrome","publicKey":"%s","shortId":"0a1b2c3d"}}}`, port, user, site, public))
}

func aReality(t *testing.T) kind {
	private, public := realityKey(t)
	at, seen := cover(t)
	return kind{"Reality", `{"listen":"127.0.0.1","port":%d,"protocol":"vless",
  "settings":{"decryption":"none","clients":[{"id":"` + user + `","flow":"xtls-rprx-vision"}]},
  "streamSettings":{"network":"tcp","security":"reality",
   "realitySettings":{"target":"` + at + `","serverNames":["` + site + `"],"privateKey":"` + private + `","shortIds":["0a1b2c3d"]}}}`,
		func(port int) string { return realityTo(port, public) }, seen}
}

// hysteriaTo is Hysteria2's, with the masks (salamander, udphop) that masks has.
func hysteriaTo(port int, pin, masks string) string {
	if masks != "" {
		masks = `,"finalmask":{"udp":[` + masks + `]}`
	}
	return xraySettingsFor(fmt.Sprintf(`{"tag":"proxy","protocol":"hysteria",
  "settings":{"address":"127.0.0.1","port":%d,"version":2},
  "streamSettings":{"network":"hysteria","security":"tls",
   "tlsSettings":{"serverName":"%s","alpn":["h3"],"pinnedPeerCertSha256":"%s"},
   "hysteriaSettings":{"version":2,"auth":"%s"}%s}}`, port, site, pin, password, masks))
}

const salamanderMask = `{"type":"salamander","settings":{"password":"` + obfs + `"}}`

func hopMask(ports string) string {
	return `{"type":"udphop","settings":{"mode":"intervalLocal,intervalRemote","remotePorts":"` + ports + `","interval":"5"}}`
}

func aHysteria2(t *testing.T, masks string) kind {
	cert, pin := certificate()
	mask := ""
	if masks != "" {
		mask = `,"finalmask":{"udp":[` + masks + `]}`
	}
	return kind{"Hysteria2", `{"listen":"127.0.0.1","port":%d,"protocol":"hysteria","settings":{"version":2,"clients":[{"auth":"` + password + `"}]},
  "streamSettings":{"network":"hysteria","security":"tls","tlsSettings":{"alpn":["h3"],"certificates":[` + cert + `]},
   "hysteriaSettings":{"version":2}` + mask + `}}`,
		func(port int) string { return hysteriaTo(port, pin, masks) }, nil}
}

func shadowsocksTo(port int, keys string) string {
	return xraySettingsFor(fmt.Sprintf(`{"tag":"proxy","protocol":"shadowsocks",
  "settings":{"address":"127.0.0.1","port":%d,"method":"2022-blake3-aes-128-gcm","password":"%s"}}`, port, keys))
}

func aShadowsocks(t *testing.T) kind {
	key := func() string {
		b := make([]byte, 16)
		rand.Read(b)
		return base64.StdEncoding.EncodeToString(b)
	}
	server, device := key(), key()
	return kind{"Shadowsocks", `{"listen":"127.0.0.1","port":%d,"protocol":"shadowsocks",
  "settings":{"method":"2022-blake3-aes-128-gcm","password":"` + server + `","network":"tcp,udp","clients":[{"password":"` + device + `","email":"phone"}]}}`,
		func(port int) string { return shadowsocksTo(port, server+":"+device) }, nil}
}

func kinds(t *testing.T) []kind {
	plain := aHysteria2(t, "")
	plain.name = "Hysteria2 without a disguise"
	return carried(aReality(t), aHysteria2(t, salamanderMask), plain, aShadowsocks(t))
}

// carried is those kinds whose traffic a test may carry: all of them, but under the race detector without Reality.
// Xray's Vision counts a connection's first packets from both directions without a lock (proxy.XtlsFilterTls,
// trafficState.NumberOfPacketToFilter), and the detector says so in about one run of fifteen. That is Xray's own, on
// every client of it, and not ours to mend here; a plain `go test` carries Reality's traffic too, and the checks run both.
// (A Reality server that refuses the key never gets as far as Vision, so those tests stay as they are.)
func carried(ks ...kind) []kind {
	if !raceOn {
		return ks
	}
	return slices.DeleteFunc(ks, func(k kind) bool { return k.name == "Reality" })
}

// serverFor is a real server of that kind, in front of w.
func serverFor(t *testing.T, k kind, w *world) (port int, r remote) {
	t.Helper()
	port = freePort(t)
	return port, newRemote(t, fmt.Sprintf(`{"log":{"loglevel":"none","access":"none"},"inbounds":[`+k.server+`],
 "outbounds":[{"protocol":"freedom","settings":{"redirect":"127.0.0.1:%d","firewall":[{"action":"allow"}]}}]}`, port, w.port))
}

// ---- the phone's side of the tun: a TCP/IP of its own, which looks at the checksums too

type phone struct {
	end
	xtun.Stack
}

type endTun struct{ *os.File }

func (e endTun) Start() error          { return nil }
func (e endTun) Name() (string, error) { return "phone", nil }
func (e endTun) Index() (int, error)   { return 1, nil }
func (e endTun) ReadPacket(b []byte) ([]byte, error) {
	n, err := e.File.Read(b)
	return b[:n], err
}
func (e endTun) WritePacket(header, payload []byte) error {
	_, err := e.File.Write(append(append([]byte{}, header...), payload...))
	return err
}

func roomy(t *testing.T, fds ...int) {
	for _, fd := range fds {
		for _, o := range []int{unix.SO_SNDBUF, unix.SO_RCVBUF} {
			if err := unix.SetsockoptInt(fd, unix.SOL_SOCKET, o, 1<<19); err != nil {
				t.Fatal(err)
			}
		}
	}
}

func newPhone(t *testing.T) (fd int, p phone) {
	t.Helper()
	fd, e := newPair(t)
	roomy(t, fd, int(e.file.Fd()))
	unix.SetNonblock(int(e.file.Fd()), true) // (Fd put it back)
	s, err := xtun.NewStack(context.Background(), xtun.StackOptions{Tun: endTun{e.file}, MTU: 1420, IdleTimeout: time.Minute, Remote: true,
		Addresses: []netip.Addr{netip.MustParseAddr("172.19.0.1"), netip.MustParseAddr("fd00::1")}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	s.Start()
	t.Cleanup(func() { s.Close(); e.file.Close() })
	return fd, phone{e, s}
}

// hasTun says whether the tun is still open, seen from its other end. (Its number says little when others open files at
// the same time, as the servers here do: they get the number as soon as it's free.)
func (p phone) hasTun(t *testing.T) bool {
	t.Helper()
	raw, err := p.file.SyscallConn()
	if err != nil {
		t.Fatal(err)
	}
	var sent error
	if err := raw.Control(func(fd uintptr) { _, sent = unix.Write(int(fd), []byte{0}) }); err != nil {
		t.Fatal(err)
	}
	return sent == nil || sent == unix.EAGAIN || sent == unix.ENOBUFS
}

// echoes sends n bytes to somewhere through the tunnel, over TCP, and reads them again.
func (p phone) echoes(t *testing.T, n int) {
	t.Helper()
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	c, err := p.DialTCP(ctx, netip.MustParseAddrPort("93.184.216.34:80"))
	if err != nil {
		t.Fatalf("no connection: %v", err)
	}
	defer c.Close()
	c.SetDeadline(time.Now().Add(20 * time.Second))
	what := bytes.Repeat([]byte("echo"), n/4)
	go c.Write(what)
	b := make([]byte, len(what))
	if m, err := io.ReadFull(c, b); err != nil || !bytes.Equal(b, what) {
		t.Fatalf("%d of %d bytes came back: %v", m, len(b), err)
	}
}

// echoesUDP is one packet and its echo.
func (p phone) echoesUDP(t *testing.T) {
	t.Helper()
	u, err := p.DialUDP()
	if err != nil {
		t.Fatal(err)
	}
	defer u.Close()
	b := make([]byte, 2048)
	for try := 1; ; try++ { // (UDP may lose one)
		what := fmt.Sprintf("packet %d", try)
		u.WriteTo([]byte(what), &net.UDPAddr{IP: net.IPv4(9, 9, 9, 9), Port: 5353})
		u.SetReadDeadline(time.Now().Add(3 * time.Second))
		n, _, err := u.ReadFrom(b)
		if err == nil && string(b[:n]) == what {
			return
		}
		if try == 5 {
			t.Fatalf("no echo over UDP: %q %v", b[:n], err)
		}
	}
}

func up(t *testing.T, settings string, protect func(int) bool) (*xrayTunnel, int, phone) {
	t.Helper()
	fd, p := newPhone(t)
	c, err := Start(Xray, fd, settings, protect)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	return c.(*xrayTunnel), fd, p
}

func until(t *testing.T, what string, limit time.Duration, f func() bool) {
	t.Helper()
	for end := time.Now().Add(limit); !f(); time.Sleep(10 * time.Millisecond) {
		if time.Now().After(end) {
			t.Fatalf("not within %v: %s", limit, what)
		}
	}
}

func answered(t *testing.T, c Core) int64 {
	t.Helper()
	s, err := c.Stats()
	if err != nil {
		t.Fatal(err)
	}
	return s.Answered
}

// impatient makes the waits short, for one test.
func impatient(t *testing.T, every, each, again time.Duration) {
	q, p, s := quiet, patience, soonest
	quiet, patience, soonest = every, each, again
	t.Cleanup(func() { quiet, patience, soonest = q, p, s })
}

func descriptors() int {
	for range 3 { // (the echo here leaves pipes on Linux, which Go keeps until it collects)
		runtime.GC()
		time.Sleep(20 * time.Millisecond)
	}
	n := 0
	for fd := range 1024 {
		if open(fd) {
			n++
		}
	}
	return n
}

// filesBack waits for at most that many files to be open, and says which are when there are more. What can still be
// open when the tunnel is gone is the test's own: the world's end of each connection, until the server has hung up,
// which is up to a second after the phone has. (Counting the goroutines doesn't wait for that when a few of the test
// before were still there to be counted.)
func filesBack(t *testing.T, before, most int) {
	t.Helper()
	n := descriptors()
	if n > most {
		t.Logf("%d files open when the goroutines were gone, %d before: %s", n, before, openFiles())
	}
	for end := time.Now().Add(5 * time.Second); n > most && time.Now().Before(end); {
		n = descriptors()
	}
	if n > most {
		t.Errorf("%d files before, %d after: %s", before, n, openFiles())
	}
}

// openFiles says what each open file is: a socket's two ends, or what the system calls it where it says.
func openFiles() string {
	end := func(a unix.Sockaddr) string {
		switch a := a.(type) {
		case *unix.SockaddrInet4:
			return netip.AddrPortFrom(netip.AddrFrom4(a.Addr), uint16(a.Port)).String()
		case *unix.SockaddrInet6:
			return netip.AddrPortFrom(netip.AddrFrom16(a.Addr), uint16(a.Port)).String()
		case *unix.SockaddrUnix:
			return "unix:" + a.Name
		}
		return fmt.Sprintf("%T", a)
	}
	var all []string
	for fd := range 1024 {
		if !open(fd) {
			continue
		}
		what := "?"
		if l, err := os.Readlink(fmt.Sprintf("/proc/self/fd/%d", fd)); err == nil {
			what = l
		}
		if a, err := unix.Getsockname(fd); err == nil {
			what = "socket " + end(a)
			if b, err := unix.Getpeername(fd); err == nil {
				what += " to " + end(b)
			}
		}
		all = append(all, fmt.Sprintf("%d %s", fd, what))
	}
	return strings.Join(all, ", ")
}

// ---- the tests

// Each type against a real server: it's said that the server answered before the phone sent anything, TCP and UDP go
// through, are counted, and still do after the network changed. Then nothing of it is left.
func TestXrayAgainstARealServer(t *testing.T) {
	for _, k := range kinds(t) {
		t.Run(k.name, func(t *testing.T) {
			w := newWorld(t)
			port, _ := serverFor(t, k, w)
			var asked atomic.Int64
			fd, p := newPhone(t)
			goroutines, files := settle(0), descriptors()
			began := time.Now()
			c, err := Start(Xray, fd, k.settings(port), func(int) bool { asked.Add(1); return true })
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			if !p.hasTun(t) {
				t.Fatal("the test can't tell whether the tun is open")
			}
			until(t, "the server answers", 15*time.Second, func() bool { return answered(t, c) != 0 })
			s, _ := c.Stats()
			if s.Received != 0 || s.Sent != 0 {
				t.Errorf("the phone sent nothing, and it's %+v", s)
			}
			if at := time.UnixMilli(s.Answered); at.Before(began.Add(-time.Second)) || at.After(time.Now().Add(time.Second)) {
				t.Errorf("it answered at %v", at)
			}
			p.echoes(t, 400_000)
			p.echoesUDP(t)
			s, _ = c.Stats()
			if s.Received < 400_000 || s.Received > 410_000 || s.Sent < 400_000 || s.Sent > 410_000 {
				t.Errorf("400000 bytes each way, and a little: %+v", s)
			}
			for range 2 {
				if err := c.NetworkChanged(); err != nil {
					t.Fatal(err)
				}
				if !open(fd) {
					t.Fatal("the tun is closed")
				}
				p.echoes(t, 40_000)
				p.echoesUDP(t)
			}
			c.Close()
			if p.hasTun(t) {
				t.Error("the tun is still open")
			}
			closed := time.Now()
			if n := settle(goroutines); n > goroutines {
				b := make([]byte, 1<<20)
				t.Errorf("%d goroutines before, %d after\n%s", goroutines, n, b[:runtime.Stack(b, true)])
			}
			t.Logf("gone %v after it was closed", time.Since(closed))
			filesBack(t, files, files-1) // (without the tun, which was among them)
			if n := asked.Load(); n < 3 {
				t.Errorf("protect was asked %d times", n)
			}
			if n := lookups.Load(); n != 0 {
				t.Errorf("%d names were looked up", n)
			}
		})
	}
}

// standIn is a server that is none: it counts who comes, and says nothing.
type standIn struct {
	port    int
	sources atomic.Int64 // sockets that something came from
	bytes   atomic.Int64
	early   atomic.Bool // more of them than protect had been asked about
	asked   *atomic.Int64
	reply   func(b []byte) []byte
}

func (s *standIn) one() {
	if s.sources.Add(1) > s.asked.Load() {
		s.early.Store(true)
	}
}

func newStandIn(t *testing.T, asked *atomic.Int64, reply func(b []byte) []byte) *standIn {
	t.Helper()
	l, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	s := &standIn{port: l.Addr().(*net.TCPAddr).Port, asked: asked, reply: reply}
	u, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: s.port})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close(); u.Close() })
	go func() {
		known := map[string]bool{}
		b := make([]byte, 2048)
		for {
			n, a, err := u.ReadFrom(b)
			if err != nil {
				return
			}
			if !known[a.String()] {
				known[a.String()] = true
				s.one()
			}
			s.bytes.Add(int64(n))
			if s.reply != nil {
				u.WriteTo(s.reply(b[:n]), a)
			}
		}
	}()
	go func() {
		for {
			c, err := l.Accept()
			if err != nil {
				return
			}
			s.one()
			go func() {
				defer c.Close()
				b := make([]byte, 2048)
				for {
					n, err := c.Read(b)
					if err != nil {
						return
					}
					s.bytes.Add(int64(n))
					if s.reply != nil {
						c.Write(s.reply(b[:n]))
					}
				}
			}()
		}
	}()
	return s
}

func settingsOfEach(t *testing.T) map[string]func(port int) string {
	_, public := realityKey(t)
	return map[string]func(int) string{
		"Reality":     func(port int) string { return realityTo(port, public) },
		"Hysteria2":   func(port int) string { return hysteriaTo(port, strings.Repeat("ab", 32), salamanderMask) },
		"Shadowsocks": func(port int) string { return shadowsocksTo(port, "AAAAAAAAAAAAAAAAAAAAAA==:AQEBAQEBAQEBAQEBAQEBAQ==") },
	}
}

// Every socket is protected before a byte is sent on it, or a connection begun; and without protect's yes there is none.
func TestEveryDialIsProtected(t *testing.T) {
	impatient(t, time.Minute, 200*time.Millisecond, 10*time.Millisecond)
	for name, settings := range settingsOfEach(t) {
		t.Run(name, func(t *testing.T) {
			var asked atomic.Int64
			var refuse atomic.Bool
			s := newStandIn(t, &asked, nil)
			var before atomic.Int64
			before.Store(-1)
			c, _, p := up(t, settings(s.port), func(fd int) bool {
				a, err := unix.Getpeername(fd)
				if err == nil {
					t.Errorf("%d is connected already, to %v", fd, a)
				}
				if _, err := unix.GetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_TYPE); err != nil {
					t.Errorf("%d isn't a socket: %v", fd, err)
				}
				time.Sleep(20 * time.Millisecond) // (what would be sent without waiting for the answer would be there by then)
				asked.Add(1)
				return !refuse.Load()
			})
			// the look's own, and those for the phone's TCP and UDP
			until(t, "the server is tried", 10*time.Second, func() bool { return s.sources.Load() > 0 && s.bytes.Load() > 0 })
			go p.DialTCP(t.Context(), netip.MustParseAddrPort("93.184.216.34:80"))
			u, _ := p.DialUDP()
			defer u.Close()
			n := s.sources.Load()
			until(t, "the phone's go there too", 10*time.Second, func() bool {
				u.WriteTo([]byte("x"), &net.UDPAddr{IP: net.IPv4(9, 9, 9, 9), Port: 5353})
				return s.sources.Load() > n+1
			})
			if err := c.NetworkChanged(); err != nil {
				t.Fatal(err)
			}
			n = s.sources.Load()
			until(t, "after the network changed", 10*time.Second, func() bool { return s.sources.Load() > n })
			if s.early.Load() {
				t.Error("a socket was used that protect wasn't asked about")
			}

			// a no, while it is up: whatever is dialled from here on doesn't get out
			refuse.Store(true)
			time.Sleep(600 * time.Millisecond) // (those that had their yes)
			n, was := s.sources.Load(), asked.Load()
			until(t, "it goes on trying", 20*time.Second, func() bool {
				u.WriteTo([]byte("x"), &net.UDPAddr{IP: net.IPv4(9, 9, 9, 9), Port: 5354})
				return asked.Load() > was+3
			})
			if got := s.sources.Load(); got != n {
				t.Errorf("%d sockets were used that protect said no to", got-n)
			}
			// and a change of the network says so
			if err := c.NetworkChanged(); err != ErrProtect {
				t.Errorf("the network changed: %v", err)
			}
			was = asked.Load()
			time.Sleep(300 * time.Millisecond)
			if got := s.sources.Load(); got != n || asked.Load() != was {
				t.Errorf("without a socket, %d were used and %d asked about", got-n, asked.Load()-was)
			}
			if _, err := c.Stats(); err != nil {
				t.Errorf("it's still up, and says %v", err)
			}
			refuse.Store(false)
			if err := c.NetworkChanged(); err != nil {
				t.Errorf("the next change: %v", err)
			}
			until(t, "it's there again", 10*time.Second, func() bool { return s.sources.Load() > n })
			c.Close()

			refuse.Store(true)
			fd, _ := newPhone(t)
			if c, err := Start(Xray, fd, settings(s.port), func(int) bool { return false }); err != ErrProtect || c != nil || open(fd) {
				t.Errorf("a no at the start: %v, tun open: %v", err, open(fd))
			}
			if n := lookups.Load(); n != 0 {
				t.Errorf("%d names were looked up", n)
			}
		})
	}
}

// relay is the server's many ports: whatever comes to one of them goes on to its real one, and back to who sent last, as
// the server's firewall does it for port hopping.
type relay struct {
	from, to int
	mu       sync.Mutex
	sources  map[string]bool
	ports    map[int]bool
}

func newRelay(t *testing.T, server, n int) *relay {
	t.Helper()
	on, err := net.DialUDP("udp4", nil, &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: server})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { on.Close() })
	r := &relay{sources: map[string]bool{}, ports: map[int]bool{}}
	var all []*net.UDPConn
	for start := 20000; len(all) < n; start += n {
		all = all[:0]
		for i := range n {
			c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1), Port: start + i})
			if err != nil {
				for _, c := range all {
					c.Close()
				}
				break
			}
			all = append(all, c)
		}
		r.from, r.to = start, start+n-1
	}
	type way struct {
		c *net.UDPConn
		a net.Addr
	}
	var last atomic.Pointer[way]
	for i, c := range all {
		t.Cleanup(func() { c.Close() })
		go func() {
			b := make([]byte, 2048)
			for {
				n, a, err := c.ReadFrom(b)
				if err != nil {
					return
				}
				r.mu.Lock()
				r.sources[a.String()] = true
				r.ports[i] = true
				r.mu.Unlock()
				last.Store(&way{c, a})
				on.Write(b[:n])
			}
		}()
	}
	go func() {
		b := make([]byte, 2048)
		for {
			n, err := on.Read(b)
			if err != nil {
				return
			}
			if w := last.Load(); w != nil {
				w.c.WriteTo(b[:n], w.a)
			}
		}
	}()
	return r
}

func (r *relay) seen() (sources, ports int) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return len(r.sources), len(r.ports)
}

// Port hopping, with a real server: another port there and another socket here every five seconds, each protected; the
// connection is still the same one. And a hop that protect says no to isn't made: it goes on over the socket it has.
func TestEveryHopIsProtected(t *testing.T) {
	w := newWorld(t)
	k := aHysteria2(t, salamanderMask)
	port, _ := serverFor(t, k, w)
	r := newRelay(t, port, 40)
	ports := fmt.Sprintf("%d-%d", r.from, r.to)
	var asked atomic.Int64
	var refuse atomic.Bool
	settings := strings.Replace(k.settings(r.from), `]}`, `,`+hopMask(ports)+`]}`, 1)
	if !strings.Contains(settings, "udphop") {
		t.Fatal(settings)
	}
	c, _, p := up(t, settings, func(int) bool { asked.Add(1); return !refuse.Load() })
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	one, err := p.DialTCP(ctx, netip.MustParseAddrPort("93.184.216.34:80"))
	if err != nil {
		t.Fatal(err)
	}
	defer one.Close()
	says := func() {
		t.Helper()
		one.SetDeadline(time.Now().Add(15 * time.Second))
		b := make([]byte, 8)
		one.Write([]byte("the same"))
		if _, err := io.ReadFull(one, b); err != nil || string(b) != "the same" {
			t.Fatalf("over the same connection: %q %v", b, err)
		}
	}
	says()
	until(t, "it hops", 30*time.Second, func() bool {
		says()
		time.Sleep(100 * time.Millisecond)
		sources, ports := r.seen()
		if int64(sources) > asked.Load() {
			t.Fatalf("%d sockets, and protect was asked %d times", sources, asked.Load())
		}
		return sources >= 3 && ports >= 2
	})
	refuse.Store(true)
	time.Sleep(200 * time.Millisecond)
	was := asked.Load()
	before, _ := r.seen()
	until(t, "it tries to hop", 15*time.Second, func() bool { says(); time.Sleep(100 * time.Millisecond); return asked.Load() > was })
	says()
	if after, _ := r.seen(); after != before {
		t.Errorf("%d sockets were used that protect said no to", after-before)
	}
	c.Close()
	was = asked.Load()
	time.Sleep(5500 * time.Millisecond)
	if asked.Load() != was {
		t.Error("it hops on after it was closed")
	}
}

// Nothing but the server's own answer is one: not that the tunnel is up, nor that something takes the connection.
func TestSilentServerNeverAnswers(t *testing.T) {
	impatient(t, time.Second, 300*time.Millisecond, 10*time.Millisecond)
	var asked atomic.Int64
	asked.Store(1 << 40)
	never := func(t *testing.T, settings string, tried func() bool) {
		t.Helper()
		c, _, p := up(t, settings, yes)
		go p.DialTCP(t.Context(), netip.MustParseAddrPort("93.184.216.34:80"))
		until(t, "it's tried several times", 20*time.Second, tried)
		time.Sleep(200 * time.Millisecond)
		if s, err := c.Stats(); err != nil || s.Answered != 0 || s.Received != 0 {
			t.Errorf("%+v %v", s, err)
		}
		c.Close()
	}
	after := func(d time.Duration) func() bool {
		end := time.Now().Add(d)
		return func() bool { return time.Now().After(end) }
	}
	for name, settings := range settingsOfEach(t) {
		t.Run(name+", nobody there", func(t *testing.T) { never(t, settings(freePort(t)), after(1500*time.Millisecond)) })
		t.Run(name+", silent", func(t *testing.T) {
			s := newStandIn(t, &asked, nil)
			never(t, settings(s.port), func() bool { return s.sources.Load() > 2 })
		})
		t.Run(name+", says it all again", func(t *testing.T) {
			s := newStandIn(t, &asked, func(b []byte) []byte { return b })
			never(t, settings(s.port), func() bool { return s.sources.Load() > 2 })
		})
	}
	w := newWorld(t)
	t.Run("Reality, only the site it hides behind", func(t *testing.T) {
		at, seen := cover(t)
		_, port, _ := net.SplitHostPort(at)
		n, _ := strconv.Atoi(port)
		_, public := realityKey(t)
		never(t, realityTo(n, public), func() bool { return seen.Load() > 2 })
	})
	t.Run("Reality, a real server with another key", func(t *testing.T) {
		k := aReality(t)
		port, _ := serverFor(t, k, w)
		_, public := realityKey(t)
		never(t, realityTo(port, public), func() bool { return k.seen.Load() > 2 })
	})
	t.Run("Hysteria2, a real server with another certificate", func(t *testing.T) {
		port, _ := serverFor(t, aHysteria2(t, salamanderMask), w)
		never(t, hysteriaTo(port, strings.Repeat("ab", 32), salamanderMask), after(2*time.Second))
	})
	t.Run("Shadowsocks, a real server with other keys", func(t *testing.T) {
		port, _ := serverFor(t, aShadowsocks(t), w)
		never(t, shadowsocksTo(port, "AAAAAAAAAAAAAAAAAAAAAA==:AQEBAQEBAQEBAQEBAQEBAQ=="), after(2*time.Second))
	})
	if n := w.asked.Load(); n != 0 {
		t.Errorf("%d questions came through where none could", n)
	}
	for _, k := range carried(aReality(t), aHysteria2(t, salamanderMask), aShadowsocks(t)) {
		t.Run(k.name+", a real server with no way out", func(t *testing.T) {
			w := newWorld(t)
			w.mute.Store(true)
			port, _ := serverFor(t, k, w)
			never(t, k.settings(port), func() bool { return w.asked.Load() > 2 })
			w.wrong.Store(true)
			w.mute.Store(false)
			n := w.asked.Load()
			never(t, k.settings(port), func() bool { return w.asked.Load() > n+2 })
		})
	}
}

// Who has traffic isn't asked anything; who has none is, now and then; and a server that went away is noticed.
func TestItIsOnlyAskedWhenItIsQuiet(t *testing.T) {
	impatient(t, 700*time.Millisecond, time.Second, 50*time.Millisecond)
	w := newWorld(t)
	k := aShadowsocks(t)
	port, r := serverFor(t, k, w)
	c, _, p := up(t, k.settings(port), yes)
	until(t, "the first question", 10*time.Second, func() bool { return w.asked.Load() == 1 && answered(t, c) != 0 })
	ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
	defer cancel()
	one, err := p.DialTCP(ctx, netip.MustParseAddrPort("93.184.216.34:80"))
	if err != nil {
		t.Fatal(err)
	}
	defer one.Close()
	b := make([]byte, 4)
	for end := time.Now().Add(2500 * time.Millisecond); time.Now().Before(end); time.Sleep(100 * time.Millisecond) {
		one.Write([]byte("echo"))
		if _, err := io.ReadFull(one, b); err != nil {
			t.Fatal(err)
		}
		if ago := time.Since(time.UnixMilli(answered(t, c))); ago > 500*time.Millisecond {
			t.Errorf("with traffic, it answered %v ago", ago)
		}
	}
	if n := w.asked.Load(); n != 1 {
		t.Errorf("with traffic it was asked %d times", n-1)
	}
	last := answered(t, c)
	until(t, "a question when it's quiet", 5*time.Second, func() bool { return w.asked.Load() > 1 && answered(t, c) > last })
	r.stop()
	time.Sleep(300 * time.Millisecond)
	last = answered(t, c)
	time.Sleep(2 * time.Second)
	if got := answered(t, c); got != last {
		t.Errorf("the server is gone, and answered %v later", time.Duration(got-last)*time.Millisecond)
	}
}

// The tun stays while Xray is started again and again, with traffic and everything; what the phone had open is told.
func TestRestartKeepsTheTun(t *testing.T) {
	w := newWorld(t)
	k := carried(aReality(t), aShadowsocks(t))[0]
	port, _ := serverFor(t, k, w)
	c, fd, p := up(t, k.settings(port), yes)
	p.echoes(t, 40_000)
	n := settle(0)
	for range 20 {
		ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
		one, err := p.DialTCP(ctx, netip.MustParseAddrPort("93.184.216.34:80"))
		if err != nil {
			t.Fatal(err)
		}
		if err := c.NetworkChanged(); err != nil || !open(fd) {
			t.Fatalf("%v, tun open: %v", err, open(fd))
		}
		one.SetReadDeadline(time.Now().Add(10 * time.Second))
		if _, err := one.Read(make([]byte, 1)); err == nil || os.IsTimeout(err) {
			t.Errorf("a connection from before isn't told: %v", err)
		}
		one.Close()
		cancel()
	}
	p.echoes(t, 40_000)
	if m := settle(n + 5); m > n+5 {
		t.Errorf("%d goroutines before, %d after", n, m)
	}
	s, err := c.Stats()
	if err != nil || s.Received < 80_000 {
		t.Errorf("what was counted before is lost: %+v %v", s, err)
	}
}

func TestXrayCloseIsFinal(t *testing.T) {
	impatient(t, time.Minute, 300*time.Millisecond, 10*time.Millisecond)
	at, seen := cover(t)
	_, coverPort, _ := net.SplitHostPort(at)
	site, _ := strconv.Atoi(coverPort)
	each := settingsOfEach(t)
	each["Reality, a stranger's site"] = func(int) string { _, public := realityKey(t); return realityTo(site, public) }
	for name, settings := range each {
		t.Run(name, func(t *testing.T) {
			var asked atomic.Int64
			s := newStandIn(t, new(atomic.Int64), nil)
			before, files := settle(0), descriptors()
			p, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_DGRAM, 0)
			if err != nil {
				t.Fatal(err)
			}
			defer unix.Close(p[1])
			fd := p[0]
			c, err := Start(Xray, fd, settings(s.port), func(int) bool { asked.Add(1); return true })
			if err != nil {
				t.Fatal(err)
			}
			n := seen.Load()
			until(t, "it dials", 10*time.Second, func() bool { return s.sources.Load() > 0 || seen.Load() > n+1 })
			if err := c.Close(); err != nil || open(fd) {
				t.Fatalf("closed: %v, tun open: %v", err, open(fd))
			}
			// the number is another file's now, which has to stay open
			other, err := unix.FcntlInt(0, unix.F_DUPFD, fd)
			if err != nil || other != fd {
				t.Fatalf("the test needs %d, and got %d (%v)", fd, other, err)
			}
			was := asked.Load()
			c.Close()
			c.(*xrayTunnel).end()
			runtime.GC()
			runtime.GC()
			time.Sleep(300 * time.Millisecond)
			if !open(fd) {
				t.Error("closed twice")
			}
			unix.Close(other)
			if _, err := c.Stats(); err != ErrStopped {
				t.Errorf("stats: %v", err)
			}
			if err := c.NetworkChanged(); err != ErrStopped {
				t.Errorf("another network: %v", err)
			}
			if asked.Load() != was {
				t.Errorf("protect was asked %d times after it", asked.Load()-was)
			}
			if after := settle(before + 2); after > before+2 { // (the stand-in's own two or so)
				b := make([]byte, 1<<20)
				t.Errorf("%d goroutines before, %d after\n%s", before, after, b[:runtime.Stack(b, true)])
			}
			filesBack(t, files, files+3)
			// and a socket that comes too late gets no yes
			if err := outside.control("tcp4", "", nil); err != ErrStopped {
				t.Errorf("a late one: %v", err)
			}
		})
	}
}

// Xray never closes what it opened to a stranger's site: with a server that has new keys the device's apps would open one
// after the other for as long as the tunnel is up.
func TestAStrangersSiteIsNotKeptOpen(t *testing.T) {
	impatient(t, time.Minute, 200*time.Millisecond, 10*time.Millisecond)
	was := lookAround.Swap(int64(300 * time.Millisecond))
	t.Cleanup(func() { lookAround.Store(was) })
	at, seen := cover(t)
	_, port, _ := net.SplitHostPort(at)
	site, _ := strconv.Atoi(port)
	_, public := realityKey(t)
	x, _, _ := up(t, realityTo(site, public), yes)
	until(t, "the site is looked at more than once", 10*time.Second, func() bool { return seen.Load() > 2 })
	until(t, "none is open for a moment", 20*time.Second, func() bool {
		outside.keep.Lock()
		defer outside.keep.Unlock()
		return !slices.ContainsFunc(outside.kept, func(c net.Conn) bool { return !isClosed(c) })
	})
	if answered(t, x) != 0 {
		t.Error("a stranger answered")
	}
}

// Everything at once, for the race detector.
func TestXrayClosedWhileItIsUsed(t *testing.T) {
	w := newWorld(t)
	for _, k := range carried(aReality(t), aHysteria2(t, salamanderMask), aShadowsocks(t)) {
		port, _ := serverFor(t, k, w)
		for i := range 5 {
			fd, p := newPhone(t)
			c, err := Start(Xray, fd, k.settings(port), yes)
			if err != nil {
				t.Fatal(err)
			}
			var all sync.WaitGroup
			use := func(n int, f func()) {
				all.Go(func() {
					for range n {
						f()
					}
				})
			}
			use(1000, func() { c.Stats() })
			use(5, func() { c.NetworkChanged() })
			for range 5 {
				all.Go(func() {
					ctx, cancel := context.WithTimeout(t.Context(), time.Second)
					defer cancel()
					if c, err := p.DialTCP(ctx, netip.MustParseAddrPort("93.184.216.34:80")); err == nil {
						c.Write(make([]byte, 5000))
						c.Close()
					}
				})
			}
			time.Sleep(time.Duration(i) * 20 * time.Millisecond)
			use(2, func() { c.Close() })
			done := make(chan bool)
			go func() { all.Wait(); close(done) }()
			select {
			case <-done:
			case <-time.After(30 * time.Second):
				b := make([]byte, 1<<20)
				t.Fatalf("it hangs\n%s", b[:runtime.Stack(b, true)])
			}
			if _, err := c.Stats(); err != ErrStopped || p.hasTun(t) {
				t.Errorf("%s: %v, tun open: %v", k.name, err, p.hasTun(t))
			}
		}
	}
}

func TestATunThatGoesAwayFromXray(t *testing.T) {
	p, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM, 0)
	if err != nil {
		t.Fatal(err)
	}
	c, err := Start(Xray, p[0], shadowsocksTo(freePort(t), "AAAAAAAAAAAAAAAAAAAAAA==:AQEBAQEBAQEBAQEBAQEBAQ=="), yes)
	if err != nil {
		t.Fatal(err)
	}
	unix.Close(p[1])
	until(t, "it ends", 5*time.Second, func() bool { _, err = c.Stats(); return err != nil })
	if err != ErrEnded || open(p[0]) {
		t.Errorf("%v, tun open: %v", err, open(p[0]))
	}
	if err := c.NetworkChanged(); err != ErrEnded {
		t.Error(err)
	}
	c.Close()
	if _, err := c.Stats(); err != ErrStopped {
		t.Error(err)
	}
}

// One at a time, for Xray itself keeps its sockets for the whole process. The holder sees to it; this is for who else.
func TestOnlyOneXray(t *testing.T) {
	settings := shadowsocksTo(freePort(t), "AAAAAAAAAAAAAAAAAAAAAA==:AQEBAQEBAQEBAQEBAQEBAQ==")
	c, _, _ := up(t, settings, yes)
	fd, p := newPhone(t)
	if _, err := Start(Xray, fd, settings, yes); err != ErrBusy || p.hasTun(t) {
		t.Errorf("%v, tun open: %v", err, p.hasTun(t))
	}
	if _, err := c.Stats(); err != nil {
		t.Errorf("the first one: %v", err)
	}
	c.Close()
	up(t, settings, yes)
}

// ---- the settings

// What Xray gets from here is what its own reader makes of the same settings.
func TestSettingsAreAsXrayReadsThem(t *testing.T) {
	each := settingsOfEach(t)
	pin := strings.Repeat("ab", 32)
	each["Hysteria2, plain"] = func(port int) string { return hysteriaTo(port, pin, "") }
	each["Hysteria2, hopping"] = func(port int) string {
		return hysteriaTo(port, pin, salamanderMask+","+strings.Replace(hopMask("20000-20199,443"), `"5"`, `"10-30"`, 1))
	}
	each["over IPv6"] = func(port int) string {
		return strings.Replace(hysteriaTo(port, pin, ""), "127.0.0.1", "2001:db8::7", 1)
	}
	for name, settings := range each {
		got, err := readXray(settings(4433))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		want, err := serial.LoadJSONConfig(strings.NewReader(settings(4433)))
		if err != nil {
			t.Fatalf("%s: Xray itself: %v", name, err)
		}
		if len(want.Outbound) != 1 {
			t.Fatal(want)
		}
		// (as the messages that are in them: the same one can be written in more than one way)
		same := func(a, b interface{ GetInstance() (proto.Message, error) }) {
			t.Helper()
			x, err := a.GetInstance()
			y, bad := b.GetInstance()
			if err != nil || bad != nil || !proto.Equal(x, y) {
				t.Errorf("%s: %v\nis\n%v\nand Xray makes\n%v", name, err, x, y)
			}
		}
		same(got.server.ProxySettings, want.Outbound[0].ProxySettings)
		same(got.server.SenderSettings, want.Outbound[0].SenderSettings)
		if got.server.Tag != want.Outbound[0].Tag || got.mtu != 1500 {
			t.Errorf("%s: %+v", name, got)
		}
	}
}

// The apps' settings for a server's link (XrayConfig.kt makes these files, and its test holds it to them) are taken here,
// and by everything that they are given to: what the apps write and what is read here is written down twice.
func TestGoldenConfigsLoad(t *testing.T) {
	files, err := filepath.Glob("../testdata/xray/*.json")
	if err != nil || len(files) < 5 {
		t.Fatalf("%d files: %v", len(files), err)
	}
	for _, f := range files {
		b, err := os.ReadFile(f)
		if err != nil {
			t.Fatal(err)
		}
		at, err := os.ReadFile(strings.TrimSuffix(f, ".json") + ".address")
		if err != nil {
			t.Fatal(err)
		}
		address := `"` + strings.TrimSpace(string(at)) + `"`
		if strings.Count(string(b), address) != 1 {
			t.Fatalf("%s: %s isn't in it once", f, address)
		}
		// (IPv6 as the apps write it, without brackets)
		for _, address6 := range []string{address, `"2001:db8:0:0:0:0:0:7"`} {
			s, err := readXray(strings.Replace(string(b), address, address6, 1))
			if err != nil {
				t.Errorf("%s, %s: %v", f, address6, err)
				continue
			}
			if s.mtu != 1500 {
				t.Errorf("%s: MTU %d", f, s.mtu)
			}
			fd, _ := newPair(t)
			tun := os.NewFile(uintptr(fd), "tun")
			i, err := newInstance(&runTun{file: tun, done: make(chan struct{})}, s, new(counter), new(counter))
			if err != nil {
				t.Errorf("%s, %s: %v", f, address6, err)
			} else {
				i.close()
			}
			tun.Close()
		}
	}
}

// The README's examples are what is taken.
func TestSettingsOfTheReadme(t *testing.T) {
	b, err := os.ReadFile("../README.md")
	if err != nil {
		t.Skip("no README here: ", err) // (the tests alone, in a container)
	}
	s := string(b)
	for _, r := range [][2]string{{`"publicKey": "…"`, `"publicKey": "` + strings.Repeat("A", 43) + `"`},
		{`"pinnedPeerCertSha256": "…"`, `"pinnedPeerCertSha256": "` + strings.Repeat("ab", 32) + `"`},
		{`"password": "…"`, `"password": "a password"`}, {"SERVERKEY:USERKEY", "AAAAAAAAAAAAAAAAAAAAAA==:AQEBAQEBAQEBAQEBAQEBAQ=="}} {
		if !strings.Contains(s, r[0]) {
			t.Errorf("no %s", r[0])
		}
		s = strings.ReplaceAll(s, r[0], r[1])
	}
	blocks := strings.Split(s, "```json\n")[1:]
	if len(blocks) != 3 {
		t.Fatalf("%d examples", len(blocks))
	}
	for i, b := range blocks {
		b, _, _ = strings.Cut(b, "```")
		if i > 0 { // (only the outbound)
			b = xraySettingsFor(b)
		}
		if _, err := readXray(b); err != nil {
			t.Errorf("example %d: %v", i+1, err)
		}
	}
}

// Nothing that could open a port, read or write a file, look up a name or leave the VPN gets as far as Xray.
func TestHostileConfigIsRefused(t *testing.T) {
	each := settingsOfEach(t)
	reality, hysteria, shadowsocks := each["Reality"](443), each["Hysteria2"](443), each["Shadowsocks"](443)
	pin := strings.Repeat("ab", 32)
	hopping := func(settings string) string { return hysteriaTo(443, pin, settings) }
	in := `{"tag":"tun","protocol":"tun","settings":{"name":"tun0","mtu":1500}}`
	with := func(s, from, to string) string {
		if strings.Count(s, from) != 1 {
			t.Fatalf("%q isn't in it once", from)
		}
		return strings.Replace(s, from, to, 1)
	}
	port := freePort(t)
	marker := t.TempDir() + "/written"
	for name, c := range map[string]struct {
		s    string
		want Code
	}{
		"nothing":               {"", ErrSettings},
		"no JSON":               {"private_key=00", ErrSettings},
		"null":                  {"null", ErrSettings},
		"a list":                {"[]", ErrSettings},
		"empty":                 {"{}", ErrSettings},
		"something after it":    {reality + "{}", ErrSettings},
		"cut off":               {reality[:len(reality)-1], ErrSettings},
		"a comment":             {"// x\n" + reality, ErrSettings},
		"too long":              {reality + strings.Repeat(" ", 1<<16), ErrSettings},
		"no inbound":            {with(reality, in, ``), ErrSettings},
		"two tuns":              {with(reality, in, in+","+in), ErrSettings},
		"a port to listen on":   {with(reality, in, fmt.Sprintf(`{"tag":"tun","protocol":"socks","listen":"127.0.0.1","port":%d}`, port)), ErrSettings},
		"one more to listen on": {with(reality, in, in+fmt.Sprintf(`,{"tag":"in","protocol":"socks","listen":"127.0.0.1","port":%d}`, port)), ErrSettings},
		"a tun that listens":    {with(reality, `"protocol":"tun",`, fmt.Sprintf(`"protocol":"tun","listen":"127.0.0.1","port":%d,`, port)), ErrSettings},
		"a tun with sniffing":   {with(reality, `"protocol":"tun",`, `"protocol":"tun","sniffing":{"enabled":true},`), ErrSettings},
		"a tun without a name":  {with(reality, `"name":"tun0",`, ``), ErrSettings},
		"a tun that routes":     {with(reality, `"mtu":1500`, `"mtu":1500,"autoSystemRoutingTable":["0.0.0.0/0"]`), ErrSettings},
		"a tun with a way out":  {with(reality, `"mtu":1500`, `"mtu":1500,"autoOutboundsInterface":"wlan0"`), ErrSettings},
		"an MTU of nothing":     {with(reality, `"mtu":1500`, `"mtu":0`), ErrSettings},
		"an MTU below 0":        {with(reality, `"mtu":1500`, `"mtu":-1500`), ErrSettings},
		"an MTU too large":      {with(reality, `"mtu":1500`, `"mtu":70000`), ErrSettings},
		"an API":                {with(reality, `"stats":{}`, `"stats":{},"api":{"tag":"api","services":["HandlerService"]}`), ErrSettings},
		"metrics":               {with(reality, `"stats":{}`, fmt.Sprintf(`"stats":{},"metrics":{"tag":"m","listen":"127.0.0.1:%d"}`, port)), ErrSettings},
		"names to look up":      {with(reality, `"stats":{}`, `"stats":{},"dns":{"servers":["https://1.1.1.1/dns-query"]}`), ErrSettings},
		"rules":                 {with(reality, `"stats":{}`, `"stats":{},"routing":{"rules":[{"domain":["geosite:cn"],"outboundTag":"direct"}]}`), ErrSettings},
		"geo files":             {with(reality, `"stats":{}`, `"stats":{},"geodata":{"assets":[]}`), ErrSettings},
		"an environment":        {with(reality, `"stats":{}`, `"stats":{},"env":{"xray.location.asset":"/"}`), ErrSettings},
		"a log in a file":       {with(reality, `"access":"none"`, `"access":"`+marker+`"`), ErrSettings},
		"errors in a file":      {with(reality, `"access":"none"`, `"error":"`+marker+`"`), ErrSettings},
		"a log at all":          {with(reality, `"loglevel":"none"`, `"loglevel":"debug"`), ErrSettings},
		"no server":             {xraySettingsFor(``), ErrSettings},
		"straight out":          {xraySettingsFor(`{"tag":"proxy","protocol":"freedom"}`), ErrSettings},
		"straight out as well":  {with(reality, `"outbounds":[`, `"outbounds":[{"tag":"direct","protocol":"freedom"},`), ErrSettings},
		"two servers":           {with(shadowsocks, `"outbounds":[`, `"outbounds":[`+shadowsocks[strings.Index(shadowsocks, `{"tag":"proxy"`):len(shadowsocks)-2]+`,`), ErrSettings},
		"another protocol":      {with(reality, `"vless"`, `"trojan"`), ErrSettings},
		"written otherwise":     {with(reality, `"vless"`, `"VLESS"`), ErrSettings},
		"through another":       {with(reality, `"protocol":"vless",`, `"protocol":"vless","proxySettings":{"tag":"x"},`), ErrSettings},
		"from an address":       {with(reality, `"protocol":"vless",`, `"protocol":"vless","sendThrough":"10.0.0.1",`), ErrSettings},
		"names in the tunnel":   {with(reality, `"protocol":"vless",`, `"protocol":"vless","targetStrategy":"ForceIP",`), ErrSettings},
		"many in one":           {with(reality, `"protocol":"vless",`, `"protocol":"vless","mux":{"enabled":true},`), ErrSettings},

		"a name":               {with(reality, `"127.0.0.1"`, `"vpn.example.org"`), ErrEndpoint},
		"no address":           {with(reality, `"address":"127.0.0.1",`, ``), ErrEndpoint},
		"no port":              {with(reality, `"port":443,`, ``), ErrEndpoint},
		"any address":          {with(hysteria, `"127.0.0.1"`, `"0.0.0.0"`), ErrEndpoint},
		"many addresses":       {with(shadowsocks, `"127.0.0.1"`, `"ff02::1"`), ErrEndpoint},
		"any address as IPv6":  {with(hysteria, `"127.0.0.1"`, `"::ffff:0.0.0.0"`), ErrEndpoint},
		"many, as IPv6":        {with(shadowsocks, `"127.0.0.1"`, `"::ffff:224.0.0.1"`), ErrEndpoint},
		"on an interface":      {with(shadowsocks, `"127.0.0.1"`, `"fe80::1%wlan0"`), ErrEndpoint},
		"a file as an address": {with(reality, `"127.0.0.1"`, `"/dev/log"`), ErrEndpoint},
		"a port too high":      {with(reality, `"port":443`, `"port":70000`), ErrSettings},

		"VLESS without encryption's no": {with(reality, `"encryption":"none",`, ``), ErrSettings},
		"VLESS without Vision":          {with(reality, `,"flow":"xtls-rprx-vision"`, ``), ErrSettings},
		"VLESS the other way round":     {with(reality, `"encryption":"none"`, `"encryption":"none","reverse":{"tag":"r"}`), ErrSettings},
		"VLESS with no ID":              {with(reality, user, "phone"), ErrSettings},
		"VLESS in the open":             {with(reality, `"security":"reality"`, `"security":"none"`), ErrSettings},
		"VLESS over XHTTP":              {with(reality, `"network":"tcp"`, `"network":"xhttp"`), ErrSettings},
		"a socket's options":            {with(reality, `"network":"tcp",`, `"network":"tcp","sockopt":{"dialerProxy":"x"},`), ErrSettings},
		"Reality's own output":          {with(reality, `"fingerprint"`, `"show":true,"fingerprint"`), ErrSettings},
		"Reality's keys in a file":      {with(reality, `"fingerprint"`, `"masterKeyLog":"`+marker+`","fingerprint"`), ErrSettings},
		"Reality as a server":           {with(reality, `"fingerprint"`, `"target":"127.0.0.1:80","fingerprint"`), ErrSettings},
		"Reality as Go":                 {with(reality, `"chrome"`, `"HelloGolang"`), ErrSettings},
		"Reality as nobody":             {with(reality, `"chrome"`, `"netscape"`), ErrSettings},
		"Reality for no site":           {with(reality, site, ""), ErrSettings},
		"Reality for a stranger site":   {with(reality, site, "fromMitm"), ErrSettings},
		"Reality with half a key":       {with(reality, `"publicKey":"`, `"publicKey":"AAAA`), ErrSettings},
		"Reality with an odd ID":        {with(reality, `"0a1b2c3d"`, `"0a1b2c3"`), ErrSettings},
		"Reality with a long ID":        {with(reality, `"0a1b2c3d"`, `"0a1b2c3d0a1b2c3d0a"`), ErrSettings},

		"Hysteria2 without the pin":        {with(hysteria, `,"pinnedPeerCertSha256":"`+pin+`"`, ``), ErrSettings},
		"Hysteria2 with an empty pin":      {with(hysteria, pin, ``), ErrSettings},
		"Hysteria2 with half a pin":        {with(hysteria, pin, pin[:32]), ErrSettings},
		"Hysteria2 unchecked":              {with(hysteria, `"alpn"`, `"allowInsecure":true,"alpn"`), ErrSettings},
		"Hysteria2 with its keys in files": {with(hysteria, `"alpn"`, `"certificates":[{"certificateFile":"/etc/hosts","keyFile":"/etc/hosts"}],"alpn"`), ErrSettings},
		"Hysteria2 with keys written down": {with(hysteria, `"alpn"`, `"masterKeyLog":"`+marker+`","alpn"`), ErrSettings},
		"Hysteria2 that looks up ECH":      {with(hysteria, `"alpn"`, `"echConfigList":"https://1.1.1.1/dns-query","alpn"`), ErrSettings},
		"Hysteria2 as a site from a file":  {with(hysteria, `"auth":"`+password+`"`, `"auth":"x","masquerade":{"type":"file","dir":"/"}`), ErrSettings},
		"Hysteria2 of the first kind":      {with(hysteria, `"port":443,"version":2`, `"port":443,"version":1`), ErrSettings},
		"Hysteria2 without a password":     {with(hysteria, `"auth":"`+password+`"`, `"auth":""`), ErrSettings},
		"Hysteria2 in the open":            {with(hysteria, `"security":"tls"`, `"security":"none"`), ErrSettings},
		"a mask that is none":              {hopping(`{"type":"noise","settings":{}}`), ErrSettings},
		"a mask with a file":               {hopping(`{"type":"header-custom","settings":{}}`), ErrSettings},
		"a mask twice":                     {hopping(salamanderMask + "," + salamanderMask), ErrSettings},
		"a short mask":                     {hopping(`{"type":"salamander","settings":{"password":"abc"}}`), ErrSettings},
		"a mask over TCP":                  {with(hysteria, `"finalmask":{`, `"finalmask":{"tcp":[],`), ErrSettings},
		"hopping, then the disguise":       {hopping(hopMask("1-2") + "," + salamanderMask), ErrSettings},
		"hopping elsewhere":                {hopping(with(hopMask("1-2"), `"interval"`, `"remoteIPs":["10.0.0.0/8"],"interval"`)), ErrSettings},
		"hopping all the time":             {hopping(with(hopMask("1-2"), `"5"`, `"1"`)), ErrSettings},
		"hopping never":                    {hopping(with(hopMask("1-2"), `"5"`, `"0"`)), ErrSettings},
		"hopping backwards":                {hopping(hopMask("20-10")), ErrSettings},
		"hopping to port 0":                {hopping(hopMask("0-10")), ErrSettings},
		"hopping nowhere":                  {hopping(hopMask("")), ErrSettings},
		"hopping everywhere, often":        {hopping(hopMask(strings.Repeat("1-65535,", 50) + "1")), ErrSettings},

		"Shadowsocks with one key":    {with(shadowsocks, `==:AQEB`, `==`), ErrSettings},
		"Shadowsocks without a key":   {with(shadowsocks, `"AAAAAAAAAAAAAAAAAAAAAA==:AQEBAQEBAQEBAQEBAQEBAQ=="`, `""`), ErrSettings},
		"Shadowsocks in the open":     {with(shadowsocks, `2022-blake3-aes-128-gcm`, `none`), ErrSettings},
		"Shadowsocks of the old kind": {with(shadowsocks, `2022-blake3-aes-128-gcm`, `aes-128-gcm`), ErrSettings},
		"Shadowsocks over something":  {with(shadowsocks, `"protocol":"shadowsocks",`, `"protocol":"shadowsocks","streamSettings":{"network":"tcp"},`), ErrSettings},
	} {
		fd, _ := newPair(t)
		asked := false
		got, err := Start(Xray, fd, c.s, func(int) bool { asked = true; return true })
		if err != c.want || got != nil {
			t.Errorf("%s: %v", name, err)
			if got != nil {
				got.Close()
			}
		}
		if open(fd) || asked {
			t.Errorf("%s: the tun is open: %v, asked for a socket: %v", name, open(fd), asked)
		}
	}
	if _, err := os.Stat(marker); err == nil {
		t.Error("it wrote a file")
	}
	if c, err := net.Dial("tcp4", fmt.Sprintf("127.0.0.1:%d", port)); err == nil {
		c.Close()
		t.Error("it listens")
	}
	// and what they are all made from is taken
	for name, s := range map[string]string{"Reality": reality, "Hysteria2": hysteria, "Shadowsocks": shadowsocks, "hopping": hopping(salamanderMask + "," + hopMask("20000-20199")),
		"no more than needed": strings.Replace(shadowsocks, `"log":{"loglevel":"none","access":"none"},
 "stats":{}, "policy":{"system":{"statsInboundUplink":true,"statsInboundDownlink":true}},`, "", 1)} {
		if _, err := readXray(s); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestXrayWithoutATun(t *testing.T) {
	good := settingsOfEach(t)["Shadowsocks"](443)
	for _, fd := range []int{-1, 3999} {
		if _, err := Start(Xray, fd, good, yes); err != ErrTun {
			t.Errorf("%d: %v", fd, err)
		}
	}
	if runtime.GOOS != "linux" {
		return
	}
	// a file that Linux can't wait for: a read there wouldn't end
	f, err := os.Create(t.TempDir() + "/file")
	if err != nil {
		t.Fatal(err)
	}
	fd, _ := unix.Dup(int(f.Fd()))
	f.Close()
	if c, err := Start(Xray, fd, good, yes); err != ErrTun || open(fd) {
		t.Errorf("a file: %v %v, open: %v", c, err, open(fd))
	}
}
