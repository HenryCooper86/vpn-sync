package core

import (
	"github.com/amnezia-vpn/amneziawg-go/v3/conn"
	"github.com/amnezia-vpn/amneziawg-go/v3/device"
	lib "github.com/amnezia-vpn/amneziawg-go/v3/tun"
)

// awgBind is wg.go's wgBind over again: AmneziaWG's packages are copies of WireGuard's, with types of their own.
type awgBind struct {
	conn.Bind
	guard guard
}

func (b awgBind) Open(port uint16) ([]conn.ReceiveFunc, uint16, error) {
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

func startAmneziaWG(fd int, settings string, g guard) (Core, error) {
	t, err := newTun[lib.Event](fd)
	if err != nil {
		return nil, err
	}
	// (no log at all: its lines have the settings in them)
	log := &device.Logger{Verbosef: device.DiscardLogf, Errorf: device.DiscardLogf}
	return bringUp(device.NewDevice(t, awgBind{conn.NewStdNetBind(), g}, log), settings)
}
