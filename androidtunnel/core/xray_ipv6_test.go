package core

import (
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"io"
	"math/rand/v2"
	"net"
	"net/netip"
	"testing"
	"time"

	"golang.org/x/sys/unix"
)

// Through each type, with a real server: what the phone sends over IPv6 gets nowhere, over TCP or UDP, and the phone is
// told at once. Its IPv4 goes on beside it, and only that is counted.
func TestIPv6GetsNowhere(t *testing.T) {
	for _, k := range kinds(t) {
		t.Run(k.name, func(t *testing.T) {
			w := newWorld(t)
			port, _ := serverFor(t, k, w)
			c, _, p := up(t, k.settings(port), yes)
			p.echoes(t, 4000)

			u, err := p.DialUDP()
			if err != nil {
				t.Fatal(err)
			}
			defer u.Close()
			for range 3 {
				if _, err := u.WriteTo([]byte("six, over UDP"), net.UDPAddrFromAddrPort(netip.MustParseAddrPort("[2606:4700::1111]:5353"))); err != nil {
					t.Fatal(err)
				}
			}

			ctx, cancel := context.WithTimeout(t.Context(), 20*time.Second)
			defer cancel()
			began := time.Now()
			six, err := p.DialTCP(ctx, netip.MustParseAddrPort("[2606:4700::1111]:80"))
			if err == nil {
				six.SetDeadline(time.Now().Add(10 * time.Second))
				what := []byte("six, over TCP")
				six.Write(what)
				_, err = io.ReadFull(six, make([]byte, len(what)))
				six.Close()
				t.Errorf("a connection over IPv6 was taken (and echoed: %v)", err == nil)
			} else if took := time.Since(began); took > 3*time.Second {
				t.Errorf("it took %v to hear that there is no way: %v", took, err)
			}

			p.echoes(t, 4000)
			p.echoesUDP(t)
			if n := w.six.Load(); n != 0 {
				t.Errorf("%d times something of IPv6 came to the far end", n)
			}
			s, err := c.Stats()
			if err != nil {
				t.Fatal(err)
			}
			// (8000 over TCP, and a "packet 1" or a few over UDP)
			if s.Sent < 8008 || s.Sent > 8040 {
				t.Errorf("sent: %+v", s)
			}
		})
	}
}

// sixPacket is an IPv6 packet with the header next and what follows it.
func sixPacket(from, to string, next byte, rest []byte) []byte {
	b := make([]byte, 40, 40+len(rest))
	b[0], b[6], b[7] = 0x60, next, 64
	binary.BigEndian.PutUint16(b[4:], uint16(len(rest)))
	f, g := netip.MustParseAddr(from).As16(), netip.MustParseAddr(to).As16()
	copy(b[8:], f[:])
	copy(b[24:], g[:])
	return append(b, rest...)
}

// isNoRoute checks that reply says of packet that there is no route to where it goes.
func isNoRoute(t *testing.T, reply, packet []byte) {
	t.Helper()
	quoted := packet[:min(len(packet), 1232)]
	if len(reply) != 48+len(quoted) {
		t.Fatalf("%d bytes back for %d", len(reply), len(packet))
	}
	if !bytes.Equal(reply[:4], []byte{0x60, 0, 0, 0}) || int(binary.BigEndian.Uint16(reply[4:])) != len(reply)-40 || reply[6] != 58 || reply[7] != 64 {
		t.Errorf("its IPv6 header: %x", reply[:8])
	}
	if !bytes.Equal(reply[8:24], packet[24:40]) || !bytes.Equal(reply[24:40], packet[8:24]) {
		t.Errorf("from %x to %x", reply[8:24], reply[24:40])
	}
	if reply[40] != 1 || reply[41] != 0 || !bytes.Equal(reply[44:48], make([]byte, 4)) || !bytes.Equal(reply[48:], quoted) {
		t.Errorf("it says %x, and quotes %d bytes", reply[40:48], len(reply)-48)
	}
	// with the checksum in it, all that it is over adds up to all ones
	all := append(append([]byte{}, reply[8:40]...), 0, 0, byte((len(reply)-40)>>8), byte(len(reply)-40), 0, 0, 0, 58)
	all = append(all, reply[40:]...)
	if len(all)%2 != 0 {
		all = append(all, 0)
	}
	sum := 0
	for i := 0; i < len(all); i += 2 {
		sum += int(binary.BigEndian.Uint16(all[i:]))
		sum = sum&0xffff + sum>>16
	}
	if sum != 0xffff {
		t.Errorf("the checksum is wrong: %x", sum)
	}
}

const (
	from6 = "fd00::1"
	to6   = "2606:4700::1111"
)

// ports and a little, as TCP's and UDP's start
var someBytes = []byte{0x9c, 0x40, 0, 80, 0, 0, 0, 1, 0, 0, 0, 0, 0x50, 2, 0xff, 0xff, 0, 0, 0, 0}

