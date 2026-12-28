package main

import (
	"fmt"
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
	block bool  // what is up blocks
	came  bool  // it was up
	over  bool  // the tunnel is gone: requests are for the next process
	hold  *wall // the block, for the next one
	until time.Time
	sign  windows.Handle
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
	if s.scm, err = openService(windows.SERVICE_QUERY_STATUS | windows.DELETE); err != nil {
		log.Println("Its own service isn't found:", err)
		return s.nothing()
	}
	free := s.alone()
	w := reason()
	log.Printf("Starting (%s)", [...]string{"asked", "with the computer", "after it ended by itself"}[w])
	s.sweep()
	any := s.drain(false)
	if _, err := os.Lstat(s.k.next()); err == nil && w == crashed {
		w = asked
	}
	had := s.k.begin(w)
	if had == nil {
		unmark(markUp)
		if !any && w != crashed && gone(app) {
			s.leave(app)
		}
		free()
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
	s.drain(true)
	s.mu.Lock()
	s.over = true
	came := s.came
	s.mu.Unlock()
	if came {
		notAgain()
	}
	if !came && w == asked && s.unready() && s.k.again(had.id) && again() {
		// (nothing is answered: whoever asked, or Windows, starts the service again, and a block that is held is held on)
		log.Println("Windows wasn't ready for the new adapter: once more")
		names.down()
		free()
		s.holdOn()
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
	s.holdOn()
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

// drain answers what is in the drop folder; whether anything was.
func (s *service) drain(up bool) (any bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.over {
		return false
	}
	for range 20 {
		text, found, err := takeDrop(s.p.request(), s.owner)
		if !found {
			break
		}
		any = true
		if err != nil {
			log.Println("What is in the drop folder isn't taken:", err)
			// (what can't even be opened or deleted would be there forever)
			time.Sleep(100 * time.Millisecond)
			continue
		}
		r, err := readRequest(text)
		if err != nil {
			log.Println("What is in the drop folder isn't taken:", err)
			continue
		}
		err = s.k.take(r, up)
		if err != nil {
			log.Printf("Asked to %s: %v", r.do, err)
		} else {
			log.Printf("Asked to %s", r.do)
		}
		if err == nil && r.do == "connect" && up && s.block && r.block {
			err = s.holdUp()
		}
		if r.do == "disconnect" {
			s.until = time.Time{}
		}
		s.k.answer(r.id, err)
	}
	return any
}

// sweep deletes requests that were never finished, of a command that was ended by force: there is a private key in them. (A link
// goes itself, not what it leads to.)
func (s *service) sweep() {
	all, _ := os.ReadDir(s.p.drop)
	for _, f := range all {
		if !strings.HasPrefix(f.Name(), "request.") {
			continue
		}
		if i, err := f.Info(); err == nil && time.Since(i.ModTime()) > 5*time.Minute {
			os.Remove(filepath.Join(s.p.drop, f.Name()))
		}
	}
}

// watch: requests that come while it's up.
func (s *service) watch() {
	h, err := windows.FindFirstChangeNotification(s.p.drop, false, windows.FILE_NOTIFY_CHANGE_FILE_NAME)
	for {
		s.drain(true)
		if err != nil || h == windows.InvalidHandle {
			time.Sleep(time.Second)
			continue
		}
		windows.WaitForSingleObject(h, 10000)
		windows.FindNextChangeNotification(h)
	}
}

// arrive says that it's up, once Windows says so of the service: by then the block is there, and the addresses.
func (s *service) arrive() {
	for {
		if st, err := s.scm.Query(); err == nil && st.State == svc.Running && st.ProcessId == s.k.pid {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if !s.block {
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

const holdName = `Global\VPNSyncTunnelHold`

// holdUp blocks before the tunnel goes. This process ends the block again when the next one's is there, when there is no
// next one, or after a while whatever happens: nothing of it is left when the process goes.
func (s *service) holdUp() error {
	s.until = time.Now().Add(45 * time.Second)
	if s.hold != nil {
		return nil
	}
	w, err := nothingPast()
	if err != nil {
		log.Println("The block can't be held:", err)
		remove(s.k.next())
		return fail(codeFailed, "the block can't be kept while connecting again")
	}
	s.hold = w
	if sa, err := security("D:(A;;GA;;;SY)(A;;0x100000;;;AU)"); err == nil {
		name, _ := windows.UTF16PtrFromString(holdName)
		s.sign, _ = windows.CreateEvent(sa, 1, 0, name)
	}
	go func() {
		for {
			time.Sleep(50 * time.Millisecond)
			s.mu.Lock()
			if s.hold == nil || !s.holding() {
				s.letGo()
				s.mu.Unlock()
				return
			}
			s.mu.Unlock()
		}
	}()
	return nil
}

func (s *service) holding() bool {
	if time.Now().After(s.until) {
		return false
	}
	st, err := s.scm.Query()
	if err != nil {
		return false
	}
	_, e := os.Lstat(s.k.next())
	switch {
	case st.ProcessId == s.k.pid || st.State == svc.Stopped:
		return e == nil // (somebody is to start it with this)
	case st.State == svc.Running:
		return false
	}
	return true
}

func (s *service) letGo() {
	s.hold.down()
	s.hold = nil
	if s.sign != 0 {
		windows.CloseHandle(s.sign)
		s.sign = 0
	}
}

func (s *service) holdOn() {
	for {
		s.mu.Lock()
		over := s.hold == nil
		s.mu.Unlock()
		if over {
			return
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// waitHold waits until no process holds the block any more.
func waitHold(most time.Duration) {
	name, _ := windows.UTF16PtrFromString(holdName)
	for end := time.Now().Add(most); time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
		h, err := windows.OpenEvent(windows.SYNCHRONIZE, false, name)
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
// SYSTEM takes itself away. What is in use, this program first, goes when the computer starts again.
func (s *service) leave(app string) {
	log.Printf("%s is gone: so this goes too", app)
	s.k.forget()
	if err := s.scm.Delete(); err != nil {
		log.Println("The service can't be deleted:", err)
		return
	}
	os.RemoveAll(s.p.drop)
	os.Remove(s.p.dll())
	if _, err := clear(s.p.program); err != nil {
		log.Println("Its folder stays:", err)
	}
}
