package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
	"golang.zx2c4.com/wireguard/windows/ringlogger"
	"golang.zx2c4.com/wireguard/windows/tunnel/winipcfg"
)

type ctx = context.Context

const usage = "install [--user SID] [--app PROGRAM] | remove | connect [--block] [--start] | disconnect | start on|off | status | log"

func run(args []string) int {
	// (libraries only from Windows' own folder: this may be started from one that anybody's program can write to)
	windows.SetDefaultDllDirectories(windows.LOAD_LIBRARY_SEARCH_SYSTEM32)
	if len(args) == 1 && args[0] == "service" {
		return serve()
	}
	said, err := command(args)
	if err != nil {
		fmt.Fprintf(os.Stderr, "vpn-sync-tunnel: %v\n", err)
		return codeOf(err)
	}
	fmt.Println(said)
	return 0
}

func command(args []string) (string, error) {
	if len(args) == 0 {
		return "", fail(codeUsage, "%s", usage)
	}
	flags := map[string]string{}
	rest := args[1:]
	for len(rest) > 0 && strings.HasPrefix(rest[0], "--") {
		k := rest[0]
		if _, twice := flags[k]; twice {
			return "", fail(codeUsage, "%s", usage)
		}
		switch {
		case args[0] == "connect" && (k == "--block" || k == "--start"):
			flags[k], rest = "yes", rest[1:]
		case args[0] == "install" && (k == "--user" || k == "--app") && len(rest) > 1:
			flags[k], rest = rest[1], rest[2:]
		default:
			return "", fail(codeUsage, "%s", usage)
		}
	}
	switch what := strings.Join(append(args[:1:1], rest...), " "); what {
	case "install":
		return "INSTALLED", install(flags["--user"], flags["--app"])
	case "remove":
		later, err := uninstall()
		if later {
			return "REMOVED\trestart", err
		}
		return "REMOVED", err
	case "connect":
		return "UP", connect(flags["--block"] != "", flags["--start"] != "")
	case "disconnect":
		return "DOWN", disconnect()
	case "start on", "start off":
		return "START\t" + rest[0], startWith(rest[0] == "on")
	case "status":
		return statusNow()
	case "log":
		p, err := places()
		if err != nil {
			return "", err
		}
		return "", ringlogger.DumpTo(filepath.Join(p.data, "log.bin"), os.Stdout, false)
	}
	return "", fail(codeUsage, "%s", usage)
}

// openService asks for no more than what is needed: who installed it may start, stop and look at it.
func openService(access uint32) (*mgr.Service, error) {
	m, err := windows.OpenSCManager(nil, nil, windows.SC_MANAGER_CONNECT)
	if err != nil {
		return nil, err
	}
	defer windows.CloseServiceHandle(m)
	name, err := windows.UTF16PtrFromString(serviceName)
	if err != nil {
		return nil, err
	}
	h, err := windows.OpenService(m, name, access)
	switch err {
	case nil:
		return &mgr.Service{Name: serviceName, Handle: h}, nil
	case windows.ERROR_SERVICE_DOES_NOT_EXIST, windows.ERROR_SERVICE_MARKED_FOR_DELETE:
		return nil, fail(codeMissing, "it isn't installed")
	case windows.ERROR_ACCESS_DENIED:
		return nil, fail(codeOther, "another person installed it")
	}
	return nil, err
}

// app is the app's side of a request.
type app struct {
	p      paths
	s      *mgr.Service
	k      *keeper
	id     string
	starts int
	end    time.Time // when it has to have an answer
}

// most is how long a command of the person's takes, whatever hangs: the app waits for 90 seconds and then ends it by force.
const most = 75 * time.Second

// inTime does what a command does, and has an answer in time: f's, or late. Something of Windows' that f waits for can't be
// called off; it ends with this process, which comes next.
func inTime(late error, f func(*app) error) error {
	p, err := places()
	if err != nil {
		return err
	}
	b := make([]byte, 16)
	rand.Read(b)
	a := &app{p: p, k: &keeper{data: p.data, public: p.program}, id: hex.EncodeToString(b), end: time.Now().Add(most)}
	done := make(chan error, 1)
	go func() { done <- f(a) }()
	select {
	case err = <-done:
	case <-time.After(a.left(4 * time.Second)):
		err = late
	}
	// (what it asked for and nobody took doesn't stay for a later start of the service: a profile is in it)
	if err != nil {
		back := make(chan bool)
		go func() { a.takeBack(); close(back) }()
		select {
		case <-back:
		case <-time.After(2 * time.Second):
		}
	}
	return err
}

