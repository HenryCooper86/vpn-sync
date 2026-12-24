package main

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"io"
	"net"
	"net/netip"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/crypto/curve25519"
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const file = `[Interface]
PrivateKey = AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=
Address = 10.80.77.2/32
MTU = 1380

[Peer]
PublicKey = AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=
PresharedKey = AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=
Endpoint = vpn.example.com:51822
AllowedIPs = 10.80.77.1/32
PersistentKeepalive = 25
`

func TestParse(t *testing.T) {
	c, err := parse(file)
	if err != nil {
		t.Fatal(err)
	}
	if c.host != "vpn.example.com" || c.port != 51822 || c.me.String() != "10.80.77.2" || c.server.String() != "10.80.77.1" || c.keepalive != 25 || !strings.HasPrefix(c.key, "000102") {
		t.Fatalf("read as %+v", c)
	}
	for _, change := range [][2]string{{"10.80.77.1/32", "0.0.0.0/0"}, {"vpn.example.com:51822", "vpn.example.com"}, {"Address = 10.80.77.2/32\n", ""}, {"PrivateKey = AAEC", "PrivateKey = AA"}, {":51822", ":99999"}} {
		if _, err := parse(strings.Replace(file, change[0], change[1], 1)); err == nil {
			t.Errorf("taken with %q", change[1])
		}
	}
}

func TestNetworks(t *testing.T) {
	for s, want := range map[string]string{"192.168.1.77/24": "192.168.1.0/24", "10.0.4.1/22": "10.0.4.0/22", "8.8.8.0/24": "", "10.0.0.0/8": "", "192.168.1.0/30": "", "fd00::/64": "", "x": ""} {
		p, err := homeNet(s)
		if (err == nil) != (want != "") || (want != "" && p.String() != want) {
			t.Errorf("%s: %v %v", s, p, err)
		}
	}
	lan := netip.MustParsePrefix("192.168.1.0/24")
	for s, want := range map[string]bool{"192.168.1.1": true, "192.168.1.254": true, "192.168.1.0": false, "192.168.1.255": false, "192.168.2.1": false, "127.0.0.1": false, "10.80.77.1": false} {
		if opens(lan, netip.MustParseAddr(s)) != want {
			t.Errorf("%s: not %v", s, want)
		}
	}
	if n := myName(); n == "" || notInName.MatchString(n) || len(n) > 32 {
		t.Errorf("name %q", n)
	}
}

func pair(b byte) (priv, pub []byte) {
	priv = make([]byte, 32)
	for i := range priv {
		priv[i] = b
	}
	pub, _ = curve25519.X25519(priv, curve25519.Basepoint)
	return
}

