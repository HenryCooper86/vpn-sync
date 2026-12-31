package core

import (
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/netip"
	"regexp"
	"strconv"
	"strings"

	"github.com/xtls/xray-core/app/proxyman"
	xnet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/protocol"
	"github.com/xtls/xray-core/common/serial"
	"github.com/xtls/xray-core/core/configpb"
	"github.com/xtls/xray-core/proxy/hysteria"
	"github.com/xtls/xray-core/proxy/shadowsocks_2022"
	"github.com/xtls/xray-core/proxy/vless"
	vlessout "github.com/xtls/xray-core/proxy/vless/outbound"
	"github.com/xtls/xray-core/transport/internet"
	"github.com/xtls/xray-core/transport/internet/finalmask/salamander"
	"github.com/xtls/xray-core/transport/internet/finalmask/udphop"
	hysteriaconn "github.com/xtls/xray-core/transport/internet/hysteria"
	"github.com/xtls/xray-core/transport/internet/reality"
	"github.com/xtls/xray-core/transport/internet/tls"
	"google.golang.org/protobuf/proto"
)

// The settings are written as Xray's own are, and only these of them are known here: a tun, one server, and what is said
// of that server. They aren't handed to Xray's own reader, which knows everything else too: ports to listen on, files to
// read and to write, an API, names to look up. What isn't in these structs is refused, whatever it would do, and what
// Xray gets is put together here from what is in them.
type xrayJSON struct {
	Log *struct {
		Loglevel string `json:"loglevel"`
		Access   string `json:"access"` // (a file's name, unless it is "none")
	} `json:"log"`
	Stats  *struct{} `json:"stats"`
	Policy *struct {
		System *struct {
			Up   bool `json:"statsInboundUplink"`
			Down bool `json:"statsInboundDownlink"`
		} `json:"system"`
	} `json:"policy"`
	Inbounds []struct {
		Tag      string `json:"tag"`
		Protocol string `json:"protocol"`
		Settings struct {
			Name string `json:"name"`
			MTU  int    `json:"mtu"`
		} `json:"settings"`
	} `json:"inbounds"`
	Outbounds []struct {
		Tag      string          `json:"tag"`
		Protocol string          `json:"protocol"`
		Settings json.RawMessage `json:"settings"`
		Stream   json.RawMessage `json:"streamSettings"`
	} `json:"outbounds"`
}

type server struct {
	Address string `json:"address"`
	Port    uint16 `json:"port"`
}

type vlessJSON struct {
	server
	ID         string `json:"id"`
	Encryption string `json:"encryption"`
	Flow       string `json:"flow"`
}

type realityJSON struct {
	Network  string `json:"network"`
	Security string `json:"security"`
	Reality  struct {
		ServerName  string `json:"serverName"`
		Fingerprint string `json:"fingerprint"`
		PublicKey   string `json:"publicKey"`
		ShortID     string `json:"shortId"`
	} `json:"realitySettings"`
}

type hysteriaJSON struct {
	server
	Version int `json:"version"`
}

type hysteriaStreamJSON struct {
	Network  string `json:"network"`
	Security string `json:"security"`
	TLS      struct {
		ServerName string   `json:"serverName"`
		ALPN       []string `json:"alpn"`
		Pin        string   `json:"pinnedPeerCertSha256"`
	} `json:"tlsSettings"`
	Hysteria struct {
		Version int    `json:"version"`
		Auth    string `json:"auth"`
	} `json:"hysteriaSettings"`
	Mask struct {
		UDP []struct {
			Type     string          `json:"type"`
			Settings json.RawMessage `json:"settings"`
		} `json:"udp"`
	} `json:"finalmask"`
}

type salamanderJSON struct {
	Password string `json:"password"`
}

type hopJSON struct {
	Mode     string `json:"mode"`
	Ports    string `json:"remotePorts"`
	Interval string `json:"interval"`
}

type shadowsocksJSON struct {
	server
	Method   string `json:"method"`
	Password string `json:"password"`
}

// xraySettings is what is left of them.
type xraySettings struct {
	mtu    int
	server *configpb.OutboundHandlerConfig
}

var (
	hostName = regexp.MustCompile(`^[A-Za-z0-9]([A-Za-z0-9-]*\.)+[A-Za-z0-9-]*[A-Za-z0-9]$`)
	userID   = regexp.MustCompile(`^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$`)
)

// strictly reads one JSON value that has nothing in it that into doesn't have, and nothing after it.
func strictly(b []byte, into any) error {
	d := json.NewDecoder(bytes.NewReader(b))
	d.DisallowUnknownFields()
	if d.Decode(into) != nil { // (not passed on: it quotes the settings)
		return ErrSettings
	}
	if _, err := d.Token(); !errors.Is(err, io.EOF) {
		return ErrSettings
	}
	return nil
}

