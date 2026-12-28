package main

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
	"golang.zx2c4.com/wireguard/windows/driver"
)

const (
	folder      = "VPN Sync Tunnel"
	dropName    = "Requests"
	exeName     = "vpn-sync-tunnel.exe"
	licenceName = "wireguard-dll-LICENSE.txt"     // the driver's
	noticesName = "vpn-sync-tunnel-LICENSES.txt"  // those of what is compiled into this program
	serviceName = "WireGuardTunnel$" + tunnelName // (WireGuard's service insists on it)

	// SYSTEM and administrators may everything. For the program: everybody may read. For what the service keeps: nobody else
	programSD = "O:BAG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;BU)"
	dataSD    = "O:BAG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)"
	// The drop folder: the person who installed this may put files in it, and read, change and delete those; not run them, make
	// folders in it, or change the folder itself. Nobody else may even look into it. What keeps it a folder (newDrop) isn't theirs
	dropSD = "O:BAG:SYD:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;;0x1200ab;;;%[1]s)(A;OIIO;0x13019f;;;%[1]s)"
	keepSD = "O:BAG:SYD:PAI(A;;FA;;;SY)(A;;FA;;;BA)"
	// The service: that person may start, stop and look at it; who else is signed in may look
	serviceSD = "D:(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCSWRPWPLORC;;;%s)(A;;CCLCSWLORC;;;IU)"
)

type paths struct{ program, data, drop string }

// where everything is: asked of Windows, not of what a program was started with
func places() (p paths, err error) {
	pf, err := windows.KnownFolderPath(windows.FOLDERID_ProgramFiles, windows.KF_FLAG_DEFAULT)
	if err != nil {
		return p, err
	}
	p.program = filepath.Join(pf, folder)
	p.data = filepath.Join(p.program, "Data")
	// (where only administrators can make anything: nobody else can be there first)
	p.drop = filepath.Join(p.program, dropName)
	return p, nil
}

func (p paths) exe() string   { return filepath.Join(p.program, exeName) }
func (p paths) dll() string   { return filepath.Join(p.program, dllName) }
func (p paths) owner() string { return filepath.Join(p.data, "owner") }

func dllSum() string {
	if runtime.GOARCH == "arm64" {
		return dllSHA256arm64
	}
	return dllSHA256amd64
}

func isDLL(b []byte) bool {
	s := sha256.Sum256(b)
	return hex.EncodeToString(s[:]) == dllSum()
}

// readShut reads a file that nobody can change or put another in place of meanwhile.
func readShut(path string, access uint32, check func(windows.Handle) error) ([]byte, error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateFile(name, windows.GENERIC_READ|access, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(h), path)
	defer f.Close()
	if check != nil {
		if err = check(h); err != nil {
			return nil, err
		}
	}
	b, err := io.ReadAll(io.LimitReader(f, 64<<20))
	if err == nil && len(b) == 64<<20 {
		err = errors.New("it's too long")
	}
	return b, err
}

// isRunning: whether an open file is the one this process was made from. The program is in a folder its user can write to: a
// running one can't be changed there, but it can be renamed and another put in its place, between the yes to Windows' question
// and the copy. Windows compares the two itself.
func isRunning(h windows.Handle) error {
	if err := windows.NtQueryInformationProcess(windows.CurrentProcess(), windows.ProcessImageFileMapping, unsafe.Pointer(&h), uint32(unsafe.Sizeof(h)), nil); err != nil {
		return fmt.Errorf("it isn't the program that is running (%v)", err)
	}
	return nil
}

func ownImage() ([]byte, error) {
	exe, err := os.Executable()
	if err != nil {
		return nil, err
	}
	return readShut(exe, windows.FILE_EXECUTE|windows.SYNCHRONIZE, isRunning)
}

