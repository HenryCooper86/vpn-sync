package main

import (
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
	"golang.zx2c4.com/wireguard/windows/conf"
	"golang.zx2c4.com/wireguard/windows/ringlogger"
	"golang.zx2c4.com/wireguard/windows/services"
	"golang.zx2c4.com/wireguard/windows/tunnel"
	"golang.zx2c4.com/wireguard/windows/tunnel/winipcfg"
)

// service is one process of the service, from its start to its end. WireGuard's tunnel.Run is the service as Windows sees it;
// around it this decides what it connects with, answers requests, and keeps the block while one tunnel makes way for the next.
type service struct {
	p     paths
	k     *keeper
	owner *windows.SID
	scm   *mgr.Service // itself

	mu    sync.Mutex
	block bool   // what is up blocks
	came  bool   // it was up
	over  bool   // the tunnel is gone: requests are for the next process
	hold  *wall  // the block once more, until the next one's is there
	wrong string // what was last wrong with the drop folder, which isn't said again and again
}

func serve() int {
	// (Windows waits half a minute for a service to say something; one that hangs in a file of somebody's is no use)
	slow := time.AfterFunc(25*time.Second, func() { os.Exit(1) })
	p, err := places()
	if err != nil {
		return codeFailed
	}
	if is, err := svc.IsWindowsService(); err != nil || !is {
		return codeUsage
	}
	// (it's the installed one, in a folder of the administrators', or it does nothing as SYSTEM)
	if exe, err := os.Executable(); err != nil || !strings.EqualFold(exe, p.exe()) {
		return codeUsage
	}
	conf.PresetRootDirectory(p.data)
	if err := ringlogger.InitGlobalLogger(filepath.Join(p.data, "log.bin"), "TUN"); err != nil {
		return codeFailed
	}
	s := &service{p: p, k: &keeper{data: p.data, public: p.program, pid: windows.GetCurrentProcessId(), lookup: func(ctx ctx, n string) ([]netip.Addr, error) {
		return net.DefaultResolver.LookupNetIP(ctx, "ip", n)
	}}}
	var app string
	if s.owner, app = readOwner(p); s.owner == nil {
		log.Println("Whose this is isn't known: install it again")
		return s.nothing()
	}
	if s.scm, err = openService(windows.SERVICE_QUERY_STATUS | windows.SERVICE_START | windows.DELETE); err != nil {
		log.Println("Its own service isn't found:", err)
		return s.nothing()
	}
	free := s.alone()
	w := reason()
	log.Printf("Starting (%s)", [...]string{"asked", "with the computer", "after it ended by itself"}[w])
	if err := sweepDrop(p.drop, s.owner); err != nil {
		log.Println("The drop folder isn't looked through:", err)
	}
	any, _ := s.settle(false)
	if _, err := os.Lstat(s.k.next()); err == nil && w == crashed {
		w = asked
	}
	// (when the app was deleted nobody is left who could end what connects with every start of the computer)
	at := there
	if w == boot {
		at = look(app)
	}
	var had *kept
	if at != gone {
		had = s.k.begin(w)
	}
	if at == unsure && had != nil {
		log.Printf("Whether %s is still there can't be told yet: it doesn't connect at this start", app)
		had = nil
	}
	if had == nil {
		unmark(markUp)
		if w == asked && !any {
			at = look(app)
		}
		free()
		if at == gone {
			slow.Stop()
			return s.leave(app)
		}
		return s.nothing()
	}
	mark(markUp)
	names, err := s.prepare(had)
	if err != nil {
		log.Println("It can't connect:", err)
		if w == asked {
			s.k.answer(had.id, fail(codeFailed, "the tunnel didn't come up (%v)", err))
		}
		s.k.ended(w, false)
		free()
		if w == asked {
			unmark(markUp)
		} else {
			svc.Run(serviceName, idle{codeFailed}) // (Windows starts it again)
			return codeFailed
		}
		return s.nothing()
	}
	free()
	slow.Stop()
	s.block = had.block
	go s.watch()
	go s.arrive()
	tunnel.UseFixedGUIDInsteadOfDeterministic = true
	err = tunnel.Run(s.k.conf())
	code := s.exitCode()

	free = s.alone()
	s.settle(true)
	s.mu.Lock()
	s.over = true
	came := s.came
	s.mu.Unlock()
	if came {
		notAgain()
	}
	if !came && w == asked && s.unready() && s.k.again(had.id) && again() {
		// (nothing is answered: whoever asked, or this, or Windows, starts the service again; a block that is held is held on)
		log.Println("Windows wasn't ready for the new adapter: once more")
		names.down()
		free()
		s.holdOn(true)
		return 0
	}
	if !came && w == asked {
		s.k.undo(had.id)
		why := code
		if err != nil {
			why = err.Error()
		} else if why == "" {
			why = "it ended"
		}
		if r, ok := s.k.result(); !ok || r.id == had.id {
			s.k.answer(had.id, fail(codeFailed, "the tunnel didn't come up (%s)", why))
		}
	}
	s.k.ended(w, came)
	// (one that ended with an error Windows starts again, and then it connects with the same: unless it never did, and was asked)
	if code == "" && err == nil || !came && w == asked {
		unmark(markUp)
	}
	names.down()
	free()
	s.holdOn(code != "" || err != nil)
	return 0
}

