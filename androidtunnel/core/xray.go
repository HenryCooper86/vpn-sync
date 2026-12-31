package core

import (
	"os"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/sys/unix"
)

// xrayTunnel is a tunnel with Xray: Reality, Hysteria2 or Shadowsocks. The tun stays open for as long as it is up, and
// Xray is started anew on it when the network changes: meanwhile what the device sends waits there, or is lost, and
// doesn't go another way.
type xrayTunnel struct {
	settings xraySettings
	tun      *os.File

	mu  sync.Mutex // a change of the network, the end of the tun and Close, one after the other
	run *run       // nil while there is none

	closed, ended  atomic.Bool
	received, sent counter
	answered       atomic.Int64 // when, in milliseconds since 1970
	rose           atomic.Int64 // the same moment, as the time since began: that doesn't change with the device's clock
}

// run is Xray from one change of the network to the next.
type run struct {
	*instance
	tun  *runTun
	look *look
}

var began = time.Now()

// counter is what Xray counts with.
type counter struct {
	n    atomic.Int64
	more func()
}

func (c *counter) Value() int64      { return c.n.Load() }
func (c *counter) Set(n int64) int64 { return c.n.Swap(n) }
func (c *counter) Add(n int64) int64 {
	if n > 0 && c.more != nil {
		c.more()
	}
	return c.n.Add(n) - n
}

func startXray(fd int, settings string, g guard) (Core, error) {
	s, err := readXray(settings)
	if err != nil {
		CloseFd(fd)
		return nil, err
	}
	if err := unix.SetNonblock(fd, true); err != nil { // (else a read wouldn't end)
		CloseFd(fd)
		return nil, ErrTun
	}
	s.mtu = min(s.mtu, mtuOf(fd))
	x := &xrayTunnel{settings: s, tun: os.NewFile(uintptr(fd), "tun")}
	x.received.more = x.serverAnswered
	if x.tun.SetReadDeadline(time.Time{}) != nil { // (nor without this)
		x.tun.Close()
		return nil, ErrTun
	}
	if err := outside.take(x, g); err != nil {
		x.tun.Close()
		return nil, err
	}
	x.mu.Lock() // (the tun can be gone before this is done: end waits for it)
	defer x.mu.Unlock()
	if err := x.up(g); err != nil {
		outside.give(x)
		x.tun.Close()
		return nil, err
	}
	return x, nil
}

// serverAnswered is said when something came from the server, which only it can have sent: the three types all prove that.
func (x *xrayTunnel) serverAnswered() {
	now := time.Now()
	x.rose.Store(int64(now.Sub(began)))
	x.answered.Store(now.UnixMilli())
}

// up starts Xray on the tun. x.mu is held.
func (x *xrayTunnel) up(g guard) error {
	// Xray asks protect when it dials, which is later and on other goroutines. Asked here first, a no is said at once.
	if err := g.now(); err != nil {
		return err
	}
	t := &runTun{file: x.tun, lost: x.end, done: make(chan struct{})}
	i, err := newInstance(t, x.settings, &x.sent, &x.received)
	if err != nil {
		return ErrSettings // (it was all read before: this is a key that is no key, or the like)
	}
	outside.allow(true)
	if i.start() != nil {
		outside.allow(false)
		i.close()
		return ErrOther
	}
	x.run = &run{i, t, lookAt(i, x)}
	return nil
}

// down ends Xray, and returns when nothing of it uses the tun or a socket any more. x.mu is held.
func (x *xrayTunnel) down() {
	r := x.run
	if r == nil {
		return
	}
	x.run = nil
	outside.allow(false)
	r.look.stop()
	// (what it still has to tell the device's apps: not for longer than this, should the tun not take it)
	x.tun.SetWriteDeadline(time.Now().Add(time.Second))
	r.close()
	r.tun.Close()
	x.tun.SetWriteDeadline(time.Time{})
	outside.closeAll()
}

// Stats is what went through the tun, without what the VPN adds. It waits for nothing.
func (x *xrayTunnel) Stats() (Stats, error) {
	switch {
	case x.closed.Load():
		return Stats{}, ErrStopped
	case x.ended.Load():
		return Stats{}, ErrEnded
	}
	return Stats{Received: x.received.Value(), Sent: x.sent.Value(), Answered: x.answered.Load()}, nil
}

func (x *xrayTunnel) NetworkChanged() error {
	x.mu.Lock()
	defer x.mu.Unlock()
	switch {
	case x.closed.Load():
		return ErrStopped
	case x.ended.Load():
		return ErrEnded
	}
	x.down()
	return x.up(outside.guard()) // (with an error there is no Xray now, so nothing goes out until the next change)
}

func (x *xrayTunnel) Close() error {
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.closed.Swap(true) {
		return nil
	}
	x.finish()
	return nil
}

// end is Close when the tun is gone.
func (x *xrayTunnel) end() {
	x.mu.Lock()
	defer x.mu.Unlock()
	if x.closed.Load() || x.ended.Load() {
		return
	}
	x.finish()
	x.ended.Store(true)
}

func (x *xrayTunnel) finish() {
	x.down()
	outside.give(x)
	x.tun.Close() // (does nothing the second time)
}

// runTun is the tun for one run: closing it leaves the descriptor open.
type runTun struct {
	file *os.File
	lost func() // called when the tun itself is gone
	off  atomic.Bool
	once sync.Once
	done chan struct{} // closed when nobody reads any more
}

func (t *runTun) Start() error          { return nil }
func (t *runTun) Name() (string, error) { return "tun", nil }
func (t *runTun) Index() (int, error)   { return 0, ErrOther } // (only asked for what isn't used here)

// ReadPacket gives Xray the next IPv4 packet. Nothing else gets to it: see refuse.
func (t *runTun) ReadPacket(b []byte) ([]byte, error) {
	n, err := t.file.Read(b)
	off := t.off.Load()
	for err == nil && !off {
		if n > 0 && b[0]>>4 == 4 {
			return b[:n], nil
		}
		t.refuse(b[:n])
		n, err = t.file.Read(b)
		off = t.off.Load()
	}
	t.once.Do(func() { // (Xray's stack doesn't read again after an error)
		close(t.done)
		if !off {
			go t.lost()
		}
	})
	return nil, os.ErrClosed
}

var packets = sync.Pool{New: func() any { return new([]byte) }}

func (t *runTun) WritePacket(header, payload []byte) error {
	if t.off.Load() {
		return os.ErrClosed
	}
	b := packets.Get().(*[]byte)
	defer packets.Put(b)
	*b = append(append((*b)[:0], header...), payload...)
	_, err := t.file.Write(*b)
	return err
}

// Close returns when nobody reads from the tun any more, so that the next run's packets are its own.
func (t *runTun) Close() error {
	t.off.Store(true)
	t.file.SetReadDeadline(time.Unix(1, 0)) // (a read that waits ends)
	<-t.done
	return t.file.SetReadDeadline(time.Time{})
}