func security(sddl string) (*windows.SecurityAttributes, error) {
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return nil, err
	}
	return &windows.SecurityAttributes{Length: uint32(unsafe.Sizeof(windows.SecurityAttributes{})), SecurityDescriptor: sd}, nil
}

// makeFolder makes one with who may do what in it from its first moment.
func makeFolder(path, sddl string) error {
	sa, err := security(sddl)
	if err != nil {
		return err
	}
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	return windows.CreateDirectory(name, sa)
}

// ownFolder: the same for one in Program Files, where only administrators can have made it; one that is there is kept.
func ownFolder(path, sddl string) error {
	err := makeFolder(path, sddl)
	if err != windows.ERROR_ALREADY_EXISTS {
		return err
	}
	i, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !i.IsDir() || i.Mode()&(fs.ModeSymlink|fs.ModeIrregular) != 0 {
		return errors.New(path + " isn't a folder")
	}
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return err
	}
	owner, _, err := sd.Owner()
	if err != nil {
		return err
	}
	dacl, _, err := sd.DACL()
	if err != nil {
		return err
	}
	return windows.SetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION|windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION, owner, nil, dacl, nil)
}

// place puts a file where one may be in use: that one is moved aside first, and goes when it can.
func place(path string, b []byte) error {
	tmp := path + ".new"
	os.Remove(tmp)
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	if os.Rename(tmp, path) == nil {
		return nil
	}
	old := fmt.Sprintf("%s.old-%d", path, time.Now().UnixNano())
	if err := os.Rename(path, old); err != nil {
		return err
	}
	if os.Remove(old) != nil {
		atRestart(old)
	}
	return os.Rename(tmp, path)
}

// atRestart: deleted when the computer starts the next time. By then the path may be something else's: so only one that nothing
// else ever has (aside, place).
func atRestart(path string) error {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return err
	}
	return windows.MoveFileEx(name, nil, windows.MOVEFILE_DELAY_UNTIL_REBOOT)
}

// aside is where files go that are in use when all is removed: a folder of a name of its own beside the program's, which goes with
// them when the computer starts. The program's own path is free at once, and what is installed there before that start stays.
func aside(program string, files []string) error {
	if len(files) == 0 {
		return nil
	}
	away := fmt.Sprintf("%s.old-%d", program, time.Now().UnixNano())
	err := makeFolder(away, dataSD)
	if err != nil {
		return err
	}
	for _, f := range files {
		to := filepath.Join(away, filepath.Base(f))
		if e := os.Rename(f, to); e != nil {
			err = errors.Join(err, e)
			continue
		}
		err = errors.Join(err, atRestart(to))
	}
	return errors.Join(err, atRestart(away))
}

// tidy deletes what aside left, where it isn't in use any more.
func tidy(program string) {
	all, _ := filepath.Glob(program + ".old-*")
	for _, f := range all {
		os.RemoveAll(f)
	}
}

// clear deletes the program's folder and what is in it. later: whether something, in use, only goes at the next start.
func clear(p paths) (later bool, err error) {
	d, err := openFolder(p.program, 0)
	if isNotThere(err) {
		return false, nil
	}
	if err != nil {
		return false, err // (it isn't a folder of its own: nothing here is this program's to delete)
	}
	windows.CloseHandle(d)
	err = clearDrop(p.drop)
	var used []string
	for end := time.Now().Add(2 * time.Second); ; time.Sleep(100 * time.Millisecond) {
		used = nil
		for _, dir := range []string{p.data, p.program} {
			all, _ := os.ReadDir(dir)
			for _, f := range all {
				at := filepath.Join(dir, f.Name())
				if at != p.data && at != p.drop && os.RemoveAll(at) != nil {
					used = append(used, at)
				}
			}
		}
		if len(used) == 0 || time.Now().After(end) {
			break
		}
	}
	err = errors.Join(err, aside(p.program, used), remove(p.data), remove(p.program))
	return len(used) > 0, err
}

