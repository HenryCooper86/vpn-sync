package core

import (
	"context"
	"errors"

	"github.com/xtls/xray-core/app/dispatcher"
	"github.com/xtls/xray-core/app/policy"
	"github.com/xtls/xray-core/app/proxyman/inbound"
	"github.com/xtls/xray-core/app/proxyman/outbound"
	"github.com/xtls/xray-core/app/router"
	"github.com/xtls/xray-core/app/stats"
	"github.com/xtls/xray-core/common/serial"
	"github.com/xtls/xray-core/core/runtime"
	"github.com/xtls/xray-core/proxy"
	"github.com/xtls/xray-core/proxy/hysteria"
	"github.com/xtls/xray-core/proxy/shadowsocks_2022"
	xtun "github.com/xtls/xray-core/proxy/tun"
	vlessout "github.com/xtls/xray-core/proxy/vless/outbound"
	"google.golang.org/protobuf/proto"
)

// instance is Xray from the tun to the server, once. It is put together here from Xray's own parts, only those that are
// needed: Xray's core package has every protocol, transport and app of Xray's in it, and would make the library twice as
// large. There are no rules in its router, so everything goes to the one server.
type instance struct {
	*runtime.Instance
	in    *xtun.Handler
	stack xtun.Stack
}

func newInstance(t xtun.Tun, c xraySettings, up, down stats.Counter) (*instance, error) {
	s := runtime.NewInstance(context.Background())
	i := &instance{Instance: s}
	if err := i.build(t, c, up, down); err != nil {
		s.Close()
		return nil, err
	}
	return i, nil
}

func (i *instance) build(t xtun.Tun, c xraySettings, up, down stats.Counter) (err error) {
	s := i.Instance
	if s.Policy, err = policy.New(s.Ctx, &policy.Config{}); err != nil {
		return err
	}
	if s.Stats, err = stats.NewManager(s.Ctx, &stats.Config{}); err != nil {
		return err
	}
	if s.Outbound, err = outbound.New(s.Ctx, nil); err != nil {
		return err
	}
	s.Router = new(router.Router)
	d := new(dispatcher.DefaultDispatcher)
	d.Init(s.Outbound, s.Router, s.Policy, s.Stats, nil)
	s.Dispatcher = d
	s.AddComponents(s.Policy, s.Stats, d, s.Outbound)

	out, err := outbound.NewHandler(s.Ctx, c.server, s.Policy, s.Stats, newServer)
	if err != nil {
		return err
	}
	if err = s.Outbound.AddHandler(s.Ctx, out); err != nil {
		return errors.Join(err, out.Close())
	}

	// (what a tun's own handler reads from the inbound that it's in: here only where to count)
	ctx := inbound.ContextWithHandler(s.Ctx, &inbound.AlwaysOnInboundHandler{Tag: "tun", UplinkCounter: up, DownlinkCounter: down})
	if i.in, err = xtun.New(ctx, &xtun.Config{Name: "tun", MTU: uint32(c.mtu)}); err != nil {
		return err
	}
	// The handler isn't started: it would take the descriptor from the process's environment and work with a copy of it.
	i.stack, err = xtun.NewStack(s.Ctx, xtun.StackOptions{
		Tun: t, MTU: uint32(c.mtu), IdleTimeout: s.Policy.ForLevel(0).Timeouts.ConnectionIdle,
	}, i.in)
	return err
}

func newServer(ctx context.Context, settings *serial.TypedMessage) (proxy.Outbound, proto.Message, error) {
	c, err := settings.GetInstance()
	if err != nil {
		return nil, nil, err
	}
	var p proxy.Outbound
	switch c := c.(type) {
	case *vlessout.Config:
		p, err = vlessout.New(ctx, c)
	case *hysteria.ClientConfig:
		p, err = hysteria.NewClient(ctx, c)
	case *shadowsocks_2022.ClientConfig:
		p, err = shadowsocks_2022.NewClient(ctx, c)
	default:
		err = ErrSettings
	}
	return p, c, err
}

func (i *instance) start() error {
	if err := i.Instance.Start(); err != nil {
		return err
	}
	return i.stack.Start()
}

// close ends everything that goes through it. Its tun has to be closed too, or its last goroutine goes on reading there.
func (i *instance) close() {
	i.in.Close()    // (no new connection to the server)
	i.stack.Close() // (and the device's own end, so that its apps know and try again)
	i.Instance.Close()
}