// readXray turns the settings into what Xray is started with. Its errors are ErrSettings, and ErrEndpoint when it's the
// server's address.
func readXray(settings string) (xraySettings, error) {
	var none xraySettings
	var c xrayJSON
	if len(settings) > 1<<16 || strictly([]byte(settings), &c) != nil {
		return none, ErrSettings
	}
	if l := c.Log; l != nil && (l.Loglevel != "" && l.Loglevel != "none" || l.Access != "" && l.Access != "none") {
		return none, ErrSettings
	}
	if len(c.Inbounds) != 1 || len(c.Outbounds) != 1 {
		return none, ErrSettings
	}
	in, out := c.Inbounds[0], c.Outbounds[0]
	if in.Tag != "tun" || in.Protocol != "tun" || in.Settings.Name == "" || in.Settings.MTU < 1280 || in.Settings.MTU > 65535 {
		return none, ErrSettings
	}
	read, known := map[string]func(settings, stream []byte) (proto.Message, *internet.StreamConfig, error){
		"vless": readVLESS, "hysteria": readHysteria, "shadowsocks": readShadowsocks,
	}[out.Protocol]
	if !known {
		return none, ErrSettings
	}
	proxy, stream, err := read(out.Settings, out.Stream)
	if err != nil {
		return none, err
	}
	return xraySettings{in.Settings.MTU, &configpb.OutboundHandlerConfig{
		Tag:            out.Tag,
		SenderSettings: serial.ToTypedMessage(&proxyman.SenderConfig{StreamSettings: stream}),
		ProxySettings:  serial.ToTypedMessage(proxy),
	}}, nil
}

// readVLESS is VLESS over Reality with Vision, the one kind of it that the server has over plain TCP.
func readVLESS(settings, stream []byte) (proto.Message, *internet.StreamConfig, error) {
	var v vlessJSON
	var s realityJSON
	if strictly(settings, &v) != nil || strictly(stream, &s) != nil {
		return nil, nil, ErrSettings
	}
	to, err := v.at()
	if err != nil {
		return nil, nil, err
	}
	r := s.Reality
	print := strings.ToLower(r.Fingerprint)
	key, bad := base64.RawURLEncoding.DecodeString(r.PublicKey)
	short := make([]byte, 8)
	if len(r.ShortID) > 16 {
		return nil, nil, ErrSettings
	}
	_, odd := hex.Decode(short, []byte(r.ShortID))
	if !userID.MatchString(v.ID) || v.Encryption != "none" || v.Flow != vless.XRV ||
		s.Network != "tcp" && s.Network != "raw" || s.Security != "reality" || !hostName.MatchString(r.ServerName) ||
		// (these two are Go's own TLS, which Xray doesn't take here either)
		print == "" || print == "unsafe" || print == "hellogolang" || tls.GetFingerprint(print) == nil ||
		bad != nil || len(key) != 32 || odd != nil {
		return nil, nil, ErrSettings
	}
	security := serial.ToTypedMessage(&reality.Config{
		Fingerprint: print, ServerName: r.ServerName, PublicKey: key, ShortId: short,
		// (what Xray does with a stranger's certificate: one look at the site's first page, as a browser would)
		SpiderX: "/", SpiderY: make([]int64, 10),
	})
	return &vlessout.Config{Vnext: &protocol.ServerEndpoint{
		Address: to, Port: uint32(v.Port),
		User: &protocol.User{Account: serial.ToTypedMessage(&vless.Account{Id: v.ID, Flow: v.Flow, Encryption: v.Encryption})},
	}}, &internet.StreamConfig{
		ProtocolName: "raw", SecurityType: security.Type, SecuritySettings: []*serial.TypedMessage{security},
	}, nil
}

