package main

import (
	"context"
	"io"
	"net"
	"net/netip"
	"os"
	"sync"
	"time"

	"golang.zx2c4.com/wireguard/tun"
	"gvisor.dev/gvisor/pkg/buffer"
	"gvisor.dev/gvisor/pkg/tcpip"
	"gvisor.dev/gvisor/pkg/tcpip/adapters/gonet"
	"gvisor.dev/gvisor/pkg/tcpip/header"
	"gvisor.dev/gvisor/pkg/tcpip/link/channel"
	"gvisor.dev/gvisor/pkg/tcpip/network/ipv4"
	"gvisor.dev/gvisor/pkg/tcpip/stack"
	"gvisor.dev/gvisor/pkg/tcpip/transport/tcp"
	"gvisor.dev/gvisor/pkg/tcpip/transport/udp"
	"gvisor.dev/gvisor/pkg/waiter"
)

const (
	nic     = 1
	atOnce  = 2048 // connections being opened at the same time (a look around home knocks on all its addresses)
	talks   = 512  // UDP conversations at the same time
	silence = 60 * time.Second
)

// network is the tunnel's inside: WireGuard writes the packets it opened here and reads the ones to seal, and what
// they ask for is opened on the real network.
type network struct {
	lan    netip.Prefix
	me     netip.Addr
	stack  *stack.Stack
	link   *channel.Endpoint
	events chan tun.Event
	ctx    context.Context
	stop   context.CancelFunc
	udp    chan struct{}
	once   sync.Once
}

func newNet(me netip.Addr, lan netip.Prefix) (*network, error) {
	n := &network{lan: lan, me: me, events: make(chan tun.Event, 4), udp: make(chan struct{}, talks), link: channel.New(1024, mtu, "")}
	n.ctx, n.stop = context.WithCancel(context.Background())
	n.stack = stack.New(stack.Options{
		NetworkProtocols:   []stack.NetworkProtocolFactory{ipv4.NewProtocol},
		TransportProtocols: []stack.TransportProtocolFactory{tcp.NewProtocol, udp.NewProtocol},
	})
	if err := n.stack.CreateNIC(nic, n.link); err != nil {
		return nil, tcpErr(err)
	}
	if err := n.stack.AddProtocolAddress(nic, tcpip.ProtocolAddress{Protocol: ipv4.ProtocolNumber, AddressWithPrefix: tcpip.AddrFrom4(me.As4()).WithPrefix()}, stack.AddressProperties{}); err != nil {
		return nil, tcpErr(err)
	}
	// packets for home's addresses are answered in their name
	n.stack.SetPromiscuousMode(nic, true)
	n.stack.SetSpoofing(nic, true)
	n.stack.SetRouteTable([]tcpip.Route{{Destination: header.IPv4EmptySubnet, NIC: nic}})
	n.stack.SetTransportProtocolHandler(tcp.ProtocolNumber, tcp.NewForwarder(n.stack, 0, atOnce, n.openTCP).HandlePacket)
	n.stack.SetTransportProtocolHandler(udp.ProtocolNumber, udp.NewForwarder(n.stack, n.openUDP).HandlePacket)
	n.events <- tun.EventUp
	return n, nil
}

type stackError string

func (e stackError) Error() string { return string(e) }
func tcpErr(e tcpip.Error) error   { return stackError(e.String()) }

func target(a tcpip.Address, port uint16) netip.AddrPort {
	return netip.AddrPortFrom(netip.AddrFrom4(a.As4()), port)
}

