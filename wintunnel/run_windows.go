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
}

func open() (*app, error) {
	p, err := places()
	if err != nil {
		return nil, err
	}
	s, err := openService(windows.SERVICE_START | windows.SERVICE_STOP | windows.SERVICE_QUERY_STATUS)
	if err != nil {
		return nil, err
	}
	b := make([]byte, 16)
	rand.Read(b)
	return &app{p: p, s: s, k: &keeper{data: p.data, public: p.program}, id: hex.EncodeToString(b)}, nil
}

// one at a time. The lock goes with the process that has it.
func (a *app) lock(most time.Duration) (func(), error) {
	name, err := windows.UTF16PtrFromString(filepath.Join(a.p.drop, "lock"))
	if err != nil {
		return nil, err
	}
	for end := time.Now().Add(most); ; time.Sleep(50 * time.Millisecond) {
		h, err := windows.CreateFile(name, windows.GENERIC_WRITE|windows.DELETE, 0, nil, windows.OPEN_ALWAYS, windows.FILE_FLAG_DELETE_ON_CLOSE, 0)
		if err == nil {
			return func() { windows.CloseHandle(h) }, nil
		}
		if time.Now().After(end) {
			if err == windows.ERROR_SHARING_VIOLATION {
				return nil, fail(codeBusy, "another change is still going on")
			}
			return nil, fail(codeFailed, "nothing can be handed to the service: %v", err)
		}
	}
}

// ask puts a request in the drop folder, whole or not at all.
func (a *app) ask(r request) error {
	r.id = a.id
	tmp := filepath.Join(a.p.drop, "request."+a.id)
	err := os.WriteFile(tmp, []byte(r.text()), 0o600)
	for i := 0; err == nil; i++ {
		if err = os.Rename(tmp, a.p.request()); err == nil || i == 40 {
			break
		}
		err = nil
		time.Sleep(50 * time.Millisecond)
	}
	if err != nil {
		os.Remove(tmp)
		return fail(codeFailed, "nothing can be handed to the service: is the disk full?")
	}
	return nil
}

func (k *keeper) result() (result, bool) {
	b, _ := os.ReadFile(filepath.Join(k.public, "result"))
	return readResult(string(b))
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
	a, err := open()
	if err != nil {
		return err
	}
	defer a.s.Close()
	free, err := a.lock(100 * time.Second)
	if err != nil {
		return err
	}
	defer free()
	if err = a.ask(request{do: "connect", block: block, start: start, profile: p.text()}); err != nil {
		return err
	}
	var before uint32
	for end := time.Now().Add(80 * time.Second); time.Now().Before(end); time.Sleep(50 * time.Millisecond) {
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
		switch {
		case st.State == svc.Running && mine && now.since > 0:
			waitHold(before, 5*time.Second)
			return nil
		case st.State == svc.Running && is && !mine:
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
	os.Remove(a.p.request())
	b := &app{p: a.p, s: a.s, k: a.k, id: a.id[16:] + a.id[:16]}
	b.down()
}

func disconnect() error {
	a, err := open()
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
}

// down: the service forgets what it connects with, and stops: whatever else happens, it stops.
func (a *app) down() error {
	asked := a.ask(request{do: "disconnect"})
	var pid uint32
	had, _ := a.k.status()
	if err := waitStopped(a.s, 90*time.Second, &pid); err != nil {
		return err
	}
	if asked != nil {
		return fail(codeFailed, "it's disconnected, but may connect again when this computer starts: is the disk full?")
	}
	if err := a.wait(20 * time.Second); err != nil {
		return err
	}
	if err := waitStopped(a.s, 30*time.Second, &pid); err != nil {
		return err
	}
	waitHold(pid, 5*time.Second)
	waitHold(had.pid, 5*time.Second)
	return nil
}

func startWith(on bool) error {
	a, err := open()
	if err != nil {
		return err
	}
	defer a.s.Close()
	free, err := a.lock(100 * time.Second)
	if err != nil {
		return err
	}
	defer free()
	if err = a.ask(request{do: "start", start: on}); err != nil {
		return err
	}
	return a.wait(40 * time.Second)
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
