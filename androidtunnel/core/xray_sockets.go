package core

import (
	"context"
	"errors"
	"slices"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/xtls/xray-core/app/dns/types"
	xlog "github.com/xtls/xray-core/common/log"
	xnet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/transport/internet"
	hysteriaconn "github.com/xtls/xray-core/transport/internet/hysteria"
	"github.com/xtls/xray-core/transport/internet/raw"
	"github.com/xtls/xray-core/transport/internet/stat"
)

// sockets is every socket that Xray opens. Xray has one place for all of them in a process, not one for each tunnel, and
// what is put there can't be taken away again. So this is put there once, and knows whose tunnel is up: there can only be
// one with Xray at a time.
type sockets struct {
	internet.DefaultSystemDialer // what opens them, once protect was asked: see control

	once sync.Once

	mu   sync.RWMutex // held for reading while protect is asked, so whoever has it for writing knows that it isn't
	of   *xrayTunnel
	ask  guard
	open bool // sockets may be opened

	keep sync.Mutex
	kept []xnet.Conn
}

var outside sockets

// take makes them t's, unless they are another's.
func (s *sockets) take(t *xrayTunnel, ask guard) error {
	s.once.Do(func() {
		xlog.RegisterHandler(silence{})
		internet.Transports["raw"] = internet.Transport{
			NewConfig: func() any { return new(raw.Config) }, NewDialer: internet.DialerFromFunc(dialRaw)}
		internet.Transports["hysteria"] = internet.Transport{NewConfig: hysteriaconn.NewConfig, NewDialer: hysteriaconn.NewDialer}
		internet.InitSystemDialer(noNames{}, nil)
		_ = internet.RegisterDialerController(s.control)
		internet.UseAlternativeSystemDialer(s) // (it opens them the same way, and asks control: Xray's own is in it)
	})
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.of != nil {
		return ErrBusy
	}
	s.of, s.ask = t, ask
	return nil
}

// give is take undone: protect isn't asked any more once it returned. Nothing happens when they aren't t's.
func (s *sockets) give(t *xrayTunnel) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.of == t {
		s.of, s.ask, s.open = nil, nil, false
	}
}

// guard is what they are protected with.
func (s *sockets) guard() guard {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.ask
}

// allow says whether sockets may be opened from now on. After a no none is on its way to protect either.
func (s *sockets) allow(yes bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.open = yes
}

// control is asked by Xray for each socket, before it is connected and before anything is sent on it. An error is the
// end of that socket.
func (s *sockets) control(_, _ string, c syscall.RawConn) error {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if !s.open {
		return ErrStopped
	}
	if s.ask == nil {
		return nil
	}
	yes := false
	if err := c.Control(func(fd uintptr) { yes = s.ask(int(fd)) }); err != nil || !yes {
		return ErrProtect
	}
	return nil
}

// lookAround is how long, in nanoseconds, Xray may look at a stranger's page: see dialRaw. A test makes it shorter, while
// connections that earlier tests began may still be on their way: so it's read and written as one.
var lookAround atomic.Int64

func init() { lookAround.Store(int64(20 * time.Second)) }

type openedKey struct{}

// dialRaw is raw.Dial, and closes what didn't become a connection. With a stranger's certificate in place of Reality's
// (the server has new keys, or isn't the server) Xray reads the stranger's page, as a browser would, and never closes that
// connection. The device's apps go on trying meanwhile, so there would be more and more of them.
func dialRaw(ctx context.Context, to xnet.Destination, s *internet.MemoryStreamConfig) (stat.Connection, error) {
	var opened xnet.Conn // (by Dial, before raw.Dial returns)
	c, err := raw.Dial(context.WithValue(ctx, openedKey{}, &opened), to, s)
	if err != nil && opened != nil {
		time.AfterFunc(time.Duration(lookAround.Load()), func() { opened.Close() })
	}
	return c, err
}

// Dial is Xray's own way to open one, and remembers it: a tunnel that is closed must leave none open, also not those that
// dialRaw still waits for.
func (s *sockets) Dial(ctx context.Context, from xnet.Address, to xnet.Destination, o *internet.SocketConfig) (xnet.Conn, error) {
	c, err := s.DefaultSystemDialer.Dial(ctx, from, to, o)
	if err != nil {
		return nil, err
	}
	s.mu.RLock()
	defer s.mu.RUnlock()
	if !s.open { // (the tunnel was closed while this one was connecting)
		c.Close()
		return nil, ErrStopped
	}
	s.keep.Lock()
	defer s.keep.Unlock()
	s.kept = append(slices.DeleteFunc(s.kept, isClosed), c)
	if opened, ok := ctx.Value(openedKey{}).(*xnet.Conn); ok {
		*opened = c
	}
	return c, nil
}

// closeAll closes those that Xray left open.
func (s *sockets) closeAll() {
	s.keep.Lock()
	defer s.keep.Unlock()
	for _, c := range s.kept {
		c.Close()
	}
	s.kept = nil
}

func isClosed(c xnet.Conn) bool {
	var of any = c
	if p, ok := c.(*xnet.PacketConnWrapper); ok {
		of = p.PacketConn
	}
	s, ok := of.(syscall.Conn)
	if !ok {
		return false
	}
	raw, err := s.SyscallConn()
	return err != nil || raw.Control(func(uintptr) {}) != nil
}

// noNames looks nothing up: the settings have an address, and what goes through the tunnel is looked up by the device.
type noNames struct{}

func (noNames) LookupIP(context.Context, string, dns.IPOption) ([]xnet.IP, uint32, error) {
	return nil, 0, errors.New("no names here")
}

// silence is Xray's log: it wants nothing, so nothing is even put into words.
type silence struct{}

func (silence) Handle(xlog.Message)     {}
func (silence) Severity() xlog.Severity { return xlog.Severity_Unknown }