func (n *network) openTCP(r *tcp.ForwarderRequest) {
	id := r.ID()
	to := target(id.LocalAddress, id.LocalPort)
	if !opens(n.lan, to.Addr()) {
		r.Complete(true)
		return
	}
	d := net.Dialer{Timeout: 4 * time.Second}
	out, err := d.DialContext(n.ctx, "tcp4", to.String())
	if err != nil {
		r.Complete(true)
		return
	}
	var q waiter.Queue
	e, terr := r.CreateEndpoint(&q)
	if terr != nil {
		out.Close()
		r.Complete(true)
		return
	}
	r.Complete(false)
	// (a device that vanished without a word is noticed)
	e.SocketOptions().SetKeepAlive(true)
	in := gonet.NewTCPConn(&q, e)
	defer in.Close()
	defer out.Close()
	done := make(chan struct{})
	go func() {
		io.Copy(out, in)
		out.(*net.TCPConn).CloseWrite()
		close(done)
	}()
	io.Copy(in, out)
	in.CloseWrite()
	<-done
}

func (n *network) openUDP(r *udp.ForwarderRequest) {
	id := r.ID()
	to := target(id.LocalAddress, id.LocalPort)
	if !opens(n.lan, to.Addr()) {
		return
	}
	select {
	case n.udp <- struct{}{}:
	default:
		return
	}
	free := func() { <-n.udp }
	var q waiter.Queue
	e, terr := r.CreateEndpoint(&q)
	if terr != nil {
		free()
		return
	}
	in := gonet.NewUDPConn(&q, e)
	go func() {
		defer free()
		defer in.Close()
		out, err := net.Dial("udp4", to.String())
		if err != nil {
			return
		}
		defer out.Close()
		// it ends when nothing was said in either direction for a while
		done := make(chan struct{}, 2)
		pass := func(to, from net.Conn) {
			defer func() { done <- struct{}{} }()
			b := make([]byte, 65535)
			for {
				k, err := from.Read(b)
				if err != nil {
					return
				}
				until := time.Now().Add(silence)
				in.SetReadDeadline(until)
				out.SetReadDeadline(until)
				if _, err := to.Write(b[:k]); err != nil {
					return
				}
			}
		}
		in.SetReadDeadline(time.Now().Add(silence))
		out.SetReadDeadline(time.Now().Add(silence))
		go pass(out, in)
		go pass(in, out)
		<-done
	}()
}

// tell sends the server one line, from this end's address in the tunnel.
func (n *network) tell(server netip.Addr, line string) {
	c, err := gonet.DialUDP(n.stack,
		&tcpip.FullAddress{NIC: nic, Addr: tcpip.AddrFrom4(n.me.As4())},
		&tcpip.FullAddress{NIC: nic, Addr: tcpip.AddrFrom4(server.As4()), Port: hearing}, ipv4.ProtocolNumber)
	if err != nil {
		return
	}
	defer c.Close()
	c.Write([]byte(line))
}

// WireGuard's side (tun.Device)

func (n *network) File() *os.File           { return nil }
func (n *network) MTU() (int, error)        { return mtu, nil }
func (n *network) Name() (string, error)    { return "home", nil }
func (n *network) Events() <-chan tun.Event { return n.events }
func (n *network) BatchSize() int           { return 1 }

func (n *network) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	p := n.link.ReadContext(n.ctx)
	if p == nil {
		return 0, os.ErrClosed
	}
	defer p.DecRef()
	v := p.ToView()
	defer v.Release()
	k, err := v.Read(bufs[0][offset:])
	if err != nil {
		return 0, err
	}
	sizes[0] = k
	return 1, nil
}

func (n *network) Write(bufs [][]byte, offset int) (int, error) {
	for _, b := range bufs {
		b = b[offset:]
		if len(b) == 0 || b[0]>>4 != 4 {
			continue
		}
		p := stack.NewPacketBuffer(stack.PacketBufferOptions{Payload: buffer.MakeWithData(append([]byte(nil), b...))})
		n.link.InjectInbound(header.IPv4ProtocolNumber, p)
		p.DecRef()
	}
	return len(bufs), nil
}

func (n *network) Close() error {
	n.once.Do(func() {
		n.stop()
		n.stack.Close()
		close(n.events)
	})
	return nil
}