func elevated() bool { return windows.GetCurrentProcessToken().IsElevated() }

// person: whose the service is to be. An account of one person: not a group, or everybody in it could use it.
func person(sid string) (*windows.SID, error) {
	if sid == "" {
		u, err := windows.GetCurrentProcessToken().GetTokenUser()
		if err != nil {
			return nil, err
		}
		sid = u.User.Sid.String()
	}
	s, err := windows.StringToSid(sid)
	if err != nil {
		return nil, fail(codeUsage, "--user isn't an account's SID")
	}
	if _, _, kind, err := s.LookupAccount(""); err != nil || kind != windows.SidTypeUser {
		return nil, fail(codeUsage, "--user isn't a person's account")
	}
	return s, nil
}

func localPath(p string) bool {
	if len(p) < 4 || p[1] != ':' || p[2] != '\\' || filepath.Clean(p) != p || strings.ContainsAny(p, "\r\n") {
		return false
	}
	root, err := windows.UTF16PtrFromString(p[:3])
	return err == nil && windows.GetDriveType(root) == windows.DRIVE_FIXED
}

func native() bool {
	var process, machine uint16
	if windows.IsWow64Process2(windows.CurrentProcess(), &process, &machine) != nil {
		return true
	}
	return machine == map[string]uint16{"amd64": 0x8664, "arm64": 0xaa64}[runtime.GOARCH]
}

func install(user, app string) error {
	if !elevated() {
		return fail(codeUsage, "install has to be run as an administrator")
	}
	if !native() {
		return fail(codeMissing, "this is for another kind of processor")
	}
	who, err := person(user)
	if err != nil {
		return err
	}
	if app != "" && !localPath(app) {
		return fail(codeUsage, "--app isn't a file on a disk of this computer")
	}
	p, err := places()
	if err != nil {
		return err
	}
	// everything is read and looked at before anything is changed
	exe, err := ownImage()
	if err != nil {
		return fail(codeFailed, "this program can't be copied: %v", err)
	}
	me, err := os.Executable()
	if err != nil {
		return err
	}
	dll, err := readShut(filepath.Join(filepath.Dir(me), dllName), 0, nil)
	if err != nil {
		return fail(codeMissing, "%s isn't beside this program", dllName)
	}
	if !isDLL(dll) {
		return fail(codeMissing, "%s isn't the one WireGuard signed", dllName)
	}
	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()
	if s, err := m.OpenService(serviceName); err == nil {
		err = halt(s, false)
		s.Close()
		if err != nil {
			return err
		}
	}
	tidy(p.program)
	// (the drop folder first: what is done to the program's folder may reach what is in it)
	if err = clearDrop(p.drop); err == nil {
		err = ownFolder(p.program, programSD)
	}
	if err == nil {
		err = ownFolder(p.data, dataSD)
	}
	if err != nil {
		return fail(codeFailed, "its folder can't be made: %v", err)
	}
	for path, b := range map[string][]byte{p.exe(): exe, p.dll(): dll, filepath.Join(p.program, licenceName): dllLicence, filepath.Join(p.program, noticesName): notices} {
		if err = place(path, b); err != nil {
			return fail(codeFailed, "it can't be copied to %s: %v", p.program, err)
		}
	}
	// (what another person connected with isn't the next one's)
	k := &keeper{data: p.data, public: p.program}
	if old, _ := readOwner(p); old != nil && !old.Equals(who) {
		if err = k.forget(); err != nil {
			return err
		}
	}
	if err = write(p.owner(), "sid="+who.String()+"\napp="+app+"\n"); err == nil {
		err = newDrop(p.drop, who.String())
	}
	if err != nil {
		return fail(codeFailed, "its folder can't be made: %v", err)
	}
	return makeService(m, p, who)
}