// left is the time until so long before the end.
func (a *app) left(before time.Duration) time.Duration { return max(0, time.Until(a.end)-before) }

func (a *app) open() (err error) {
	a.s, err = openService(windows.SERVICE_START | windows.SERVICE_STOP | windows.SERVICE_QUERY_STATUS)
	return err
}

// one at a time. The lock goes with the process that has it.
func (a *app) lock(most time.Duration) (func(), error) {
	for end := time.Now().Add(most); ; time.Sleep(50 * time.Millisecond) {
		h, err := a.inDrop("lock", windows.GENERIC_WRITE|windows.DELETE, windows.FILE_OPEN_IF, windows.FILE_DELETE_ON_CLOSE)
		if err == nil {
			return func() { windows.CloseHandle(h) }, nil
		}
		// (refused: the one before is just being deleted, which somebody may hold up as well)
		if busy := err == windows.ERROR_SHARING_VIOLATION; !busy && err != windows.ERROR_ACCESS_DENIED {
			return nil, fail(codeFailed, "nothing can be handed to the service: %v", err)
		} else if time.Now().After(end) {
			return nil, fail(codeBusy, "another change is still going on")
		}
	}
}

// inDrop opens a file in the drop folder that nobody else has open meanwhile; no link is followed (an administrator may be the
// one who runs this).
func (a *app) inDrop(name string, access, how, options uint32) (windows.Handle, error) {
	d, err := openFolder(a.p.drop, 0)
	if err != nil {
		return 0, err
	}
	defer windows.CloseHandle(d)
	return openIn(d, name, access, 0, how, options|itself|aFile, nil)
}

