//go:build linux && !android

package main

import (
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"strconv"
	"syscall"
	"time"

	"golang.org/x/sys/unix"

	"vpnsync/androidtunnel/core"
)

const device = "vpnsynctry"

func main() {
	timeout := flag.Duration("timeout", 30*time.Second, "how long to wait for the server's answer")
	probe := flag.String("probe", "", "address:port inside the VPN that answers or refuses a TCP connection (default: port 80 of the first address of the profile's /24); with an Xray configuration one beyond the server that answers HTTP, and there is no default")
	flag.Usage = func() {
		fmt.Fprintln(os.Stderr, "usage: try [-timeout 30s] [-probe ADDRESS:PORT] PROFILE.conf|XRAY.json     (as root, with /dev/net/tun and ip)")
		flag.PrintDefaults()
	}
	flag.Parse()
	if flag.NArg() != 1 {
		flag.Usage()
		os.Exit(2)
	}
	s, err := try(flag.Arg(0), *probe, *timeout)
	if err != nil {
		fmt.Println("failed", err)
		os.Exit(1)
	}
	fmt.Printf("ok answered received=%d sent=%d\n", s.Received, s.Sent)
}

// try connects, and succeeds once the server has answered and something came back from inside. Its errors are short
// words and codes of ours, never what a library said.
func try(file, probe string, timeout time.Duration) (core.Stats, error) {
	var none core.Stats
	conf, err := os.ReadFile(file)
	if err != nil {
		return none, errors.New("file")
	}
	p, err := convert(string(conf))
	if err != nil {
		return none, err
	}
	to, err := target(probe, p.address.Addr())
	if err != nil || p.kind == core.Xray && probe == "" {
		return none, errors.New("probe-address")
	}
	fd, err := tun()
	if err != nil {
		return none, errors.New("tun")
	}
	for _, a := range [][]string{
		{"addr", "add", p.address.String(), "dev", device},
		{"link", "set", device, "mtu", strconv.Itoa(p.mtu), "up"},
		// (only the probe goes into the tunnel: the way to the server stays as it is)
		{"route", "replace", to.Addr().String() + "/32", "dev", device, "src", p.address.Addr().String()},
	} {
		if exec.Command("ip", a...).Run() != nil {
			core.CloseFd(fd)
			return none, errors.New("ip " + a[0])
		}
	}
	c, err := core.Start(p.kind, fd, p.settings, nil)
	if err != nil {
		return none, fmt.Errorf("code=%d", core.CodeOf(err))
	}
	defer c.Close()
	came := false
	for end := time.Now().Add(timeout); ; time.Sleep(200 * time.Millisecond) {
		if !came {
			conn, err := net.DialTimeout("tcp4", to.String(), 2*time.Second)
			if came = err == nil || errors.Is(err, syscall.ECONNREFUSED); err == nil {
				if p.kind == core.Xray { // (its own TCP takes every connection, before it knows of anybody there)
					came = speaks(conn)
				}
				conn.Close()
			}
		}
		s, err := c.Stats()
		if err != nil {
			return none, fmt.Errorf("code=%d", core.CodeOf(err))
		}
		if came && s.Answered != 0 && s.Received > 0 {
			return s, nil
		}
		if time.Now().After(end) {
			if s.Answered == 0 {
				return none, fmt.Errorf("timeout no-answer received=%d sent=%d", s.Received, s.Sent)
			}
			return none, fmt.Errorf("timeout no-reply-inside received=%d sent=%d", s.Received, s.Sent)
		}
	}
}

// speaks says whether something comes back from an HTTP server.
func speaks(c net.Conn) bool {
	c.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := c.Write([]byte("GET / HTTP/1.0\r\n\r\n")); err != nil {
		return false
	}
	n, _ := io.Copy(io.Discard, io.LimitReader(c, 1<<20)) // (all of it: hung up on half-way, it wouldn't be counted)
	return n > 0
}

// target is where the probe goes: what was asked for, or the server's own address inside the VPN.
func target(probe string, mine netip.Addr) (netip.AddrPort, error) {
	if probe == "" {
		b := mine.As4()
		b[3] = 1
		return netip.AddrPortFrom(netip.AddrFrom4(b), 80), nil
	}
	a, err := netip.ParseAddrPort(probe)
	if err != nil || !a.Addr().Is4() {
		return netip.AddrPort{}, errProfile
	}
	return a, nil
}

// tun makes an interface that is gone again when the descriptor is closed.
func tun() (int, error) {
	fd, err := unix.Open("/dev/net/tun", unix.O_RDWR|unix.O_CLOEXEC, 0)
	if err != nil {
		return -1, err
	}
	i, err := unix.NewIfreq(device)
	if err == nil {
		i.SetUint16(unix.IFF_TUN | unix.IFF_NO_PI)
		err = unix.IoctlIfreq(fd, unix.TUNSETIFF, i)
	}
	if err != nil {
		unix.Close(fd)
		return -1, err
	}
	return fd, nil
}
