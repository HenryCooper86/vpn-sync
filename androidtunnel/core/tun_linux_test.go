package core

import (
	"bytes"
	"io"
	"net"
	"os/exec"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// A real tun, as Android makes one, with its MTU, and what happens when it goes. Needs root, /dev/net/tun and ip:
//
//	GOOS=linux CGO_ENABLED=0 go test -c -o DIR/core.test ./core
//	docker run --rm --cap-add NET_ADMIN --device /dev/net/tun -v DIR:/t -v $PWD/testdata:/testdata alpine:3 sh -c 'mkdir /core && cd /core && /t/core.test'
func TestARealTun(t *testing.T) {
	fd := aRealTun(t)
	if m := mtuOf(fd); m != 1280 {
		t.Errorf("its MTU is %d", m)
	}
	me, other := newKeys(t), newKeys(t)
	mine, its := freePort(t), freePort(t)
	_, there := start(t, AmneziaWG, settings(other, me, disguise(t, "stronger"), its, mine, "10.77.0.2/32"))
	c, err := Start(AmneziaWG, fd, settings(me, other, disguise(t, "stronger"), mine, its, "0.0.0.0/0"), yes)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	u, err := net.Dial("udp4", "10.77.0.1:5353")
	if err != nil {
		t.Fatal(err)
	}
	defer u.Close()
	big := make([]byte, 1280-28)
	u.Write(big)
	b := make([]byte, 4096)
	there.file.SetReadDeadline(time.Now().Add(10 * time.Second))
	if n, err := there.file.Read(b); err != nil || n != 1280 {
		t.Errorf("%d bytes came through: %v", n, err)
	}
	if out, err := exec.Command("ip", "link", "del", "vpnsynctest").CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	for i := 0; i < 100 && err == nil; i++ {
		_, err = c.Stats()
		time.Sleep(50 * time.Millisecond)
	}
	if err != ErrEnded {
		t.Errorf("without its tun: %v", err)
	}
}

// The same with Xray: it takes the tun's MTU, is started again on it, and ends with it.
func TestARealTunForXray(t *testing.T) {
	fd := aRealTun(t)
	w := newWorld(t)
	k := aShadowsocks(t)
	port, _ := serverFor(t, k, w)
	c, err := Start(Xray, fd, k.settings(port), yes)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if m := c.(*xrayTunnel).settings.mtu; m != 1280 {
		t.Errorf("its MTU is %d", m)
	}
	for range 3 {
		n, err := net.DialTimeout("tcp4", "10.77.0.9:80", 10*time.Second)
		if err != nil {
			t.Fatal(err)
		}
		n.SetDeadline(time.Now().Add(20 * time.Second))
		what := bytes.Repeat([]byte("echo"), 100_000)
		go n.Write(what)
		b := make([]byte, len(what))
		if m, err := io.ReadFull(n, b); err != nil || !bytes.Equal(b, what) {
			t.Fatalf("%d bytes came back: %v", m, err)
		}
		n.Close()
		if err := c.NetworkChanged(); err != nil {
			t.Fatal(err)
		}
	}
	if out, err := exec.Command("ip", "link", "del", "vpnsynctest").CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	until(t, "it ends", 5*time.Second, func() bool { _, err = c.Stats(); return err != nil })
	if err != ErrEnded || open(fd) {
		t.Errorf("without its tun: %v, open: %v", err, open(fd))
	}
}

func aRealTun(t *testing.T) int {
	t.Helper()
	fd, err := unix.Open("/dev/net/tun", unix.O_RDWR|unix.O_CLOEXEC, 0)
	if err != nil {
		t.Skip("no tun here: ", err)
	}
	i, _ := unix.NewIfreq("vpnsynctest")
	i.SetUint16(unix.IFF_TUN | unix.IFF_NO_PI)
	if err := unix.IoctlIfreq(fd, unix.TUNSETIFF, i); err != nil {
		unix.Close(fd)
		t.Skip("not allowed to make one: ", err)
	}
	for _, a := range [][]string{{"link", "set", "vpnsynctest", "mtu", "1280", "up"}, {"addr", "add", "10.77.0.2/24", "dev", "vpnsynctest"}} {
		if out, err := exec.Command("ip", a...).CombinedOutput(); err != nil {
			unix.Close(fd)
			t.Fatalf("ip %v: %v %s", a, err, out)
		}
	}
	return fd
}