func makeService(m *mgr.Mgr, p paths, who *windows.SID) error {
	c := mgr.Config{
		ServiceType: windows.SERVICE_WIN32_OWN_PROCESS, StartType: mgr.StartAutomatic, ErrorControl: mgr.ErrorNormal,
		Dependencies: []string{"Nsi", "TcpIp"}, SidType: windows.SERVICE_SID_TYPE_UNRESTRICTED,
		DisplayName: "VPN Sync Tunnel", Description: "Connects this computer to your VPN server, for the VPN Sync app.",
		BinaryPathName: `"` + p.exe() + `" service`, ServiceStartName: "LocalSystem",
	}
	var s *mgr.Service
	var err error
	for range 50 {
		if s, err = m.OpenService(serviceName); err == nil {
			err = s.UpdateConfig(c)
		} else if err == windows.ERROR_SERVICE_DOES_NOT_EXIST {
			s, err = m.CreateService(serviceName, p.exe(), c, "service")
		}
		// (one that was deleted goes when nothing has it open any more)
		if err != windows.ERROR_SERVICE_MARKED_FOR_DELETE {
			break
		}
		if s != nil {
			s.Close()
		}
		time.Sleep(200 * time.Millisecond)
	}
	if err != nil {
		return fail(codeFailed, "the service can't be made: %v", err)
	}
	defer s.Close()
	sd, err := windows.SecurityDescriptorFromString(fmt.Sprintf(serviceSD, who))
	if err == nil {
		var dacl *windows.ACL
		if dacl, _, err = sd.DACL(); err == nil {
			err = windows.SetSecurityInfo(s.Handle, windows.SE_SERVICE, windows.DACL_SECURITY_INFORMATION, nil, nil, dacl, nil)
		}
	}
	// (one that ends by itself, and with it the block, comes again)
	if err == nil {
		again := func(after time.Duration) mgr.RecoveryAction {
			return mgr.RecoveryAction{Type: mgr.ServiceRestart, Delay: after}
		}
		err = s.SetRecoveryActions([]mgr.RecoveryAction{again(0), again(time.Second), again(10 * time.Second)}, 86400)
	}
	if err == nil {
		err = s.SetRecoveryActionsOnNonCrashFailures(true)
	}
	if err == nil {
		_, err = mark(markStarted) // (its first start isn't the computer's)
	}
	if err != nil {
		s.Delete()
		return fail(codeFailed, "the service can't be set up: %v", err)
	}
	return nil
}

// halt stops the service and waits until it has; one that doesn't is ended by force. for good: it's deleted too, before that,
// so that Windows doesn't start it again.
func halt(s *mgr.Service, forGood bool) error {
	var pid uint32
	defer func() { waitHold(pid, 20*time.Second) }()
	err := waitStopped(s, 45*time.Second, &pid)
	if forGood {
		if e := s.Delete(); e != nil && e != windows.ERROR_SERVICE_MARKED_FOR_DELETE {
			return fail(codeFailed, "the service can't be deleted: %v", e)
		}
	}
	if err != nil && pid != 0 {
		if e := kill(pid); e != nil {
			return fail(codeFailed, "the service doesn't stop: %v", e)
		}
		err = nil
	}
	return err
}

func waitStopped(s *mgr.Service, most time.Duration, pid *uint32) error {
	for end := time.Now().Add(most); ; {
		st, err := s.Query()
		if err != nil {
			return err
		}
		if st.State == svc.Stopped {
			return nil
		}
		*pid = st.ProcessId
		if time.Now().After(end) {
			return fail(codeFailed, "the service doesn't stop")
		}
		// (while it begins it can't be told to: again, until it can)
		if st.State != svc.StopPending {
			s.Control(svc.Stop)
		}
		time.Sleep(50 * time.Millisecond)
	}
}

