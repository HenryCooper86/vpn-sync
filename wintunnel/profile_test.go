package main

import (
	"fmt"
	"net/netip"
	"slices"
	"strings"
	"testing"
)

const (
	keyA = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
	keyB = "ICEiIyQlJicoKSorLC0uLzAxMjM0NTY3ODk6Ozw9Pj8="
)

const good = `[Interface]
# this computer
Address = 10.66.0.2/24, fd66::2/64
DNS = 10.66.0.1
PrivateKey = ` + keyA + `

[Peer]
PublicKey = ` + keyB + `
PresharedKey = ` + keyA + `
AllowedIPs = 0.0.0.0/0, ::/0
Endpoint = server.example:51820
PersistentKeepalive = 25
`

// with: one more line in [Interface]; is: another value for a key
func with(line string) string { return strings.Replace(good, "DNS =", line+"\nDNS =", 1) }
func is(key, value string) string {
	l := strings.Split(good, "\n")
	for i := range l {
		if strings.HasPrefix(l[i], key+" = ") {
			l[i] = key + " = " + value
			return strings.Join(l, "\n")
		}
	}
	panic("no " + key)
}

type bad struct{ name, text, why string }

func hostile() []bad {
	const (
		unused = "it has a setting that isn't used here"
		place  = "Endpoint isn't an address and a port"
		form   = "it isn't a WireGuard profile"
		ctrl   = "it has control characters in it"
	)
	l := []bad{
		{"PostUp", with("PostUp = calc.exe"), unused},
		{"PreUp", with("PreUp = calc.exe"), unused},
		{"PreDown, written oddly", with("pReDoWn=calc.exe"), unused},
		{"PostDown", with("PostDown = calc.exe"), unused},
		{"Table", with("Table = off"), unused},
		{"ListenPort", with("ListenPort = 53"), unused},
		{"SaveConfig", with("SaveConfig = true"), unused},
		{"FwMark", with("FwMark = 0"), unused},
		{"a name nobody knows", with("Name = x"), unused},
		{"a key in small letters", strings.Replace(good, "PrivateKey", "privatekey", 1), unused},
		{"a key in capitals", strings.Replace(good, "Endpoint", "ENDPOINT", 1), unused},
		{"a part in small letters", strings.Replace(good, "[Peer]", "[peer]", 1), "it has a part that isn't [Interface] or [Peer]"},
		{"a server's setting in the wrong part", with("Endpoint = 192.0.2.1:1"), unused},
		{"MTU in the server's part", good + "MTU = 1400\n", unused},
		{"a second [Interface]", good + "[Interface]\nPostUp = calc.exe\n", "it has two [Interface] parts"},
		{"a second [Peer]", good + "[Peer]\nPublicKey = " + keyA + "\nAllowedIPs = 10.9.0.0/24\n", "it has two [Peer] parts"},
		{"a part nobody knows", good + "[Script]\nRun = calc.exe\n", "it has a part that isn't [Interface] or [Peer]"},
		{"a part with something after it", strings.Replace(good, "[Peer]", "[Peer] PostUp = calc.exe", 1), "it has a part that isn't [Interface] or [Peer]"},
		{"a setting before any part", "PostUp = calc.exe\n" + good, form},
		{"a line without =", with("PostUp calc.exe"), form},
		{"a value that is missing", with("MTU ="), "a value is missing"},
		{"a value that is a comment", with("MTU = # 1400"), "a value is missing"},
		{"a setting twice", good + "Endpoint = 192.0.2.1:1\n", "it says something twice"},
		{"a key twice", with("PrivateKey = " + keyB), "it says something twice"},
		{"a key with a program after its line", is("PrivateKey", keyA+"\nPostUp = calc.exe"), unused},
		{"a key that is too short", is("PrivateKey", keyA[1:]), "PrivateKey isn't a key"},
		{"a key without its end", is("PrivateKey", strings.TrimSuffix(keyA, "=")), "PrivateKey isn't a key"},
		{"a key with bits too many", is("PublicKey", keyA[:42]+"9="), "PublicKey isn't a key"},
		{"a key of nothing but zeros", is("PublicKey", strings.Repeat("A", 43)+"="), "PublicKey isn't a key"},
		{"a key that is a command", is("PublicKey", "$(calc.exe)"), "PublicKey isn't a key"},
		{"a shared key that isn't one", is("PresharedKey", "none"), "PresharedKey isn't a key"},
		{"Endpoint: a command", is("Endpoint", "$(calc.exe):51820"), place},
		{"Endpoint: a command after a name", is("Endpoint", "server.example&calc.exe:51820"), place},
		{"Endpoint: a file on another computer", is("Endpoint", `\\server.example\share:51820`), place},
		{"Endpoint: an option", is("Endpoint", "-oProxy:51820"), place},
		{"Endpoint: a number that isn't an address", is("Endpoint", "0x7f.1:51820"), place},
		{"Endpoint: part of an address", is("Endpoint", "192.0.2:51820"), place},
		{"Endpoint: zeros before a number", is("Endpoint", "192.0.2.010:51820"), place},
		{"Endpoint: a name with an empty part", is("Endpoint", "server..example:51820"), place},
		{"Endpoint: a name that ends with a point", is("Endpoint", "server.example.:51820"), place},
		{"Endpoint: a part of 64 letters", is("Endpoint", strings.Repeat("a", 64)+".example:51820"), place},
		{"Endpoint: a name of 254 letters", is("Endpoint", strings.Repeat("a.", 126)+"aa:51820"), place},
		{"Endpoint: letters that aren't ASCII", is("Endpoint", "sérver.example:51820"), place},
		{"Endpoint: nothing before the port", is("Endpoint", ":51820"), place},
		{"Endpoint: IPv6 without brackets", is("Endpoint", "2001:db8::1:51820"), place},
		{"Endpoint: IPv4 in brackets", is("Endpoint", "[192.0.2.1]:51820"), place},
		{"Endpoint: IPv6 with a zone", is("Endpoint", "[fe80::1%eth0]:51820"), place},
		{"Endpoint: IPv4 inside IPv6", is("Endpoint", "[::ffff:127.0.0.1]:51820"), place},
		{"Endpoint: IPv4 inside IPv6, in hex", is("Endpoint", "[::ffff:7f00:1]:51820"), place},
		{"AllowedIPs: IPv4 inside IPv6, in hex", is("AllowedIPs", "::ffff:a00:1/128"), "AllowedIPs isn't an address"},
		{"AllowedIPs: IPv4 inside IPv6", is("AllowedIPs", "::10.0.0.1/128"), "AllowedIPs isn't an address"},
		{"Endpoint: this computer, over IPv6", is("Endpoint", "[::1]:51820"), place},
		{"Endpoint: this computer", is("Endpoint", "127.0.0.1:51820"), "Endpoint isn't a server's address"},
		{"Endpoint: any address", is("Endpoint", "0.0.0.0:51820"), "Endpoint isn't a server's address"},
		{"Endpoint: everybody", is("Endpoint", "255.255.255.255:51820"), "Endpoint isn't a server's address"},
		{"Endpoint: no port", is("Endpoint", "server.example"), "Endpoint has no port"},
		{"Endpoint: port 0", is("Endpoint", "server.example:0"), "Endpoint has no port"},
		{"Endpoint: no such port", is("Endpoint", "server.example:99999"), "Endpoint has no port"},
		{"Endpoint: a port with a sign", is("Endpoint", "server.example:+51820"), "Endpoint has no port"},
		{"Endpoint: a port with a zero before it", is("Endpoint", "server.example:051820"), "Endpoint has no port"},
		{"Address: garbage", is("Address", "10.66.0.2/24, fd66:::2/64"), "Address isn't an address"},
		{"Address: this computer's own", is("Address", "127.0.0.2/8"), "Address isn't an address"},
		{"Address: a group's", is("Address", "ff02::1/64"), "Address isn't an address"},
		{"Address: the whole internet", is("Address", "10.66.0.2/0"), "Address isn't an address"},
		{"Address: too long a prefix", is("Address", "10.66.0.2/33"), "Address isn't an address"},
		{"Address: a prefix with a zero before it", is("Address", "10.66.0.2/024"), "Address isn't an address"},
		{"Address: with a zone", is("Address", "fe80::1%12/64"), "Address isn't an address"},
		{"Address: seventeen", is("Address", strings.TrimSuffix(strings.Repeat("10.66.0.2/24,", 17), ",")), "too many addresses in Address"},
		{"AllowedIPs: garbage", is("AllowedIPs", "0.0.0.0/0, `calc.exe`, *"), "AllowedIPs isn't an address"},
		{"AllowedIPs: an end that is missing", is("AllowedIPs", "0.0.0.0/0,"), "AllowedIPs isn't an address"},
		{"AllowedIPs: 257", is("AllowedIPs", strings.TrimSuffix(strings.Repeat("10.0.0.0/8,", 257), ",")), "too many addresses in AllowedIPs"},
		{"AllowedIPs: 257, a line each", good + strings.Repeat("AllowedIPs = 10.0.0.0/8\n", 255), "too many addresses in AllowedIPs"},
		{"DNS: a command", is("DNS", "10.66.0.1 & calc.exe"), "DNS isn't an address"},
		{"DNS: a domain to search in", is("DNS", "10.66.0.1, corp.example"), "DNS isn't an address"},
		{"DNS: this computer", is("DNS", "127.0.0.1"), "DNS isn't an address"},
		{"MTU: a number out of this world", with("MTU = 99999999999999999999"), "MTU isn't a number from 1280 to 9000"},
		{"MTU: too small", with("MTU = 576"), "MTU isn't a number from 1280 to 9000"},
		{"MTU: in hex", with("MTU = 0x578"), "MTU isn't a number from 1280 to 9000"},
		{"PersistentKeepalive: below zero", is("PersistentKeepalive", "-1"), "PersistentKeepalive isn't a number"},
		{"PersistentKeepalive: too much", is("PersistentKeepalive", "65536"), "PersistentKeepalive isn't a number"},
		{"a line of 1 MB", good + strings.Repeat("a", 1000000), "it's too long"},
		{"a comment that is too long", good + "# " + strings.Repeat("a", 5000) + "\n", "a line is too long"},
		{"nothing at all", "", "it has no PrivateKey"},
		{"no [Peer]", good[:strings.Index(good, "[Peer]")], "its [Peer] isn't whole"},
		{"no Address", strings.Replace(good, "Address =", "# Address =", 1), "it has no Address"},
		{"no Endpoint", strings.Replace(good, "Endpoint =", "# Endpoint =", 1), "it has no Endpoint"},
		{"no AllowedIPs", strings.Replace(good, "AllowedIPs =", "# AllowedIPs =", 1), "its [Peer] isn't whole"},
		{"in UTF-16", "\xff\xfe[\x00I\x00n\x00", ctrl},
		{"with a mark before it", "\xef\xbb\xbf" + good, form},
	}
	for c := range 0x20 {
		if c != '\n' && c != '\t' {
			l = append(l, bad{fmt.Sprintf("the control character %#x", c), is("DNS", "10.66.0.1"+string(rune(c))), ctrl})
		}
	}
	return append(l, bad{"the control character 0x7f", is("DNS", "10.66.0.1\x7f"), ctrl})
}