// ask puts a request in the drop folder, whole or not at all.
func (a *app) ask(r request) error {
	r.id = a.id
	h, err := a.half(r)
	if err != nil {
		return fail(codeFailed, "nothing can be handed to the service: is the disk full?")
	}
	defer windows.CloseHandle(h)
	for i := 0; ; i++ {
		// (Windows refuses while the service reads the one before)
		if err = rename(h, "request"); err == nil || i == 40 {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if err == nil {
		err = stays(h)
	}
	if err != nil {
		return fail(codeFailed, "nothing can be handed to the service: %v", err)
	}
	return nil
}

// half writes a request that isn't handed over yet. There is a private key in it: until it is, Windows deletes it with whoever has
// it open, however that ends.
func (a *app) half(r request) (windows.Handle, error) {
	h, err := a.inDrop("request."+r.id, windows.GENERIC_WRITE|windows.DELETE, windows.FILE_CREATE, windows.FILE_DELETE_ON_CLOSE)
	if err != nil {
		return 0, err
	}
	for text := []byte(r.text()); len(text) > 0; {
		var n uint32
		if err = windows.WriteFile(h, text, &n, nil); err == nil && n == 0 {
			err = io.ErrShortWrite
		}
		if err != nil {
			windows.CloseHandle(h)
			return 0, err
		}
		text = text[n:]
	}
	return h, nil
}

// rename gives an open file another name in the same folder, in place of one that has it.
func rename(h windows.Handle, name string) error {
	n, err := windows.UTF16FromString(name)
	if err != nil {
		return err
	}
	var i struct {
		replace uint32
		folder  windows.Handle
		length  uint32
		name    [32]uint16
	}
	i.replace, i.length = windows.FILE_RENAME_REPLACE_IF_EXISTS, uint32(2*copy(i.name[:], n[:len(n)-1]))
	var said windows.IO_STATUS_BLOCK
	err = windows.NtSetInformationFile(h, &said, (*byte)(unsafe.Pointer(&i)), uint32(unsafe.Sizeof(i)), windows.FileRenameInformation)
	if s, ok := err.(windows.NTStatus); ok {
		return s.Errno()
	}
	return err
}

// stays: a file that was to go with whoever has it open doesn't after all.
func stays(h windows.Handle) error {
	flags := uint32(windows.FILE_DISPOSITION_DO_NOT_DELETE | windows.FILE_DISPOSITION_ON_CLOSE)
	return windows.SetFileInformationByHandle(h, windows.FileDispositionInfoEx, (*byte)(unsafe.Pointer(&flags)), 4)
}

// takeBack deletes this command's request to connect, when it's still there.
func (a *app) takeBack() {
	h, err := a.inDrop("request", windows.GENERIC_READ|windows.DELETE, windows.FILE_OPEN, 0)
	if err != nil {
		return
	}
	f := os.NewFile(uintptr(h), "request")
	defer f.Close()
	b, _ := io.ReadAll(io.LimitReader(f, maxBytes+1025))
	if r, err := readRequest(string(b)); err == nil && r.id == a.id && r.do == "connect" {
		deleteOpen(h)
	}
}

func (k *keeper) result() (result, bool) {
	return readResult(string(read(filepath.Join(k.public, "result"))))
}

func (a *app) answered() (bool, error) {
	r, ok := a.k.result()
	if !ok || r.id != a.id {
		return false, nil
	}
	if r.code != 0 {
		return true, &trouble{r.code, r.text}
	}
	return true, nil
}

// start starts the service, to answer or to connect. It may be that Windows does already; one that ends without a word isn't
// started forever.
func (a *app) start() error {
	if a.starts++; a.starts > 5 {
		return fail(codeFailed, "the service ends without an answer")
	}
	switch err := a.s.Start(); err {
	case nil, windows.ERROR_SERVICE_ALREADY_RUNNING:
		return nil
	case windows.ERROR_SERVICE_DISABLED:
		return fail(codeFailed, "the service is switched off in Windows")
	case windows.ERROR_SERVICE_MARKED_FOR_DELETE:
		return fail(codeMissing, "it isn't installed")
	default:
		return fail(codeFailed, "the service doesn't start: %v", err)
	}
}

// wait until the request is answered; with nothing up, a service that is started for it answers and ends again.
func (a *app) wait(most time.Duration) error {
	for end := time.Now().Add(most); ; time.Sleep(50 * time.Millisecond) {
		if is, err := a.answered(); is {
			return err
		}
		if time.Now().After(end) {
			return fail(codeBusy, "the service doesn't answer")
		}
		if st, err := a.s.Query(); err != nil {
			return err
		} else if st.State == svc.Stopped {
			if err = a.start(); err != nil {
				return err
			}
		}
	}
}

func connect(block, start bool) error {
	return inTime(fail(codeFailed, "the tunnel didn't come up in time"), func(a *app) error { return a.connect(block, start) })
}

func (a *app) connect(block, start bool) error {
	in := make(chan string, 1)
	go func() {
		b, _ := io.ReadAll(io.LimitReader(os.Stdin, maxBytes+1))
		in <- string(b)
	}()
	var text string
	select {
	case text = <-in:
	case <-time.After(20 * time.Second):
		return refuse("it didn't come")
	}
	// (the service looks at all of it again: here, to say so without it)
	p, err := readProfile(text)
	if err != nil {
		return err
	}
	if _, err = p.tunnel(block, p.addresses[0].Addr()); err != nil {
		return err
	}
	if err = a.open(); err != nil {
		return err
	}
	defer a.s.Close()
	// (of the time there is, enough stays to connect in, and then to take it back)
	free, err := a.lock(a.left(40 * time.Second))
	if err != nil {
		return err
	}
	defer free()
	if err = a.ask(request{do: "connect", block: block, start: start, profile: p.text()}); err != nil {
		return err
	}
	var before uint32
	others := 0
	for ; a.left(18*time.Second) > 0; time.Sleep(50 * time.Millisecond) {
		is, err := a.answered()
		if err != nil {
			return err
		}
		st, err := a.s.Query()
		if err != nil {
			return err
		}
		now, ok := a.k.status()
		mine := ok && now.id == a.id && now.pid == st.ProcessId
		// (the service and its status are two looks, a moment apart: what is up is another's only when it's seen so twice)
		if st.State == svc.Running && is && !mine {
			others++
		} else {
			others = 0
		}
		switch {
		case st.State == svc.Running && mine && now.since > 0:
			waitHold(before, 5*time.Second)
			return nil
		case st.State == svc.Running && is && !mine && others > 1:
			before = st.ProcessId
			a.s.Control(svc.Stop) // (what was up said yes to the new one, and makes way for it)
		case st.State == svc.Stopped:
			if err = a.start(); err != nil {
				a.undo()
				return err
			}
		}
	}
	a.undo()
	return fail(codeFailed, "the tunnel didn't come up in time")
}

func (a *app) undo() {
	a.takeBack()
	b := &app{p: a.p, s: a.s, k: a.k, id: a.id[16:] + a.id[:16], end: a.end}
	b.down()
}

func disconnect() error {
	return inTime(fail(codeBusy, "the service doesn't answer"), func(a *app) error {
		err := a.open()
		if codeOf(err) == codeMissing && err != nil {
			return nil // (nothing is installed: nothing is up)
		}
		if err != nil {
			return err
		}
		defer a.s.Close()
		// (another run that hangs doesn't keep anybody from disconnecting)
		if free, err := a.lock(5 * time.Second); err == nil {
			defer free()
		}
		return a.down()
	})
}

// down: the service forgets what it connects with, and stops: whatever else happens, it stops.
func (a *app) down() error {
	upTo := func(most time.Duration) time.Duration { return min(most, a.left(5*time.Second)) }
	asked := a.ask(request{do: "disconnect"})
	var pid uint32
	had, _ := a.k.status()
	if err := waitStopped(a.s, upTo(most), &pid); err != nil {
		return err
	}
	if asked != nil {
		return fail(codeFailed, "it's disconnected, but may connect again when this computer starts: is the disk full?")
	}
	if err := a.wait(upTo(20 * time.Second)); err != nil {
		return err
	}
	if err := waitStopped(a.s, upTo(30*time.Second), &pid); err != nil {
		return err
	}
	waitHold(pid, upTo(5*time.Second))
	waitHold(had.pid, upTo(5*time.Second))
	return nil
}

func startWith(on bool) error {
	return inTime(fail(codeBusy, "the service doesn't answer"), func(a *app) error {
		if err := a.open(); err != nil {
			return err
		}
		defer a.s.Close()
		free, err := a.lock(30 * time.Second)
		if err != nil {
			return err
		}
		defer free()
		if err = a.ask(request{do: "start", start: on}); err != nil {
			return err
		}
		return a.wait(min(40*time.Second, a.left(5*time.Second)))
	})
}

// statusNow is what holds now: what the service wrote, as far as Windows says that the process that wrote it is the one running.
func statusNow() (string, error) {
	p, err := places()
	if err != nil {
		return "", err
	}
	var b strings.Builder
	say := func(k, v string) { fmt.Fprintf(&b, "%s=%s\n", k, v) }
	s, err := openService(windows.SERVICE_QUERY_STATUS)
	if codeOf(err) == codeMissing && err != nil {
		say("installed", "no")
		say("state", "off")
		return strings.TrimSuffix(b.String(), "\n"), nil
	}
	if err != nil {
		return "", err
	}
	defer s.Close()
	st, err := s.Query()
	if err != nil {
		return "", err
	}
	installed := "other"
	if same(p) {
		installed = "yes"
	}
	say("installed", installed)
	may := false
	if m, err := openService(windows.SERVICE_START | windows.SERVICE_STOP); err == nil {
		m.Close()
		may = true
	}
	say("mine", yes(may))
	k := &keeper{public: p.program}
	now, ok := k.status()
	this := ok && now.pid != 0 && now.pid == st.ProcessId
	state := "off"
	switch {
	case st.State == svc.Running && this && now.since > 0:
		state = "on"
	case st.State == svc.StartPending || st.State == svc.Running:
		state = "connecting"
	case st.State == svc.StopPending:
		state = "stopping"
	}
	say("state", state)
	block := "no"
	if state != "off" && ok && now.block {
		// (while it comes and goes it may hold or not: nothing to promise)
		if block = "pending"; state == "on" {
			block = "yes"
		}
	}
	say("block", block)
	say("start", yes(ok && now.start))
	if this {
		say("peer", now.peer)
	}
	if state == "on" {
		say("since", fmt.Sprint(now.since))
		if rx, tx, err := traffic(); err == nil {
			say("rx", fmt.Sprint(rx))
			say("tx", fmt.Sprint(tx))
		}
	}
	return strings.TrimSuffix(b.String(), "\n"), nil
}

// traffic is what went through the tunnel; WireGuard's own handshakes and signs of life count too, so what was received rises
// whenever the server answers.
func traffic() (rx, tx uint64, err error) {
	a, err := adapter()
	if err != nil {
		return 0, 0, err
	}
	return a.InOctets, a.OutOctets, nil
}

func adapter() (*winipcfg.MibIfRow2, error) {
	rows, err := winipcfg.GetIfTable2Ex(winipcfg.MibIfEntryNormal)
	if err != nil {
		return nil, err
	}
	for i := range rows {
		if rows[i].Alias() == tunnelName {
			return &rows[i], nil
		}
	}
	return nil, errors.New("the tunnel's adapter isn't there")
}