// prepare writes what WireGuard's service reads and says that something is coming, before it is.
func (s *service) prepare(had *kept) (*wall, error) {
	t, err := had.profile.tunnel(had.block, had.at)
	if err != nil {
		return nil, err
	}
	if err = loadDLL(s.p); err != nil {
		return nil, fmt.Errorf("%s: %w", dllName, err)
	}
	if err = write(s.k.conf(), t.text()); err != nil {
		return nil, err
	}
	if err = s.k.say(status{pid: s.k.pid, id: had.id, block: had.block, start: had.start, peer: had.profile.public}); err != nil {
		return nil, err
	}
	if had.block || len(t.dns) == 0 {
		return nil, nil
	}
	return onlyTheseNames(t.dns)
}

// alone: one process at a time has its hands on the files. (One that has stopped, as Windows sees it, may still tidy up.)
func (s *service) alone() (free func()) {
	name, err := windows.UTF16PtrFromString(filepath.Join(s.p.data, "lock"))
	if err != nil {
		return func() {}
	}
	for range 200 {
		h, err := windows.CreateFile(name, windows.GENERIC_WRITE, 0, nil, windows.OPEN_ALWAYS, windows.FILE_ATTRIBUTE_NORMAL, 0)
		if err == nil {
			return func() { windows.CloseHandle(h) }
		}
		time.Sleep(50 * time.Millisecond)
	}
	return func() {}
}

// drain answers what is in the drop folder; any: whether anything was; stuck: whether something is still there that can't be
// taken now. It doesn't wait for that: whoever has it open would hold up everything else.
func (s *service) drain(up bool) (any, stuck bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.over {
		return false, false
	}
	d, err := openFolder(s.p.drop, 0)
	if err != nil {
		s.complain(err)
		return false, false
	}
	defer windows.CloseHandle(d)
	for range 20 {
		text, found, err := takeDrop(d, "request", s.owner)
		if !found {
			s.wrong = ""
			return any, false
		}
		if err != nil {
			s.complain(err)
			return any, true
		}
		any = true
		r, err := readRequest(text)
		if err != nil {
			log.Println("What is in the drop folder isn't taken:", err)
			continue
		}
		if r.do == "connect" && r.block && up && s.block && s.hold == nil {
			err = fail(codeFailed, "the block can't be kept while connecting again: disconnect first")
		} else {
			err = s.k.take(r, up)
		}
		if err != nil {
			log.Printf("Asked to %s: %v", r.do, err)
		} else {
			log.Printf("Asked to %s", r.do)
		}
		s.k.answer(r.id, err)
	}
	return any, false
}

func (s *service) complain(err error) {
	if s.wrong != err.Error() {
		s.wrong = err.Error()
		log.Println("What is in the drop folder isn't taken:", err)
	}
}

// settle is drain, and again for half a second while something is stuck: whoever wrote it, or a virus scanner, may have it open
// for another moment.
func (s *service) settle(up bool) (any, stuck bool) {
	const most = 500 * time.Millisecond
	for end := time.Now().Add(most); ; time.Sleep(50 * time.Millisecond) {
		was := any
		any, stuck = s.drain(up)
		any = any || was
		if !stuck || time.Now().After(end) {
			return any, stuck
		}
	}
}

