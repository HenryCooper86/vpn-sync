package main

import (
	"net/netip"
	"os"
	"strings"
	"testing"

	"vpnsync/androidtunnel/core"
)

func TestTryConversionMatchesGolden(t *testing.T) {
	for _, name := range []string{"standard", "stronger", "stronger-version2"} {
		conf, err := os.ReadFile("../../testdata/amneziawg/" + name + ".conf")
		if err != nil {
			t.Fatal(err)
		}
		uapi, err := os.ReadFile("../../testdata/amneziawg/" + name + ".uapi")
		if err != nil {
			t.Fatal(err)
		}
		p, err := convert(string(conf))
		if err != nil {
			t.Fatal(name, ": ", err)
		}
		if p.kind != core.AmneziaWG || p.mtu != 1280 || p.address.String() != "10.66.0.2/32" {
			t.Error(name, ": ", p.kind, p.mtu, p.address)
		}
		// the disguise's lines stand right after private_key, and before the peer
		first, rest, _ := strings.Cut(p.settings, "\n")
		if !strings.HasPrefix(first, "private_key=") || !strings.HasPrefix(rest, strings.TrimRight(string(uapi), "\n")+"\nreplace_peers=true\npublic_key=") {
			t.Error(name, ": the disguise's lines aren't as in the .uapi file") // (made-up keys, but no habit of printing them)
		}
		if !strings.Contains(rest, "\nallowed_ip=0.0.0.0/0\nallowed_ip=::/0\nendpoint=203.0.113.7:518") || !strings.Contains(rest, "\npersistent_keepalive_interval=25\npreshared_key=") {
			t.Error(name, ": the peer's lines")
		}
	}
}

// The README's WireGuard settings, from the profile that gives them.
func TestTryConversionOfWireGuard(t *testing.T) {
	// (32 bytes of 1, of 2 and of 3)
	const one, two, three = "AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=", "AgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgI=", "AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM="
	old := lookup
	defer func() { lookup = old }()
	lookup = func(string) ([]netip.Addr, error) {
		return []netip.Addr{netip.MustParseAddr("2001:db8::7"), netip.MustParseAddr("203.0.113.7")}, nil
	}
	conf := "[Interface]\r\nAddress = 10.66.0.2/24, fd00::2/128\r\nDNS = 1.1.1.1\r\nPrivateKey = " + one +
		"\r\n\r\n# BEGIN\r\n[Peer]\r\nPublicKey = " + two + "\r\nPresharedKey = " + three +
		"\r\nAllowedIPs = 0.0.0.0/0, ::/0\r\nEndpoint = vpn.example.net:51820\r\nPersistentKeepalive = 25\r\n"
	p, err := convert(conf)
	if err != nil {
		t.Fatal(err)
	}
	want := "private_key=" + strings.Repeat("01", 32) + "\nreplace_peers=true\npublic_key=" + strings.Repeat("02", 32) +
		"\nallowed_ip=0.0.0.0/0\nallowed_ip=::/0\nendpoint=203.0.113.7:51820\npersistent_keepalive_interval=25\npreshared_key=" + strings.Repeat("03", 32) + "\n"
	if p.kind != core.WireGuard || p.settings != want || p.address.Addr().String() != "10.66.0.2" {
		t.Errorf("%v %v\n%s", p.kind, p.address, p.settings)
	}
	for what, bad := range map[string]string{
		"a key that isn't one":   strings.Replace(conf, one, "short", 1),
		"a line it doesn't know": strings.Replace(conf, "DNS", "PostUp", 1),
		"two peers":              conf + "[Peer]\n",
		"no endpoint":            strings.Replace(conf, "Endpoint", "#", 1),
	} {
		if _, err := convert(bad); err != errProfile {
			t.Error(what, ": ", err)
		}
	}
}

// Xray's configuration goes on as it is: only the core says whether it takes it.
func TestTryTakesAnXrayConfiguration(t *testing.T) {
	p, err := convert(`{"outbounds":[]}`)
	if err != nil || p.kind != core.Xray || p.settings != `{"outbounds":[]}` || p.address.String() != "172.19.0.1/30" || p.mtu != 1500 {
		t.Errorf("%+v %v", p, err)
	}
}
