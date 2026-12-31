package core

import (
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	lib "golang.zx2c4.com/wireguard/tun"
)

// wgBind is WireGuard's sockets, each protected before the first packet.
type wgBind struct {
	conn.Bind
	guard guard
}

func (b wgBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
	fns, port, err := b.Bind.Open(port)
	if err != nil {
		return nil, 0, err
	}
	if err := b.guard.all(b.Bind, port, len(fns)); err != nil {
		b.Bind.Close()
		return nil, 0, err
	}
	return fns, port, nil
}

func startWireGuard(fd int, settings string, g guard) (Core, error) {
	t, err := newTun[lib.Event](fd)
	if err != nil {
		return nil, err
	}
	// (no log at all: its lines have the settings in them)
	log := &device.Logger{Verbosef: device.DiscardLogf, Errorf: device.DiscardLogf}
	return bringUp(device.NewDevice(t, wgBind{conn.NewStdNetBind(), g}, log), settings)
}
