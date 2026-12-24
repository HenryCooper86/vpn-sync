// vpn-sync-home: this Mac as the one at home that calls the server (Reach Home, "Use This Mac"). It is a WireGuard peer
// inside one ordinary program: no network interface, no root, no password. What comes through the tunnel for an address
// of the home network is opened from here, like any app on this Mac would; everything else is refused.
//
//	vpn-sync-home run FILE LAN    FILE: WireGuard's settings as the server gives them; LAN: home's network (192.168.1.0/24)
//	vpn-sync-home lan             says which home network this Mac is in now
package main

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"os"
	"os/exec"
	"os/signal"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
)

const (
	mtu     = 1380
	hearing = 5186              // the server's port for "HOME1 <network> <name>"
	stale   = 150 * time.Second // no handshake for this long: not connected (WireGuard makes one every two minutes)
)

func say(format string, a ...any) {
	fmt.Fprintf(os.Stderr, "%s %s\n", time.Now().Format("2006-01-02 15:04:05"), fmt.Sprintf(format, a...))
}

// settings is what a WireGuard file for home says.
type settings struct {
	key, peer, psk string // in hex, as the engine takes them
	me             netip.Addr
	server         netip.Addr // the server's address in the tunnel
	host           string
	port           uint16
	keepalive      int
}

func hexKey(s string) (string, error) {
	b, err := base64.StdEncoding.DecodeString(s)
	if err != nil || len(b) != 32 {
		return "", errors.New("a key in the file isn't one")
	}
	return hex.EncodeToString(b), nil
}

func parse(text string) (settings, error) {
	c := settings{keepalive: 25}
	var err error
	sc := bufio.NewScanner(strings.NewReader(text))
	for sc.Scan() && err == nil {
		k, v, ok := strings.Cut(sc.Text(), "=")
		if !ok {
			continue
		}
		v = strings.TrimSpace(v)
		switch strings.ToLower(strings.TrimSpace(k)) {
		case "privatekey":
			c.key, err = hexKey(v)
		case "publickey":
			c.peer, err = hexKey(v)
		case "presharedkey":
			c.psk, err = hexKey(v)
		case "address":
			var p netip.Prefix
			if p, err = netip.ParsePrefix(v); err == nil {
				c.me = p.Addr()
			}
		case "allowedips":
			var p netip.Prefix
			if p, err = netip.ParsePrefix(v); err == nil {
				if p.Bits() != 32 {
					err = errors.New("the server may only be one address")
				}
				c.server = p.Addr()
			}
		case "endpoint":
			var port string
			var n uint64
			if c.host, port, err = net.SplitHostPort(v); err == nil {
				n, err = strconv.ParseUint(port, 10, 16)
				c.port = uint16(n)
			}
		case "persistentkeepalive":
			c.keepalive, err = strconv.Atoi(v)
		}
	}
	if err == nil && (c.key == "" || c.peer == "" || !c.me.Is4() || !c.server.Is4() || c.host == "" || c.port == 0) {
		err = errors.New("the file isn't complete")
	}
	return c, err
}

// homeNet: a private network of a home's size, or an error.
func homeNet(s string) (netip.Prefix, error) {
	p, err := netip.ParsePrefix(s)
	if err != nil || !p.Addr().Is4() || !p.Addr().IsPrivate() || p.Bits() < 22 || p.Bits() > 29 {
		return p, fmt.Errorf("not a home network: %s (such as 192.168.1.0/24)", s)
	}
	return p.Masked(), nil
}

// opens: an address of home that may be asked: not the network's own address, nor the one that means everybody.
func opens(lan netip.Prefix, a netip.Addr) bool {
	if !lan.Contains(a) || a == lan.Addr() {
		return false
	}
	return lan.Contains(a.Next())
}

// own lists the private networks this Mac is in, Wi-Fi and cable (en0, or eth0 where the tests run; not a VPN's).
func own() []netip.Prefix {
	var out []netip.Prefix
	list, _ := net.Interfaces()
	for _, i := range list {
		if i.Flags&net.FlagUp == 0 || i.Flags&net.FlagBroadcast == 0 || !strings.HasPrefix(i.Name, "e") {
			continue
		}
		addrs, _ := i.Addrs()
		for _, a := range addrs {
			if p, err := homeNet(a.String()); err == nil {
				out = append(out, p)
			}
		}
	}
	return out
}

func inside(lan netip.Prefix) bool {
	for _, p := range own() {
		if p == lan {
			return true
		}
	}
	return false
}

var notInName = regexp.MustCompile(`[^A-Za-z0-9-]`)

func myName() string {
	h, _ := os.Hostname()
	h, _, _ = strings.Cut(h, ".")
	h = strings.Trim(notInName.ReplaceAllString(h, ""), "-")
	if len(h) > 32 {
		h = strings.TrimRight(h[:32], "-")
	}
	if h == "" {
		h = "mac"
	}
	return h
}

