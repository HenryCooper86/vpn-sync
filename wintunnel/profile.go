package main

import (
	"encoding/base64"
	"errors"
	"fmt"
	"net/netip"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// A profile comes from a program anyone could have written, and what reads it here runs as SYSTEM. So it isn't passed on: it is
// read against a short list of keys, each value is checked, and a new one is written from what was read. Anything else is refused.
// (The Linux app's vpn-sync-link does the same; here there is one server, and a key has to be written as WireGuard writes it.)

const (
	maxBytes = 65536
	maxLine  = 4096
	maxList  = 256
	maxOwn   = 16 // addresses, name servers
)

// trouble is what went wrong, with the exit code the app knows it by.
type trouble struct {
	code int
	text string
}

func (t *trouble) Error() string { return t.text }

func fail(code int, format string, a ...any) error { return &trouble{code, fmt.Sprintf(format, a...)} }

func codeOf(err error) int {
	var t *trouble
	if errors.As(err, &t) {
		return t.code
	}
	return codeFailed
}

const (
	codeUsage   = 2
	codeProfile = 10 // the profile is refused
	codeName    = 11 // the server's name wasn't found
	codeBlock   = 12 // nothing can be blocked with this profile
	codeMissing = 13 // not installed, or not this kind of computer
	codeFailed  = 14 // it didn't come up, or down
	codeBusy    = 15 // another run takes too long
	codeOther   = 16 // installed for another person
)

func refuse(format string, a ...any) error {
	return fail(codeProfile, "this profile can't be used: "+format, a...)
}

type profile struct {
	private, public, shared string
	addresses               []netip.Prefix
	dns                     []netip.Addr
	mtu                     int // 0: not said
	host                    string
	port                    int
	allowed                 []netip.Prefix // without what is left of the prefix's end
	keepalive               int            // -1: not said
}

var (
	keyForm  = regexp.MustCompile(`^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$`)
	partForm = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$`)
)

func isKey(s string) bool {
	b, err := base64.StdEncoding.DecodeString(s)
	return keyForm.MatchString(s) && err == nil && len(b) == 32 && slices.ContainsFunc(b, func(c byte) bool { return c != 0 })
}

func number(s string, from, to int) (int, bool) {
	n, err := strconv.Atoi(s)
	return n, err == nil && s == strconv.Itoa(n) && n >= from && n <= to
}

// address: written plainly, without a zone or an IPv4 address inside an IPv6 one.
func address(s string) (netip.Addr, bool) {
	a, err := netip.ParseAddr(s)
	return a, err == nil && a.Zone() == "" && !a.Is4In6() && !(a.Is6() && strings.Contains(s, "."))
}

// hostAddress: one that a computer can have: not "any", not this computer's own, not a group's.
func hostAddress(s string) (netip.Addr, bool) {
	a, ok := address(s)
	return a, ok && canHave(a)
}

func canHave(a netip.Addr) bool {
	if a.Is4() {
		first := a.As4()[0]
		return first != 0 && first != 127 && first < 224
	}
	return a.Is6() && !a.Is4In6() && a.Zone() == "" && !a.IsUnspecified() && !a.IsLoopback() && !a.IsMulticast()
}

func cidr(s string) (netip.Prefix, bool) {
	addr, bits, has := strings.Cut(s, "/")
	a, ok := address(addr)
	if !ok {
		return netip.Prefix{}, false
	}
	n := a.BitLen()
	if has {
		if n, ok = number(bits, 0, a.BitLen()); !ok {
			return netip.Prefix{}, false
		}
	}
	return netip.PrefixFrom(a, n), true
}

// isName: a server's name. Its last part begins with a letter: "1.2.3" and "0x7f.1" would be taken for addresses.
func isName(s string) bool {
	parts := strings.Split(s, ".")
	for _, p := range parts {
		if !partForm.MatchString(p) {
			return false
		}
	}
	c := parts[len(parts)-1][0] | 0x20
	return len(s) <= 253 && c >= 'a' && c <= 'z'
}

func trim(s string) string { return strings.Trim(s, " \t") }

func list[T any](v, what string, had []T, most int, read func(string) (T, bool)) ([]T, error) {
	for _, s := range strings.Split(v, ",") {
		x, ok := read(trim(s))
		if !ok {
			return nil, refuse("%s isn't an address", what)
		}
		if had = append(had, x); len(had) > most {
			return nil, refuse("too many addresses in %s", what)
		}
	}
	return had, nil
}

func readProfile(text string) (*profile, error) {
	if len(text) > maxBytes {
		return nil, refuse("it's too long")
	}
	for i := 0; i < len(text); i++ {
		// (what isn't ASCII can only be in a comment: no value takes it)
		if c := text[i]; c < 0x20 && c != '\n' && c != '\t' || c == 0x7f {
			return nil, refuse("it has control characters in it")
		}
	}
	p := &profile{keepalive: -1}
	at, seen := "", map[string]bool{}
	for _, line := range strings.Split(text, "\n") {
		if len(line) > maxLine {
			return nil, refuse("a line is too long")
		}
		line, _, _ = strings.Cut(line, "#")
		if line = trim(line); line == "" {
			continue
		}
		if line[0] == '[' {
			if line != "[Interface]" && line != "[Peer]" {
				return nil, refuse("it has a part that isn't [Interface] or [Peer]")
			}
			if seen[line] {
				return nil, refuse("it has two %s parts", line)
			}
			at, seen[line] = line, true
			continue
		}
		k, v, has := strings.Cut(line, "=")
		if !has || at == "" {
			return nil, refuse("it isn't a WireGuard profile")
		}
		if k, v = trim(k), trim(v); v == "" {
			return nil, refuse("a value is missing")
		}
		// (Address, DNS and AllowedIPs may come more than once, the others not)
		if k != "Address" && k != "DNS" && k != "AllowedIPs" {
			if seen[k] {
				return nil, refuse("it says something twice")
			}
			seen[k] = true
		}
		var err error
		ok := true
		switch at + k {
		case "[Interface]PrivateKey":
			p.private, ok = v, isKey(v)
		case "[Interface]Address":
			// (one with /0 would be a route of its own for everything)
			p.addresses, err = list(v, k, p.addresses, maxOwn, func(s string) (netip.Prefix, bool) {
				c, ok := cidr(s)
				return c, ok && canHave(c.Addr()) && c.Bits() > 0
			})
		case "[Interface]DNS":
			p.dns, err = list(v, k, p.dns, maxOwn, hostAddress)
		case "[Interface]MTU":
			if p.mtu, ok = number(v, 1280, 9000); !ok {
				return nil, refuse("MTU isn't a number from 1280 to 9000")
			}
		case "[Peer]PublicKey":
			p.public, ok = v, isKey(v)
		case "[Peer]PresharedKey":
			p.shared, ok = v, isKey(v)
		case "[Peer]PersistentKeepalive":
			if v == "off" {
				v = "0"
			}
			if p.keepalive, ok = number(v, 0, 65535); !ok {
				return nil, refuse("PersistentKeepalive isn't a number")
			}
		case "[Peer]Endpoint":
			err = p.endpoint(v)
		case "[Peer]AllowedIPs":
			p.allowed, err = list(v, k, p.allowed, maxList, func(s string) (netip.Prefix, bool) {
				c, ok := cidr(s)
				return c.Masked(), ok
			})
		default:
			return nil, refuse("it has a setting that isn't used here") // (PostUp, Table, ListenPort…)
		}
		if err != nil {
			return nil, err
		}
		if !ok {
			return nil, refuse("%s isn't a key", k)
		}
	}
	switch {
	case p.private == "":
		return nil, refuse("it has no PrivateKey")
	case len(p.addresses) == 0:
		return nil, refuse("it has no Address")
	case p.public == "" || len(p.allowed) == 0:
		return nil, refuse("its [Peer] isn't whole")
	case p.host == "":
		return nil, refuse("it has no Endpoint")
	}
	return p, nil
}

func (p *profile) endpoint(v string) error {
	i := strings.LastIndexByte(v, ':')
	if i < 0 {
		return refuse("Endpoint has no port")
	}
	port, ok := number(v[i+1:], 1, 65535)
	if !ok {
		return refuse("Endpoint has no port")
	}
	host := v[:i]
	place := refuse("Endpoint isn't an address and a port")
	if strings.HasPrefix(host, "[") && strings.HasSuffix(host, "]") {
		a, ok := hostAddress(host[1 : len(host)-1])
		if !ok || !a.Is6() {
			return place
		}
		host = a.String()
	} else if a, err := netip.ParseAddr(host); err == nil {
		if !a.Is4() {
			return place
		}
		if !canHave(a) {
			return refuse("Endpoint isn't a server's address")
		}
	} else if !isName(host) {
		return place
	}
	p.host, p.port = host, port
	return nil
}

func join[T fmt.Stringer](l []T) string {
	s := make([]string, len(l))
	for i, x := range l {
		s[i] = x.String()
	}
	return strings.Join(s, ", ")
}

// text writes the profile from what was read. Lists go on a line for each 32, so that no line is longer than one may be.
func (p *profile) text() string {
	var b strings.Builder
	say := func(k, v string) { fmt.Fprintf(&b, "%s = %s\n", k, v) }
	b.WriteString("[Interface]\n")
	say("PrivateKey", p.private)
	say("Address", join(p.addresses))
	if len(p.dns) > 0 {
		say("DNS", join(p.dns))
	}
	if p.mtu > 0 {
		say("MTU", strconv.Itoa(p.mtu))
	}
	b.WriteString("\n[Peer]\n")
	say("PublicKey", p.public)
	if p.shared != "" {
		say("PresharedKey", p.shared)
	}
	host := p.host
	if strings.Contains(host, ":") {
		host = "[" + host + "]"
	}
	say("Endpoint", host+":"+strconv.Itoa(p.port))
	for l := range slices.Chunk(p.allowed, 32) {
		say("AllowedIPs", join(l))
	}
	if p.keepalive >= 0 {
		say("PersistentKeepalive", strconv.Itoa(p.keepalive))
	}
	return b.String()
}

var (
	all4, all6 = netip.MustParsePrefix("0.0.0.0/0"), netip.MustParsePrefix("::/0")
	halves     = []netip.Prefix{netip.MustParsePrefix("0.0.0.0/1"), netip.MustParsePrefix("128.0.0.0/1"), netip.MustParsePrefix("::/1"), netip.MustParsePrefix("8000::/1")}
)

// everything: whether all of IPv4 or all of IPv6 goes through the VPN, said in one piece or in two halves.
func (p *profile) everything() bool {
	has := func(l ...netip.Prefix) bool {
		return !slices.ContainsFunc(l, func(x netip.Prefix) bool { return !slices.Contains(p.allowed, x) })
	}
	return has(all4) || has(all6) || has(halves[:2]...) || has(halves[2:]...)
}

// tunnel is the profile as WireGuard's service gets it: with the server's address in place of its name, and the ways that
// make it block or not. Its firewall blocks everything outside the tunnel when a way is a whole /0, and nothing when it is two
// halves. Where everything of one kind goes through the VPN, the other kind does too: a profile with IPv4 only would let
// IPv6 go past it. (There it ends, when the server has none.)
func (p *profile) tunnel(block bool, at netip.Addr) (*profile, error) {
	t := *p
	t.host = at.String()
	// (The addresses without the network they are in: what goes through the tunnel AllowedIPs says. WireGuard's service may set
	// the routes twice, and it ends when one is gone already, as that network's own ones are once the first of them is.)
	t.addresses = nil
	for _, a := range p.addresses {
		t.addresses = append(t.addresses, netip.PrefixFrom(a.Addr(), a.Addr().BitLen()))
	}
	switch {
	case p.everything() && block:
		t.allowed = []netip.Prefix{all4, all6}
	case p.everything():
		t.allowed = halves
	case block:
		return nil, fail(codeBlock, "this profile doesn't send everything through the VPN, so nothing outside it can be blocked")
	}
	return &t, nil
}
