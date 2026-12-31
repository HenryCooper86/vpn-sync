package core

import (
	"context"
	"encoding/binary"
	"io"
	"math/rand/v2"
	"net/netip"
	"time"

	"github.com/xtls/xray-core/app/routing"
	"github.com/xtls/xray-core/common"
	xctx "github.com/xtls/xray-core/common/ctx"
	xnet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/net/cnc"
	"github.com/xtls/xray-core/common/protocol"
	"github.com/xtls/xray-core/common/session"
	"golang.org/x/net/dns/dnsmessage"
)

// These VPNs have no handshake that says that the server is there, and Xray's having started says nothing about it.
// Something that came through the tunnel does. When nothing did for a while, a name server is asked something through the
// tunnel, and its answer is the server's too.
var (
	quiet     = 60 * time.Second // so long after the last sign of it the server is asked
	patience  = 5 * time.Second  // so long each name server has to answer; from the second time on three times that
	soonest   = time.Second      // after no answer it's asked again: after this, after twice this and so on, up to quiet
	resolvers = []netip.AddrPort{netip.MustParseAddrPort("1.1.1.1:53"), netip.MustParseAddrPort("8.8.8.8:53")}
)

// look is what does that, for one run.
type look struct {
	cancel context.CancelFunc
	done   chan struct{}
}

func lookAt(i *instance, x *xrayTunnel) *look {
	ctx, cancel := context.WithCancel(i.Ctx)
	l := &look{cancel, make(chan struct{})}
	from := int64(time.Since(began)) // (what came before was on another network)
	go func() {
		defer close(l.done)
		for wait, failed := time.Duration(0), 0; ; {
			select {
			case <-ctx.Done():
				return
			case <-time.After(wait):
			}
			if last := x.rose.Load(); last >= from {
				if past := time.Since(began) - time.Duration(last); past < quiet {
					wait, failed = quiet-past, 0
					continue
				}
			}
			if answers(ctx, i.Dispatcher, patience*time.Duration(1+2*min(failed, 1))) {
				x.serverAnswered()
				wait, failed = quiet, 0
			} else {
				wait = min(soonest<<min(failed, 16), quiet)
				failed++
			}
		}
	}()
	return l
}

func (l *look) stop() {
	l.cancel()
	<-l.done
}

// answers asks the name servers, one after the other, and says whether one of them answered.
func answers(ctx context.Context, d routing.Dispatcher, patience time.Duration) bool {
	for _, at := range resolvers {
		if ctx.Err() == nil && answersFrom(ctx, d, at, patience) {
			return true
		}
	}
	return false
}

// answersFrom asks one, over TCP. What comes back counts when it is the answer to this question, and not when something
// only takes the connection: that can be a server that isn't the person's, or one that has no way out.
func answersFrom(ctx context.Context, d routing.Dispatcher, at netip.AddrPort, patience time.Duration) bool {
	ctx, cancel := context.WithTimeout(ctx, patience)
	defer cancel()
	ctx = session.ContextWithInbound(xctx.ContextWithID(ctx, session.NewID()),
		&session.Inbound{Name: "look", Tag: "look", CanSpliceCopy: 3, User: &protocol.MemoryUser{}})
	link, err := d.Dispatch(ctx, xnet.TCPDestination(xnet.IPAddress(at.Addr().AsSlice()), xnet.Port(at.Port())))
	if err != nil {
		return false
	}
	c := cnc.NewConnection(cnc.ConnectionInputMulti(link.Writer), cnc.ConnectionOutputMulti(link.Reader))
	defer c.Close()
	defer context.AfterFunc(ctx, func() {
		common.Interrupt(link.Writer)
		common.Interrupt(link.Reader)
	})()

	// which name servers there are for the root: every one of them knows, and it says nothing about the person
	question := dnsmessage.Question{Name: dnsmessage.MustNewName("."), Type: dnsmessage.TypeNS, Class: dnsmessage.ClassINET}
	id := uint16(rand.Uint32())
	m := dnsmessage.Message{Header: dnsmessage.Header{ID: id, RecursionDesired: true}, Questions: []dnsmessage.Question{question}}
	b, err := m.AppendPack(make([]byte, 2, 64))
	if err != nil {
		return false
	}
	binary.BigEndian.PutUint16(b, uint16(len(b)-2))
	if _, err := c.Write(b); err != nil {
		return false
	}
	var size [2]byte
	if _, err := io.ReadFull(c, size[:]); err != nil {
		return false
	}
	b = make([]byte, binary.BigEndian.Uint16(size[:]))
	if _, err := io.ReadFull(c, b); err != nil {
		return false
	}
	var p dnsmessage.Parser
	h, err := p.Start(b)
	if err != nil || h.ID != id || !h.Response {
		return false
	}
	q, err := p.Question()
	return err == nil && q == question
}