func noAnswer() map[string][]byte {
	lied := sixPacket(from6, to6, 6, someBytes)
	lied[5]++ // (says it is longer than it is)
	five := sixPacket(from6, to6, 6, someBytes)
	five[0] = 0x50
	return map[string][]byte{
		"an ICMPv6 error":                 sixPacket(from6, to6, 58, []byte{1, 4, 0, 0, 0, 0, 0, 0}),
		"an error behind options":         sixPacket(from6, to6, 0, []byte{58, 0, 1, 4, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0}),
		"ICMPv6 without a type":           sixPacket(from6, to6, 58, nil),
		"from nobody":                     sixPacket("::", to6, 6, someBytes),
		"from many":                       sixPacket("ff02::1", to6, 6, someBytes),
		"to nobody":                       sixPacket(from6, "::", 6, someBytes),
		"looking for routers":             sixPacket("fe80::1", "ff02::2", 58, []byte{133, 0, 0, 0, 0, 0, 0, 0}),
		"to many":                         sixPacket(from6, "ff02::fb", 17, someBytes),
		"a later fragment":                sixPacket(from6, to6, 44, []byte{17, 0, 0, 8, 0, 0, 0, 1, 1, 2, 3}),
		"options that are cut off":        sixPacket(from6, to6, 60, []byte{6, 1, 0, 0, 0, 0, 0, 0}),
		"longer than it is":               lied,
		"a header cut off":                sixPacket(from6, to6, 6, someBytes)[:39],
		"one byte":                        {0x60},
		"nothing at all":                  {0},
		"neither four nor six":            five,
		"a fragment's header that is cut": sixPacket(from6, to6, 44, []byte{17, 0, 0}),
	}
}

// What the tun gives back: "no route" for each packet that may be answered, and nothing for the others.
func TestIPv6IsAnsweredWithNoRoute(t *testing.T) {
	fd, e := newPair(t)
	roomy(t, fd, int(e.file.Fd()))
	port := freePort(t)
	c, err := Start(Xray, fd, settingsOfEach(t)["Shadowsocks"](port), yes)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()

	back := func() []byte {
		t.Helper()
		e.file.SetReadDeadline(time.Now().Add(5 * time.Second))
		b := make([]byte, 4096)
		n, err := e.file.Read(b)
		if err != nil {
			t.Fatalf("nothing came back: %v", err)
		}
		return b[:n]
	}
	for name, p := range map[string][]byte{
		"a SYN":              sixPacket(from6, to6, 6, someBytes),
		"a UDP packet":       sixPacket(from6, to6, 17, []byte{0x9c, 0x40, 0, 53, 0, 11, 1, 2, 's', 'i', 'x'}),
		"a large one":        sixPacket(from6, to6, 17, bytes.Repeat([]byte{7}, 1400)),
		"one of an odd size": sixPacket("fe80::1", to6, 17, bytes.Repeat([]byte{0xff}, 1233)),
		"an echo request":    sixPacket(from6, to6, 58, []byte{128, 0, 0, 0, 0, 1, 0, 1}),
		"a first fragment":   sixPacket(from6, to6, 44, []byte{17, 0, 0, 1, 0, 0, 0, 1, 1, 2, 3}),
		"behind options":     sixPacket(from6, to6, 0, append([]byte{6, 0, 1, 4, 0, 0, 0, 0}, someBytes...)),
	} {
		t.Run(name, func(t *testing.T) {
			e.send(p)
			isNoRoute(t, back(), p)
		})
	}
	// They are taken one after the other: the answer to the one that is sent last is the first to come back.
	last := sixPacket(from6, to6, 6, someBytes)
	for name, p := range noAnswer() {
		t.Run(name, func(t *testing.T) {
			e.send(p)
			e.send(last)
			isNoRoute(t, back(), last)
		})
	}

	// With a tun that takes no more, the replies are lost, and reading goes on.
	e.file.SetWriteDeadline(time.Now().Add(20 * time.Second))
	large := sixPacket(from6, to6, 17, bytes.Repeat([]byte{7}, 1200))
	for range 3000 {
		for {
			_, err := e.file.Write(large)
			if err == nil {
				break
			}
			if !errors.Is(err, unix.ENOBUFS) { // (macOS says this instead of waiting)
				t.Fatalf("it isn't read any more: %v", err)
			}
			time.Sleep(time.Millisecond)
		}
	}
	e.file.SetReadDeadline(time.Now().Add(time.Second))
	for b := make([]byte, 4096); ; {
		if _, err := e.file.Read(b); err != nil {
			break
		}
	}
	e.send(last)
	isNoRoute(t, back(), last)
	if s, err := c.Stats(); err != nil || s.Sent != 0 || s.Received != 0 {
		t.Errorf("none of it was sent: %+v %v", s, err)
	}
}

// Whatever comes: no panic, and never more than what an ICMPv6 error may be.
func TestNoRouteForAnything(t *testing.T) {
	for name, p := range noAnswer() {
		if reply := noRoute(nil, p); len(reply) != 0 {
			t.Errorf("%s is answered: %x", name, reply)
		}
	}
	whole := sixPacket(from6, to6, 0, append([]byte{44, 0, 1, 4, 0, 0, 0, 0, 58, 0, 0, 1, 0, 0, 0, 1}, 128, 0, 0, 0))
	isNoRoute(t, noRoute(nil, whole), whole)
	r := rand.New(rand.NewPCG(1, 2))
	for i := range 200_000 {
		var p []byte
		if i%2 == 0 {
			p = append([]byte{}, whole[:r.IntN(len(whole)+1)]...)
		} else {
			p = make([]byte, r.IntN(100))
		}
		for j := range p {
			if i%2 != 0 || r.IntN(20) == 0 {
				p[j] = byte(r.IntN(256))
			}
		}
		if i%3 == 0 && len(p) >= 40 { // (so that the headers are looked at)
			p[0], p[4], p[5], p[6] = 0x60, 0, byte(len(p)-40), []byte{0, 43, 44, 58, 60}[r.IntN(5)]
		}
		if reply := noRoute(nil, p); len(reply) > 1280 {
			t.Fatalf("%d bytes for %x", len(reply), p)
		}
	}
}