func resolve(ctx context.Context, host string) (netip.Addr, error) {
	if a, err := netip.ParseAddr(host); err == nil {
		return a, nil
	}
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	list, err := net.DefaultResolver.LookupNetIP(ctx, "ip4", host)
	if err != nil {
		return netip.Addr{}, err
	}
	return list[0].Unmap(), nil
}

// met: when the server last shook hands.
func met(d *device.Device) time.Time {
	s, err := d.IpcGet()
	if err != nil {
		return time.Time{}
	}
	for _, l := range strings.Split(s, "\n") {
		if v, ok := strings.CutPrefix(l, "last_handshake_time_sec="); ok {
			if n, _ := strconv.ParseInt(v, 10, 64); n > 0 {
				return time.Unix(n, 0)
			}
		}
	}
	return time.Time{}
}

// awake keeps this Mac from sleeping, while it's plugged in and home is connected.
type awake struct{ cmd *exec.Cmd }

func (a *awake) set(on bool) {
	if on == (a.cmd != nil) {
		return
	}
	if !on {
		a.cmd.Process.Kill()
		a.cmd.Wait()
		a.cmd = nil
		return
	}
	c := exec.Command("/usr/bin/caffeinate", "-s", "-w", strconv.Itoa(os.Getpid()))
	if c.Start() == nil {
		a.cmd = c
	}
}

func run(ctx context.Context, c settings, lan netip.Prefix, here func() bool) error {
	n, err := newNet(c.me, lan)
	if err != nil {
		return err
	}
	d := device.NewDevice(n, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	defer d.Close()
	conf := "private_key=" + c.key + "\npublic_key=" + c.peer + "\n"
	if c.psk != "" {
		conf += "preshared_key=" + c.psk + "\n"
	}
	conf += "allowed_ip=" + c.server.String() + "/32\n" + fmt.Sprintf("persistent_keepalive_interval=%d\n", c.keepalive)
	if err := d.IpcSet(conf); err != nil {
		return errors.New("WireGuard didn't take the settings")
	}
	var (
		keep              awake
		at                netip.Addr
		up, connected     bool
		asked, told, lost time.Time
		tick              = time.NewTicker(2 * time.Second)
	)
	defer tick.Stop()
	defer keep.set(false)
	// the server's name is looked up again now and then while it doesn't answer, as its address may have changed
	find := func(now time.Time) {
		asked = now
		if a, err := resolve(ctx, c.host); err == nil && (a != at || now.Sub(lost) > time.Minute) {
			if d.IpcSet("public_key="+c.peer+"\nupdate_only=true\nendpoint="+netip.AddrPortFrom(a, c.port).String()+"\n") == nil {
				at = a
			}
		}
	}
	for first := true; ; first = false {
		now := time.Now()
		switch home := here(); {
		case home != up && home:
			lost = now
			find(now)
			if err := d.Up(); err != nil {
				return errors.New("WireGuard couldn't start")
			}
			up = true
			say("at home, in %s: calling the server", lan)
		case home != up || (first && !home):
			d.Down()
			up = false
			say("not at home (%s) now: nothing is passed on", lan)
		}
		is := up && now.Sub(met(d)) < stale
		if is != connected {
			connected = is
			if is {
				say("connected")
				told = time.Time{}
			} else {
				say("not connected any more")
				lost = now
			}
		}
		keep.set(connected)
		if up && !connected && now.Sub(asked) > 20*time.Second {
			find(now)
		}
		if connected && now.Sub(told) > time.Minute {
			told = now
			n.tell(c.server, fmt.Sprintf("HOME1 %s %s\n", lan, myName()))
		}
		select {
		case <-ctx.Done():
			return nil
		case <-tick.C:
		}
	}
}

func main() {
	usage := func() {
		fmt.Fprintln(os.Stderr, "usage: vpn-sync-home run FILE NETWORK | lan")
		os.Exit(64)
	}
	switch {
	case len(os.Args) == 2 && os.Args[1] == "lan":
		list := own()
		if len(list) == 0 {
			fmt.Fprintln(os.Stderr, "this Mac isn't in a home network now")
			os.Exit(69)
		}
		fmt.Println(list[0])
	case len(os.Args) == 4 && os.Args[1] == "run":
		fail := func(err error) {
			if err != nil {
				say("%v", err)
				os.Exit(78)
			}
		}
		if f, err := os.Stderr.Stat(); err == nil && f.Mode().IsRegular() && f.Size() > 1<<20 {
			os.Stderr.Truncate(0)
		}
		text, err := os.ReadFile(os.Args[2])
		fail(err)
		c, err := parse(string(text))
		fail(err)
		lan, err := homeNet(os.Args[3])
		fail(err)
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
		defer stop()
		fail(run(ctx, c, lan, func() bool { return inside(lan) }))
	default:
		usage()
	}
}