// The whole way: a "server" in this process, home's end as it really runs, and what's at home on this computer's own
// address. What is at home is reached, by TCP and UDP; what isn't in its network never is, nor anything while away.
func TestTheWholeWay(t *testing.T) {
	list := own()
	if len(list) == 0 {
		t.Skip("this computer isn't in a private network")
	}
	lan := list[0]
	var me netip.Addr
	addrs, _ := net.InterfaceAddrs()
	for _, a := range addrs {
		if p, err := netip.ParsePrefix(a.String()); err == nil && lan.Contains(p.Addr()) {
			me = p.Addr()
			break
		}
	}
	shop, err := net.Listen("tcp4", netip.AddrPortFrom(me, 0).String())
	if err != nil {
		t.Fatal(err)
	}
	defer shop.Close()
	go func() {
		for {
			c, err := shop.Accept()
			if err != nil {
				return
			}
			go func() { defer c.Close(); b, _ := io.ReadAll(c); c.Write([]byte("home got " + string(b))) }()
		}
	}()
	talk, _ := net.ListenPacket("udp4", netip.AddrPortFrom(me, 0).String())
	defer talk.Close()
	go func() {
		b := make([]byte, 2000)
		for {
			n, a, err := talk.ReadFrom(b)
			if err != nil {
				return
			}
			talk.WriteTo(append([]byte("heard "), b[:n]...), a)
		}
	}()

	homeKey, homePub := pair(7)
	serverKey, serverPub := pair(9)
	tn, server, err := netstack.CreateNetTUN([]netip.Addr{netip.MustParseAddr("10.80.77.1")}, nil, mtu)
	if err != nil {
		t.Fatal(err)
	}
	free, _ := net.ListenPacket("udp4", "127.0.0.1:0")
	port := uint16(free.LocalAddr().(*net.UDPAddr).Port)
	free.Close()
	d := device.NewDevice(tn, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	defer d.Close()
	if err := d.IpcSet("private_key=" + hex.EncodeToString(serverKey) + "\nlisten_port=" + itoa(port) + "\npublic_key=" + hex.EncodeToString(homePub) + "\nallowed_ip=10.80.77.2/32\nallowed_ip=" + lan.String() + "\nallowed_ip=127.0.0.1/32\n"); err != nil {
		t.Fatal(err)
	}
	d.Up()
	told, err := server.ListenUDP(&net.UDPAddr{Port: hearing})
	if err != nil {
		t.Fatal(err)
	}

	b64 := base64.StdEncoding.EncodeToString
	c, err := parse("PrivateKey = " + b64(homeKey) + "\nAddress = 10.80.77.2/32\nPublicKey = " + b64(serverPub) + "\nEndpoint = localhost:" + itoa(port) + "\nAllowedIPs = 10.80.77.1/32\n")
	if err != nil {
		t.Fatal(err)
	}
	var home atomic.Bool
	home.Store(true)
	ctx, stop := context.WithCancel(context.Background())
	ended := make(chan error, 1)
	go func() { ended <- run(ctx, c, lan, home.Load) }()

	b := make([]byte, 200)
	told.SetReadDeadline(time.Now().Add(20 * time.Second))
	n, _, err := told.ReadFrom(b)
	if err != nil || string(b[:n]) != "HOME1 "+lan.String()+" "+myName()+"\n" {
		t.Fatalf("home said %q, %v", b[:n], err)
	}
	ask := func(at string) (string, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		s, err := server.DialContext(ctx, "tcp4", at)
		if err != nil {
			return "", err
		}
		defer s.Close()
		s.SetDeadline(time.Now().Add(5 * time.Second))
		s.Write([]byte("hello"))
		s.(interface{ CloseWrite() error }).CloseWrite()
		r, err := io.ReadAll(s)
		return string(r), err
	}
	if r, err := ask(shop.Addr().String()); err != nil || r != "home got hello" {
		t.Fatalf("over TCP: %q, %v", r, err)
	}
	u, err := server.Dial("udp4", talk.LocalAddr().String())
	if err != nil {
		t.Fatal(err)
	}
	u.SetDeadline(time.Now().Add(5 * time.Second))
	u.Write([]byte("hello"))
	if n, err := u.Read(b); err != nil || string(b[:n]) != "heard hello" {
		t.Fatalf("over UDP: %q, %v", b[:n], err)
	}
	// this Mac's own inside isn't home's network
	inner, _ := net.Listen("tcp4", "127.0.0.1:0")
	defer inner.Close()
	if r, err := ask(inner.Addr().String()); err == nil {
		t.Fatalf("127.0.0.1 answered: %q", r)
	}
	// carried somewhere else: nothing is passed on; back at home: it goes on by itself
	home.Store(false)
	time.Sleep(3 * time.Second)
	if r, err := ask(shop.Addr().String()); err == nil {
		t.Fatalf("away from home, but answered: %q", r)
	}
	home.Store(true)
	for end := time.Now().Add(30 * time.Second); ; {
		if r, err := ask(shop.Addr().String()); err == nil && r == "home got hello" {
			break
		} else if time.Now().After(end) {
			t.Fatalf("back at home, but: %q, %v", r, err)
		}
	}
	stop()
	select {
	case err := <-ended:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("it doesn't stop when it's told to")
	}
}

func itoa(p uint16) string { return netip.AddrPortFrom(netip.IPv4Unspecified(), p).String()[8:] }
