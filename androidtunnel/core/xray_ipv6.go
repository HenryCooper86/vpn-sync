package core

import (
	"encoding/binary"

	"golang.org/x/sys/unix"
)

// Xray's types carry no IPv6. The apps route all of it into the tun all the same, so that none goes past the VPN, and it
// ends here, before Xray sees it: Xray would pass it on to the server, which may have no way there, and would take a TCP
// connection on the device at once, so that an app waits for it instead of using IPv4. Every such packet is answered as a
// router without a route answers it, and the app goes on with IPv4 at once.

const (
	ipv6Header  = 40
	icmpv6      = 58
	ipv6Minimum = 1280 // what an ICMPv6 error may be at most, with all its headers
)

// refuse tells the sender of a packet that isn't IPv4 that it goes nowhere, when it is one to say that of. It waits for
// nothing: a reply that the tun has no room for is lost, as any packet may be.
func (t *runTun) refuse(packet []byte) {
	b := packets.Get().(*[]byte)
	defer packets.Put(b)
	if *b = noRoute((*b)[:0], packet); len(*b) == 0 {
		return
	}
	raw, err := t.file.SyscallConn()
	if err != nil {
		return
	}
	// (the descriptor doesn't block. A Write of the file's would wait until there is room, and so would nothing be read)
	raw.Control(func(fd uintptr) { unix.Write(int(fd), *b) })
}

// noRoute adds to reply the ICMPv6 "no route to destination" for packet, and nothing when it gets no answer: what isn't
// a whole IPv6 packet, an ICMPv6 error, and what comes from or goes to nobody in particular.
func noRoute(reply, packet []byte) []byte {
	if len(packet) < ipv6Header || packet[0]>>4 != 6 {
		return reply
	}
	size := ipv6Header + int(binary.BigEndian.Uint16(packet[4:]))
	if size > len(packet) {
		return reply
	}
	packet = packet[:size]
	from, to := [16]byte(packet[8:24]), [16]byte(packet[24:40])
	// (ff00::/8 is many at once, :: is nobody)
	if from[0] == 0xff || to[0] == 0xff || from == [16]byte{} || to == [16]byte{} || !mayBeAnswered(packet) {
		return reply
	}
	quoted := packet[:min(len(packet), ipv6Minimum-ipv6Header-8)]
	start, length := len(reply), 8+len(quoted)
	reply = append(reply, 0x60, 0, 0, 0, byte(length>>8), byte(length), icmpv6, 64)
	reply = append(append(reply, to[:]...), from[:]...)
	reply = append(reply, 1, 0, 0, 0, 0, 0, 0, 0) // destination unreachable, no route; checksum; unused
	reply = append(reply, quoted...)
	// the checksum is over the two addresses, the length, the protocol and the message
	sum := uint32(length + icmpv6)
	for b := reply[start+8:]; len(b) > 0; b = b[min(2, len(b)):] {
		sum += uint32(b[0]) << 8
		if len(b) > 1 {
			sum += uint32(b[1])
		}
	}
	for sum > 0xffff {
		sum = sum>>16 + sum&0xffff
	}
	binary.BigEndian.PutUint16(reply[start+ipv6Header+2:], ^uint16(sum))
	return reply
}

// mayBeAnswered looks behind the extension headers of a whole IPv6 packet: an ICMPv6 error is never answered with one.
// Nor is a later fragment, which doesn't say what it is part of (the first one was answered), nor a packet whose headers
// are cut off.
func mayBeAnswered(packet []byte) bool {
	next, rest := packet[6], packet[ipv6Header:]
	for {
		switch next {
		case 0, 43, 60: // hop-by-hop options, routing, destination options
			if len(rest) < 8 || len(rest) < 8+8*int(rest[1]) {
				return false
			}
			next, rest = rest[0], rest[8+8*int(rest[1]):]
		case 44: // a fragment
			if len(rest) < 8 || binary.BigEndian.Uint16(rest[2:])&^7 != 0 {
				return false
			}
			next, rest = rest[0], rest[8:]
		case icmpv6:
			return len(rest) > 0 && rest[0] >= 128 // (below are the errors)
		default:
			return true
		}
	}
}