func TestHostileProfiles(t *testing.T) {
	if _, err := readProfile(good); err != nil {
		t.Fatalf("the good one they are made from isn't taken: %v", err)
	}
	names := map[string]bool{}
	for _, h := range hostile() {
		if names[h.name] || h.text == good {
			t.Errorf("%s: twice, or nothing is wrong with it", h.name)
		}
		names[h.name] = true
		_, err := readProfile(h.text)
		if want := "this profile can't be used: " + h.why; err == nil || err.Error() != want || codeOf(err) != codeProfile {
			t.Errorf("%s: expected [%s], got [%v]", h.name, want, err)
		}
	}
	if len(names) < 100 {
		t.Errorf("only %d of them", len(names))
	}
}

func TestGoodProfiles(t *testing.T) {
	many := "AllowedIPs = 2001:db8:1111:2222:3333:4444:5555:0/112" + strings.Repeat(", 2001:db8:1111:2222:3333:4444:5555:0/112", 63) + "\n"
	for name, text := range map[string]string{
		"as it comes":                 good,
		"without spaces":              strings.ReplaceAll(good, " = ", "="),
		"with tabs, a comment, no nl": strings.TrimSuffix(strings.ReplaceAll(good, " = ", "\t=\t"), "\n") + " # é家",
		"by address":                  is("Endpoint", "192.0.2.1:51820"),
		"by IPv6 address":             is("Endpoint", "[2001:DB8::1]:51820"),
		"one word for a name":         is("Endpoint", "server:1"),
		"addresses without a prefix":  is("Address", "10.66.0.2"),
		"no name server":              strings.Replace(good, "DNS =", "# DNS =", 1),
		"MTU":                         with("MTU = 1420"),
		"keepalive off":               is("PersistentKeepalive", "off"),
		"256 long ways":               is("AllowedIPs", "0.0.0.0/0") + many + many + many + strings.Replace(many, ", 2001:db8:1111:2222:3333:4444:5555:0/112", "", 1),
	} {
		p, err := readProfile(text)
		if err != nil {
			t.Errorf("%s: %v", name, err)
			continue
		}
		// what is written is taken again, and is the same: at the computer's next start nothing may be refused that was accepted
		again, err := readProfile(p.text())
		if err != nil || again.text() != p.text() {
			t.Errorf("%s: written as\n%s\nand read again: %v", name, p.text(), err)
		}
	}
	p, _ := readProfile(good)
	want := "[Interface]\nPrivateKey = " + keyA + "\nAddress = 10.66.0.2/24, fd66::2/64\nDNS = 10.66.0.1\n\n[Peer]\nPublicKey = " + keyB + "\nPresharedKey = " + keyA +
		"\nEndpoint = server.example:51820\nAllowedIPs = 0.0.0.0/0, ::/0\nPersistentKeepalive = 25\n"
	if p.text() != want {
		t.Errorf("written as\n%s", p.text())
	}
}