func kill(pid uint32) error {
	var luid windows.LUID
	name, _ := windows.UTF16PtrFromString("SeDebugPrivilege")
	var t windows.Token
	if windows.LookupPrivilegeValue(nil, name, &luid) == nil && windows.OpenProcessToken(windows.CurrentProcess(), windows.TOKEN_ADJUST_PRIVILEGES|windows.TOKEN_QUERY, &t) == nil {
		tp := windows.Tokenprivileges{PrivilegeCount: 1, Privileges: [1]windows.LUIDAndAttributes{{Luid: luid, Attributes: windows.SE_PRIVILEGE_ENABLED}}}
		windows.AdjustTokenPrivileges(t, false, &tp, 0, nil, nil)
		t.Close()
	}
	h, err := windows.OpenProcess(windows.PROCESS_TERMINATE|windows.SYNCHRONIZE, false, pid)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(h)
	if err = windows.TerminateProcess(h, 1); err == nil {
		_, err = windows.WaitForSingleObject(h, 10000)
	}
	return err
}

func readOwner(p paths) (who *windows.SID, app string) {
	b, err := os.ReadFile(p.owner())
	l := strings.Split(string(b), "\n")
	if err != nil || len(l) != 3 {
		return nil, ""
	}
	who, err = windows.StringToSid(strings.TrimPrefix(l[0], "sid="))
	if err != nil {
		return nil, ""
	}
	return who, strings.TrimPrefix(l[1], "app=")
}

// loadDLL loads the driver's library from the service's own folder and nowhere else, after looking whether it is the one:
// WireGuard's code asks for it by name later, and gets the one that is loaded.
func loadDLL(p paths) error {
	b, err := readShut(p.dll(), 0, nil)
	if err != nil {
		return err
	}
	if !isDLL(b) {
		return errors.New("it isn't the one WireGuard signed")
	}
	_, err = windows.LoadLibraryEx(p.dll(), 0, windows.LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR|windows.LOAD_LIBRARY_SEARCH_SYSTEM32)
	return err
}

func uninstall() (later bool, err error) {
	if !elevated() {
		return false, fail(codeUsage, "remove has to be run as an administrator")
	}
	p, err := places()
	if err != nil {
		return false, err
	}
	m, err := mgr.Connect()
	if err != nil {
		return false, err
	}
	defer m.Disconnect()
	if s, err := m.OpenService(serviceName); err == nil {
		err = halt(s, true)
		s.Close()
		if err != nil {
			return false, err
		}
	} else if err != windows.ERROR_SERVICE_DOES_NOT_EXIST {
		return false, err
	}
	for range 100 {
		s, err := m.OpenService(serviceName)
		if err != nil {
			break
		}
		s.Close()
		time.Sleep(50 * time.Millisecond)
	}
	log.SetOutput(io.Discard) // (WireGuard's driver tells what it does)
	if err := takeDriver(p); err != nil {
		fmt.Fprintln(os.Stderr, "vpn-sync-tunnel: WireGuard's driver stays:", err)
	}
	tidy(p.program)
	if later, err = clear(p); err != nil {
		return later, fail(codeFailed, "something of it is still there: %v", err)
	}
	return later, nil
}

// takeDriver takes WireGuard's driver off this computer, when no other WireGuard is up; one that needs it later installs it again.
func takeDriver(p paths) error {
	if err := loadDLL(p); err != nil {
		return nil // (there is none of this program's)
	}
	defer freeDLL()
	return driver.Uninstall()
}

func freeDLL() {
	for range 4 {
		var h windows.Handle
		name, _ := windows.UTF16PtrFromString(dllName)
		if windows.GetModuleHandleEx(windows.GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, name, &h) != nil || windows.FreeLibrary(h) != nil {
			return
		}
	}
}

// same: whether the installed one is this one; the app then needs no new `install`.
func same(p paths) bool {
	me, err := os.Executable()
	if err != nil {
		return false
	}
	a, err1 := os.ReadFile(me)
	b, err2 := os.ReadFile(p.exe())
	return err1 == nil && err2 == nil && bytes.Equal(a, b)
}
