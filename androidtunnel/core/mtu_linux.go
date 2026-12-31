package core

import "golang.org/x/sys/unix"

// mtuOf asks the system for the MTU of fd's interface. (Its socket is only there to ask with: nothing is sent on it.)
func mtuOf(fd int) int {
	i, err := unix.NewIfreq("")
	if err != nil || unix.IoctlIfreq(fd, unix.TUNGETIFF, i) != nil {
		return usualMTU
	}
	if i, err = unix.NewIfreq(i.Name()); err != nil {
		return usualMTU
	}
	s, err := unix.Socket(unix.AF_INET, unix.SOCK_DGRAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return usualMTU
	}
	defer unix.Close(s)
	if unix.IoctlIfreq(s, unix.SIOCGIFMTU, i) != nil || i.Uint32() == 0 || i.Uint32() > 65535 {
		return usualMTU
	}
	return int(i.Uint32())
}
