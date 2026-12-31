// Command try connects to a real server with a profile as a device gets it, using the apps' own core. See README.md.
package main

import (
	"encoding/base64"
	"encoding/hex"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"strings"

	"vpnsync/androidtunnel/core"
)

// profile is what of a .conf is needed here. Its settings have the keys in them: none of it is ever printed.
type profile struct {
	kind     core.Kind
	settings string
	address  netip.Prefix // the first IPv4 one: what the probe goes out from
	mtu      int
}

// Errors say which part is wrong and never what was there, which could be a key.
var (
	errProfile = errors.New("profile")
	errResolve = errors.New("resolve")
)

// The disguise's lines, by their name in a profile, small letters.
var disguise = map[string]string{
	"jc": "jc", "jmin": "jmin", "jmax": "jmax", "s1": "s1", "s2": "s2", "s3": "s3", "s4": "s4",
	"h1": "h1", "h2": "h2", "h3": "h3", "h4": "h4",
	"headerprotectionkey": "header_protection_key", "randomtrailers": "random_trailers",
}

// lookup is the system's way to a name's addresses; the tests have their own.
var lookup = func(host string) ([]netip.Addr, error) {
	ips, err := net.LookupIP(host)
	var all []netip.Addr
	for _, ip := range ips {
		if a, ok := netip.AddrFromSlice(ip); ok {
			all = append(all, a.Unmap())
		}
	}
	return all, err
}

// convert turns a profile with one peer into what core.Start takes (README.md, "What settings is").
func convert(conf string) (profile, error) {
	if strings.HasPrefix(conf, "{") { // Xray's configuration, as the app makes it out of a link: it's the settings already
		return profile{kind: core.Xray, settings: conf, address: netip.MustParsePrefix("172.19.0.1/30"), mtu: 1500}, nil
	}
	p := profile{kind: core.WireGuard, mtu: 1280}
	var section, private, public, psk, endpoint, keepalive string
	var lines, allowed []string
	peers := 0
	for _, raw := range strings.Split(conf, "\n") {
		l, _, _ := strings.Cut(raw, "#")
		l = strings.TrimSpace(l)
		if l == "" {
			continue
		}
		if strings.HasPrefix(l, "[") && strings.HasSuffix(l, "]") {
			section = strings.ToLower(strings.TrimSpace(l[1 : len(l)-1]))
			if section == "peer" {
				peers++
			}
			continue
		}
		k, v, ok := strings.Cut(l, "=")
		if !ok {
			return profile{}, errProfile
		}
		k, v = strings.ToLower(strings.TrimSpace(k)), strings.TrimSpace(v)
		var err error
		switch section + " " + k {
		case "interface privatekey":
			private, err = key(v)
		case "interface address":
			for _, a := range list(v) {
				n, bad := netip.ParsePrefix(a)
				if bad != nil {
					var one netip.Addr
					one, bad = netip.ParseAddr(a)
					n = netip.PrefixFrom(one, one.BitLen())
				}
				if bad != nil {
					return profile{}, errProfile
				}
				if n.Addr().Is4() && !p.address.IsValid() {
					p.address = n
				}
			}
		case "interface mtu":
			p.mtu, err = strconv.Atoi(v)
		case "interface dns", "interface listenport": // (not settings, and nothing here needs them)
		case "peer publickey":
			public, err = key(v)
		case "peer presharedkey":
			psk, err = key(v)
		case "peer allowedips":
			for _, a := range list(v) {
				if _, bad := netip.ParsePrefix(a); bad != nil {
					return profile{}, errProfile
				}
				allowed = append(allowed, a)
			}
		case "peer endpoint":
			endpoint = v
		case "peer persistentkeepalive":
			_, err = strconv.ParseUint(v, 10, 16)
			keepalive = v
		default:
			name, ours := disguise[k]
			if section != "interface" || !ours {
				return profile{}, errProfile
			}
			p.kind = core.AmneziaWG
			switch name {
			case "header_protection_key":
				v, err = key(v)
			case "random_trailers":
				v, err = map[string]string{"on": "true", "off": "false"}[strings.ToLower(v)], nil
				if v == "" {
					err = errProfile
				}
			default:
				if strings.Trim(v, "0123456789-") != "" {
					err = errProfile
				}
			}
			lines = append(lines, name+"="+v)
		}
		if err != nil {
			return profile{}, errProfile
		}
	}
	if private == "" || public == "" || endpoint == "" || peers != 1 || !p.address.IsValid() {
		return profile{}, errProfile
	}
	at, err := resolve(endpoint)
	if err != nil {
		return profile{}, err
	}
	out := append([]string{"private_key=" + private}, lines...)
	out = append(out, "replace_peers=true", "public_key="+public)
	for _, a := range allowed {
		out = append(out, "allowed_ip="+a)
	}
	out = append(out, "endpoint="+at.String())
	if keepalive != "" {
		out = append(out, "persistent_keepalive_interval="+keepalive)
	}
	if psk != "" {
		out = append(out, "preshared_key="+psk)
	}
	p.settings = strings.Join(out, "\n") + "\n"
	return p, nil
}

// key is 32 bytes from base 64 to hexadecimal.
func key(v string) (string, error) {
	b, err := base64.StdEncoding.DecodeString(v)
	if err != nil || len(b) != 32 {
		return "", errProfile
	}
	return hex.EncodeToString(b), nil
}

func list(v string) (all []string) {
	for _, a := range strings.Split(v, ",") {
		if a = strings.TrimSpace(a); a != "" {
			all = append(all, a)
		}
	}
	return all
}

// resolve is "host:port" with an address in place of a name, IPv4 before IPv6.
func resolve(endpoint string) (netip.AddrPort, error) {
	host, port, err := net.SplitHostPort(endpoint)
	if err != nil {
		return netip.AddrPort{}, errProfile
	}
	n, err := strconv.ParseUint(port, 10, 16)
	if err != nil || n == 0 {
		return netip.AddrPort{}, errProfile
	}
	a, err := netip.ParseAddr(host)
	if err != nil {
		all, err := lookup(host)
		if err != nil || len(all) == 0 {
			return netip.AddrPort{}, errResolve
		}
		a = all[0]
		for _, x := range all {
			if x.Is4() {
				a = x
				break
			}
		}
	}
	return netip.AddrPortFrom(a, uint16(n)), nil
}
