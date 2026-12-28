package main

import (
	"net/netip"
	"os"
	"time"

	"github.com/tailscale/wf"
	"golang.org/x/sys/windows"
)

// The block is WireGuard's own service's (its firewall package): rules in Windows' filter that go with the process that made
// them, however it ends. Here are the two it lacks, of the same kind: nothing of either outlives this process.

type wall struct{ s *wf.Session }

func (w *wall) down() {
	if w != nil && w.s != nil {
		w.s.Close()
		w.s = nil
	}
}

var (
	outgoing = []wf.LayerID{wf.LayerALEAuthConnectV4, wf.LayerALEAuthConnectV6}
	incoming = []wf.LayerID{wf.LayerALEAuthRecvAcceptV4, wf.LayerALEAuthRecvAcceptV6}
)

type rule struct {
	name   string
	at     []wf.LayerID
	when   []*wf.Match
	action wf.Action
}

func put(rules []rule) (*wall, error) {
	s, err := wf.New(&wf.Options{Name: "VPN Sync", Description: "VPN Sync's rules while this computer is on the VPN", Dynamic: true})
	if err != nil {
		return nil, err
	}
	w := &wall{s}
	guid, err := windows.GenerateGUID()
	if err == nil {
		err = s.AddSublayer(&wf.Sublayer{ID: wf.SublayerID(guid), Name: "VPN Sync", Weight: 0xffff})
	}
	sub := wf.SublayerID(guid)
	// (those before others count for more)
	for i, r := range rules {
		for _, l := range r.at {
			if err != nil {
				break
			}
			if guid, err = windows.GenerateGUID(); err == nil {
				err = s.AddRule(&wf.Rule{ID: wf.RuleID(guid), Name: "VPN Sync: " + r.name, Layer: l, Sublayer: sub, Weight: uint64(len(rules) - i), Conditions: r.when, Action: r.action})
			}
		}
	}
	if err != nil {
		w.down()
		return nil, err
	}
	return w, nil
}

func equal(f wf.FieldID, v any) *wf.Match {
	return &wf.Match{Field: f, Op: wf.MatchTypeEqual, Value: v}
}

var loopback = []*wf.Match{{Field: wf.FieldFlags, Op: wf.MatchTypeFlagsAllSet, Value: wf.ConditionFlagIsLoopback}}

// onlyTheseNames keeps questions for names to the VPN's own name servers. With the block WireGuard's firewall does this. Without,
// Windows asks the name servers of every network it is in at once, and which pages are looked at would go past the VPN.
func onlyTheseNames(servers []netip.Addr) (*wall, error) {
	port := equal(wf.FieldIPRemotePort, uint16(53))
	rules := []rule{{"name servers on this computer", outgoing, append([]*wf.Match{port}, loopback...), wf.ActionPermit}}
	for _, a := range servers {
		at := outgoing[:1]
		if a.Is6() {
			at = outgoing[1:]
		}
		rules = append(rules, rule{"the VPN's name server", at, []*wf.Match{port, equal(wf.FieldIPRemoteAddress, a)}, wf.ActionPermit})
	}
	rules = append(rules, rule{"no other name server", outgoing, []*wf.Match{port}, wf.ActionBlock})
	var w *wall
	var err error
	for i := range 10 { // (at the computer's start, what these are asked of may not be there yet)
		if i > 0 {
			time.Sleep(500 * time.Millisecond)
		}
		if w, err = put(rules); err == nil {
			break
		}
	}
	return w, err
}

// nothingPast is the block once more, beside WireGuard's, which goes with its tunnel: this one stays until the next tunnel is
// there. Let through is what that lets through: this computer with itself, the tunnel, this program, DHCP, finding the router.
func nothingPast(tunnel uint64) (*wall, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	me, err := wf.AppID(exe)
	if err != nil {
		return nil, err
	}
	both := append(append([]wf.LayerID{}, outgoing...), incoming...)
	v4, v6 := []wf.LayerID{outgoing[0], incoming[0]}, []wf.LayerID{outgoing[1], incoming[1]}
	udp := equal(wf.FieldIPProtocol, wf.IPProtoUDP)
	rules := []rule{
		{"this computer itself", both, loopback, wf.ActionPermit},
		{"the tunnel", both, []*wf.Match{equal(wf.FieldIPLocalInterface, tunnel)}, wf.ActionPermit},
		{"the tunnel's service", both, []*wf.Match{equal(wf.FieldALEAppID, me)}, wf.ActionPermit},
		{"DHCP", v4, []*wf.Match{udp, equal(wf.FieldIPLocalPort, uint16(68)), equal(wf.FieldIPRemotePort, uint16(67))}, wf.ActionPermit},
		{"DHCP", v6, []*wf.Match{udp, equal(wf.FieldIPLocalPort, uint16(546)), equal(wf.FieldIPRemotePort, uint16(547))}, wf.ActionPermit},
	}
	for kind := uint16(133); kind <= 137; kind++ { // (ICMP's type is where a port would be)
		rules = append(rules, rule{"finding the router", v6, []*wf.Match{equal(wf.FieldIPProtocol, wf.IPProtoICMPV6), equal(wf.FieldIPLocalPort, kind)}, wf.ActionPermit})
	}
	return put(append(rules, rule{"nothing else", both, nil, wf.ActionBlock}))
}