// watch: requests that come while it's up, and whether the block is still there.
func (s *service) watch() {
	h, err := windows.FindFirstChangeNotification(s.p.drop, false, windows.FILE_NOTIFY_CHANGE_FILE_NAME)
	for {
		_, stuck := s.settle(true)
		s.guard()
		if err != nil || h == windows.InvalidHandle || stuck {
			time.Sleep(time.Second)
			continue
		}
		windows.WaitForSingleObject(h, 10000)
		windows.FindNextChangeNotification(h)
	}
}

// guard: whoever asks is told that it blocks, so that has to be so. When the rules are gone from Windows' filter this process
// ends as if it had crashed: Windows starts the next at once, which puts them up again before it says anything.
func (s *service) guard() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.block || !s.came || s.over {
		return
	}
	if s.hold == nil {
		s.holdUp() // (it couldn't be put up before)
		return
	}
	if err := s.hold.missing(); err != nil {
		log.Println("The block is gone from Windows' filter, so this ends, to be started again:", err)
		die()
	}
}

var die = func() { os.Exit(1) }

// arrive says that it's up, once Windows says so of the service: by then the block is there, and the addresses.
func (s *service) arrive() {
	for {
		if st, err := s.scm.Query(); err == nil && st.State == svc.Running && st.ProcessId == s.k.pid {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if s.block {
		s.mu.Lock()
		s.holdUp()
		s.mu.Unlock()
	} else {
		if err := beforeOthers(); err != nil {
			log.Println("The tunnel isn't put before the other networks, so names may take long:", err)
		}
		// (WireGuard's service sets the same settings for the packets' size, about now: with what it read before, it may be)
		time.AfterFunc(2*time.Second, func() { beforeOthers() })
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if u, ok := s.k.status(); ok && u.pid == s.k.pid {
		u.since = time.Now().Unix()
		s.k.say(u)
	}
	s.came = true
}

// beforeOthers puts the tunnel before the computer's other networks. WireGuard's service does when it's given a whole /0, which
// it isn't without the block. Windows asks the name servers of the first network first: another's, which the rule about names
// doesn't let it reach, it waits for, twelve seconds for every name.
func beforeOthers() error {
	a, err := adapter()
	if err != nil {
		return err
	}
	for _, family := range []winipcfg.AddressFamily{windows.AF_INET, windows.AF_INET6} {
		i, err := a.InterfaceLUID.IPInterface(family)
		if err == windows.ERROR_NOT_FOUND && family == windows.AF_INET6 {
			continue // (IPv6 is switched off on this computer)
		}
		if err == nil {
			i.UseAutomaticMetric, i.Metric = false, 0
			if family == windows.AF_INET {
				i.SitePrefixLength = 0 // (Windows gives it, and doesn't take it back)
			}
			err = i.Set()
		}
		if err != nil {
			return err
		}
	}
	return nil
}

// exitCode is what WireGuard's service told Windows it ended with; "": that all is well.
func (s *service) exitCode() string {
	st, err := s.scm.Query()
	if err != nil {
		return err.Error()
	}
	if st.Win32ExitCode == 0 {
		return ""
	}
	if st.Win32ExitCode == uint32(windows.ERROR_SERVICE_SPECIFIC_ERROR) {
		return services.Error(st.ServiceSpecificExitCode).Error()
	}
	return windows.Errno(st.Win32ExitCode).Error()
}

// unready: Windows makes an adapter, and says a moment later that there is none, when its network hasn't taken it in yet.
// WireGuard's service waits for that when the computer starts, and only then.
func (s *service) unready() bool {
	st, err := s.scm.Query()
	return err == nil && st.Win32ExitCode == uint32(windows.ERROR_NOT_FOUND)
}

// MARK: the block, from one tunnel to the next

// WireGuard's block goes with its tunnel. So there is one of this program's own beside it, from when it's up until this process
// ends, which is when the next one's is there, when there is no next one, or after a while whatever happens. Nothing of it is
// left when the process goes, however it does.

func holdName(pid uint32) *uint16 {
	n, _ := windows.UTF16PtrFromString(fmt.Sprintf(`Global\VPNSyncTunnelHold.%d`, pid))
	return n
}

// holdUp puts it up. When it can't, WireGuard's block still holds as long as its tunnel is there, and `connect` over it is
// refused; it's tried again (guard).
func (s *service) holdUp() {
	who, err := serviceSID()
	var a *winipcfg.MibIfRow2
	if err == nil {
		a, err = adapter()
	}
	var w *wall
	if err == nil {
		w, err = nothingPast(uint64(a.InterfaceLUID), s.p.exe(), who)
	}
	if err != nil {
		log.Println("The block can't be held yet for when this tunnel makes way for another:", err)
		return
	}
	// (by this a command sees whether this process still blocks)
	if sa, err := security("D:(A;;GA;;;SY)(A;;0x100000;;;AU)"); err == nil {
		windows.CreateEvent(sa, 1, 0, holdName(s.k.pid)) // (goes with the process)
	}
	s.hold = w
}

// serviceSID is who this service is to Windows, beside SYSTEM: nothing but its own process has it (WireGuard's rule asks for the same).
func serviceSID() (*windows.SID, error) {
	g, err := windows.GetCurrentProcessToken().GetTokenGroups()
	if err != nil {
		return nil, err
	}
	want, _, _, err := windows.LookupSID("", `NT SERVICE\`+serviceName)
	if err != nil {
		return nil, err
	}
	for _, x := range g.AllGroups() {
		if x.Attributes&windows.SE_GROUP_ENABLED != 0 && x.Sid.Equals(want) {
			return want, nil
		}
	}
	return nil, errors.New("it doesn't run as its own service")
}

// holding: whether another tunnel is still to come. failed: this one ended with an error, so the service starts again.
func (s *service) holding(failed bool) bool {
	st, err := s.scm.Query()
	if err != nil {
		return false
	}
	if st.State != svc.Stopped && st.ProcessId != s.k.pid {
		u, ok := s.k.status()
		return !(st.State == svc.Running && ok && u.pid == st.ProcessId && u.since > 0)
	}
	if _, err := os.Lstat(s.k.next()); err == nil {
		return true // (somebody is to start it with this)
	}
	_, err = os.Lstat(s.k.profile())
	return failed && err == nil
}

func (s *service) holdOn(failed bool) {
	if s.hold == nil {
		return
	}
	// (Windows starts a service that ended with an error only once its process is gone, and this one stays: so it does it itself)
	var began time.Time
	for end := time.Now().Add(45 * time.Second); time.Now().Before(end) && s.holding(failed); time.Sleep(20 * time.Millisecond) {
		if st, err := s.scm.Query(); failed && err == nil && st.State == svc.Stopped && time.Since(began) > time.Second {
			began = time.Now()
			if err := s.scm.Start(); err != nil {
				log.Println("The service can't be started again:", err)
			}
		}
	}
	s.hold.down()
}

// waitHold waits until that process doesn't block any more.
func waitHold(pid uint32, most time.Duration) {
	for end := time.Now().Add(most); pid != 0 && time.Now().Before(end); time.Sleep(20 * time.Millisecond) {
		h, err := windows.OpenEvent(windows.SYNCHRONIZE, false, holdName(pid))
		if err != nil {
			return
		}
		windows.CloseHandle(h)
	}
}

// MARK: nothing to do

type idle struct{ code uint32 }

func (i idle) Execute(_ []string, _ <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	changes <- svc.Status{State: svc.StartPending}
	return i.code != 0, i.code
}

// nothing: a service that has to say that it started and ended, and connects nothing.
func (s *service) nothing() int {
	log.Println("Nothing to connect with")
	svc.Run(serviceName, idle{0})
	return 0
}

// leave: the app was deleted, which for an app of one person's nobody but that person can do anything about; so what runs as
// SYSTEM takes itself away, and the driver with it. This program is in use and goes when the computer starts again.
func (s *service) leave(app string) int {
	log.Printf("%s is gone: so this goes too", app)
	svc.Run(serviceName, leaving{s})
	return 0
}

type leaving struct{ s *service }

// Execute says that it runs before it does anything: while a service is only starting, Windows may start no other, and taking the
// driver away may need one.
func (l leaving) Execute(_ []string, _ <-chan svc.ChangeRequest, changes chan<- svc.Status) (bool, uint32) {
	changes <- svc.Status{State: svc.StartPending}
	changes <- svc.Status{State: svc.Running}
	s := l.s
	s.k.forget()
	if err := s.scm.Delete(); err != nil {
		log.Println("The service can't be deleted:", err)
		return false, 0
	}
	if err := takeDriver(s.p); err != nil {
		log.Println("WireGuard's driver stays:", err)
	}
	// (the log is in the folder that goes)
	log.SetOutput(io.Discard)
	ringlogger.Global.Close()
	clear(s.p)
	return false, 0
}