// readHysteria is Hysteria2 with the certificate that the server has: without its pin anybody could be the server.
func readHysteria(settings, stream []byte) (proto.Message, *internet.StreamConfig, error) {
	var v hysteriaJSON
	var s hysteriaStreamJSON
	if strictly(settings, &v) != nil || strictly(stream, &s) != nil {
		return nil, nil, ErrSettings
	}
	to, err := v.at()
	if err != nil {
		return nil, nil, err
	}
	pin, bad := hex.DecodeString(s.TLS.Pin)
	if v.Version != 2 || s.Network != "hysteria" || s.Security != "tls" || !hostName.MatchString(s.TLS.ServerName) ||
		len(s.TLS.ALPN) != 1 || s.TLS.ALPN[0] != "h3" || bad != nil || len(pin) != 32 ||
		s.Hysteria.Version != 2 || s.Hysteria.Auth == "" {
		return nil, nil, ErrSettings
	}
	var masks []*serial.TypedMessage
	for i, m := range s.Mask.UDP {
		var mask proto.Message
		switch {
		case m.Type == "salamander" && i == 0:
			var j salamanderJSON
			if strictly(m.Settings, &j) != nil || len(j.Password) < 4 { // (Xray wants that many, and only says so when it dials)
				return nil, nil, ErrSettings
			}
			mask = &salamander.Config{Password: j.Password}
		case m.Type == "udphop" && i == len(s.Mask.UDP)-1: // (Xray wants it to be the last one)
			if mask = readHop(m.Settings); mask == nil {
				return nil, nil, ErrSettings
			}
		default:
			return nil, nil, ErrSettings
		}
		masks = append(masks, serial.ToTypedMessage(mask))
	}
	security := serial.ToTypedMessage(&tls.Config{ServerName: s.TLS.ServerName, NextProtocol: s.TLS.ALPN, PinnedPeerCertSha256: [][]byte{pin}})
	return &hysteria.ClientConfig{Server: &protocol.ServerEndpoint{Address: to, Port: uint32(v.Port)}}, &internet.StreamConfig{
		ProtocolName: "hysteria",
		TransportSettings: []*internet.TransportConfig{{ProtocolName: "hysteria", Settings: serial.ToTypedMessage(
			&hysteriaconn.Config{Auth: s.Hysteria.Auth, UdpIdleTimeout: 60})}},
		SecurityType: security.Type, SecuritySettings: []*serial.TypedMessage{security},
		Udpmasks: masks,
	}, nil
}

// readHop is port hopping: another port of the server's, from another port here, every so many seconds. nil when it's
// something else. (nil itself, not a *udphop.Config that is nil)
func readHop(settings []byte) proto.Message {
	var j hopJSON
	if strictly(settings, &j) != nil || j.Mode != "intervalLocal,intervalRemote" {
		return nil
	}
	from, to, ok := span(j.Interval, 5, 3600)
	if !ok {
		return nil
	}
	c := &udphop.Config{Local: true, Remote: true, IntervalMin: int64(from), IntervalMax: int64(to)}
	for _, r := range strings.Split(j.Ports, ",") {
		from, to, ok := span(r, 1, 65535)
		if !ok || len(c.RemotePorts)+to-from >= 65535 {
			return nil
		}
		for p := from; p <= to; p++ {
			c.RemotePorts = append(c.RemotePorts, uint32(p))
		}
	}
	return c
}

// span is "from-to", or one number.
func span(s string, least, most int) (from, to int, ok bool) {
	a, b, two := strings.Cut(s, "-")
	if !two {
		b = a
	}
	x, bad := strconv.ParseUint(a, 10, 16)
	y, worse := strconv.ParseUint(b, 10, 16)
	from, to = int(x), int(y)
	return from, to, bad == nil && worse == nil && least <= from && from <= to && to <= most
}

// readShadowsocks is Shadowsocks 2022 with the server's key and the device's.
func readShadowsocks(settings, stream []byte) (proto.Message, *internet.StreamConfig, error) {
	var v shadowsocksJSON
	if strictly(settings, &v) != nil || stream != nil {
		return nil, nil, ErrSettings
	}
	to, err := v.at()
	if err != nil {
		return nil, nil, err
	}
	keys := strings.Split(v.Password, ":")
	if v.Method != "2022-blake3-aes-128-gcm" || len(keys) != 2 {
		return nil, nil, ErrSettings
	}
	for _, k := range keys {
		if b, err := base64.StdEncoding.DecodeString(k); err != nil || len(b) != 16 {
			return nil, nil, ErrSettings
		}
	}
	return &shadowsocks_2022.ClientConfig{Address: to, Port: uint32(v.Port), Method: v.Method, Key: v.Password}, nil, nil
}

// at is the server's address: one, never a name. A name would have to be looked up outside the VPN, by Xray.
func (s server) at() (*xnet.IPOrDomain, error) {
	a, err := netip.ParseAddr(s.Address)
	if err != nil || a.Zone() != "" || s.Port == 0 {
		return nil, ErrEndpoint
	}
	// (::ffff:0.0.0.0 is 0.0.0.0, and would be dialed as that: it's asked of the address that is used)
	if a = a.Unmap(); a.IsUnspecified() || a.IsMulticast() {
		return nil, ErrEndpoint
	}
	return xnet.NewIPOrDomain(xnet.IPAddress(a.AsSlice())), nil
}