// What WireGuard's service gets decides whether its firewall blocks: with a /0 it does, with halves it doesn't.
func TestWays(t *testing.T) {
	at := netip.MustParseAddr("192.0.2.1")
	const blocks, open = "0.0.0.0/0, ::/0", "0.0.0.0/1, 128.0.0.0/1, ::/1, 8000::/1"
	for ways, want := range map[string][2]string{
		"0.0.0.0/0, ::/0":                      {blocks, open},
		"0.0.0.0/0":                            {blocks, open}, // (IPv4 only: IPv6 doesn't go past it)
		"::/0":                                 {blocks, open},
		"1.2.3.4/0":                            {blocks, open}, // (WireGuard's service wouldn't block with it as it's written)
		"0.0.0.0/1, 128.0.0.0/1":               {blocks, open},
		"8000::/1, 10.0.0.0/8, ::/1":           {blocks, open},
		"0.0.0.0/0, 10.0.0.0/8":                {blocks, open},
		"10.66.0.0/24, fd66::/64":              {"", "10.66.0.0/24, fd66::/64"},
		"0.0.0.0/1, 8000::/1":                  {"", "0.0.0.0/1, 8000::/1"},
		"0.0.0.0/1, 128.0.0.0/2, 192.0.2.0/24": {"", "0.0.0.0/1, 128.0.0.0/2, 192.0.2.0/24"},
	} {
		p, err := readProfile(is("AllowedIPs", ways))
		if err != nil {
			t.Fatal(ways, err)
		}
		for i, block := range []bool{true, false} {
			q, err := p.tunnel(block, at)
			switch {
			case want[i] == "":
				if codeOf(err) != codeBlock || err == nil {
					t.Errorf("%s with the block: not refused (%v)", ways, err)
				}
			case err != nil || join(q.allowed) != want[i] || q.host != "192.0.2.1" || join(q.addresses) != "10.66.0.2/32, fd66::2/128":
				t.Errorf("%s, block %v: %v, %v", ways, block, q, err)
			}
		}
		if join(p.allowed) == join(halves) || p.host != "server.example" || join(p.addresses) != "10.66.0.2/24, fd66::2/64" {
			t.Errorf("%s: what is kept was changed", ways)
		}
	}
	if !slices.IsSortedFunc(halves, func(a, b netip.Prefix) int { return a.Addr().Compare(b.Addr()) }) {
		t.Error("the halves were changed")
	}
}
