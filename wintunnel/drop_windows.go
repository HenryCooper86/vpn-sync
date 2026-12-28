package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// The drop folder is the one place where SYSTEM and administrators touch what somebody without their rights can change. A path
// is only as good as the folders in it are at that moment: a folder can be made a link to another. So nothing in here is ever
// opened, moved or deleted by its path. The folder is opened first, which fails when there is a link anywhere on the way to it;
// what is in it is opened by its name in that open folder; and what is done is done to what was opened.

const (
	anyShare = windows.FILE_SHARE_READ | windows.FILE_SHARE_WRITE | windows.FILE_SHARE_DELETE
	itself   = windows.FILE_OPEN_REPARSE_POINT // a link at the end: the link, not what it leads to
	aFile    = windows.FILE_NON_DIRECTORY_FILE
	keepName = "keep"
)

// openIn opens name in an open folder. With a link of any kind on the way it fails.
func openIn(dir windows.Handle, name string, access, share, how, options uint32, sd *windows.SECURITY_DESCRIPTOR) (windows.Handle, error) {
	n, err := windows.NewNTUnicodeString(name)
	if err != nil {
		return 0, err
	}
	oa := &windows.OBJECT_ATTRIBUTES{RootDirectory: dir, ObjectName: n, Attributes: windows.OBJ_CASE_INSENSITIVE | windows.OBJ_DONT_REPARSE, SecurityDescriptor: sd}
	oa.Length = uint32(unsafe.Sizeof(*oa))
	var h windows.Handle
	var said windows.IO_STATUS_BLOCK
	err = windows.NtCreateFile(&h, access|windows.SYNCHRONIZE, oa, &said, nil, windows.FILE_ATTRIBUTE_NORMAL, share, how, options|windows.FILE_SYNCHRONOUS_IO_NONALERT, 0, 0)
	if s, ok := err.(windows.NTStatus); ok {
		return 0, s.Errno() // (as Windows' other functions say it)
	}
	return h, err
}

// openFolder opens a folder by its whole path, from the disk's own first folder on, with nothing on the way followed.
func openFolder(path string, access uint32) (windows.Handle, error) {
	if len(path) < 4 || path[1:3] != `:\` {
		return 0, errors.New("it isn't on a disk of this computer")
	}
	root, err := windows.UTF16PtrFromString(path[:3])
	if err != nil {
		return 0, err
	}
	d, err := windows.CreateFile(root, windows.FILE_READ_ATTRIBUTES|windows.SYNCHRONIZE, anyShare, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_BACKUP_SEMANTICS, 0)
	if err != nil {
		return 0, err
	}
	defer windows.CloseHandle(d)
	return openIn(d, path[3:], access|windows.FILE_READ_ATTRIBUTES, anyShare, windows.FILE_OPEN, windows.FILE_DIRECTORY_FILE, nil)
}

func isNotThere(err error) bool {
	return err == windows.ERROR_FILE_NOT_FOUND || err == windows.ERROR_PATH_NOT_FOUND
}

// inFolder says what is in an open folder, 1000 names at most: somebody may have filled it, and there is always a next time.
func inFolder(d windows.Handle) ([]string, error) {
	var h windows.Handle
	if err := windows.DuplicateHandle(windows.CurrentProcess(), d, windows.CurrentProcess(), &h, 0, false, windows.DUPLICATE_SAME_ACCESS); err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(h), "the drop folder")
	defer f.Close()
	l, err := f.Readdirnames(1000)
	if err == io.EOF {
		err = nil
	}
	return l, err
}

// plain: whether what is open is what a request may be: a file, not too long, with no second name, of the person who installed
// this (or of SYSTEM or the administrators, who could do without). Everything is asked of what was opened: there is no moment
// in which it could be another.
func plain(h windows.Handle, owner *windows.SID) (i windows.ByHandleFileInformation, err error) {
	if t, err := windows.GetFileType(h); err != nil || t != windows.FILE_TYPE_DISK {
		return i, errors.New("it isn't a file")
	}
	if err = windows.GetFileInformationByHandle(h, &i); err != nil {
		return i, err
	}
	switch {
	case i.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0:
		return i, errors.New("it's a link")
	case i.FileAttributes&windows.FILE_ATTRIBUTE_DIRECTORY != 0:
		return i, errors.New("it's a folder")
	case i.NumberOfLinks != 1:
		return i, errors.New("it has another name too")
	}
	sd, err := windows.GetSecurityInfo(h, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION)
	if err != nil {
		return i, err
	}
	who, _, err := sd.Owner()
	if err != nil {
		return i, err
	}
	if who == nil || !who.Equals(owner) && !who.IsWellKnown(windows.WinLocalSystemSid) && !who.IsWellKnown(windows.WinBuiltinAdministratorsSid) {
		return i, errors.New("it's somebody else's")
	}
	return i, nil
}

// takeDrop reads a file in the drop folder and deletes it. It is opened once, while nobody else has it open. What isn't as it
// has to be stays where it is: whose it is, and what else it is, nobody knows. (The next request takes its place.)
func takeDrop(dir windows.Handle, name string, owner *windows.SID) (text string, found bool, err error) {
	h, err := openIn(dir, name, windows.GENERIC_READ|windows.DELETE, 0, windows.FILE_OPEN, itself|aFile, nil)
	if isNotThere(err) {
		return "", false, nil
	}
	if err != nil {
		return "", true, err
	}
	f := os.NewFile(uintptr(h), name)
	defer f.Close()
	if _, err = plain(h, owner); err != nil {
		return "", true, err // (and it stays)
	}
	defer deleteOpen(h)
	b, err := io.ReadAll(io.LimitReader(f, maxBytes+1025))
	if err != nil {
		return "", true, err
	}
	if len(b) > maxBytes+1024 {
		return "", true, errors.New("it's too long")
	}
	return string(b), true, nil
}

// deleteOpen deletes what is open: a link itself, not what it leads to; also one that is marked as not to be written.
func deleteOpen(h windows.Handle) error {
	flags := uint32(windows.FILE_DISPOSITION_DELETE | windows.FILE_DISPOSITION_POSIX_SEMANTICS | windows.FILE_DISPOSITION_IGNORE_READONLY_ATTRIBUTE)
	if windows.SetFileInformationByHandle(h, windows.FileDispositionInfoEx, (*byte)(unsafe.Pointer(&flags)), 4) == nil {
		return nil
	}
	yes := byte(1)
	return windows.SetFileInformationByHandle(h, windows.FileDispositionInfo, &yes, 1)
}

// sweepDrop deletes requests that were never finished, of a command that was ended by force: there may be a private key in them.
func sweepDrop(path string, owner *windows.SID) error {
	d, err := openFolder(path, windows.FILE_LIST_DIRECTORY)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(d)
	all, err := inFolder(d)
	for _, n := range all {
		if !strings.HasPrefix(n, "request.") {
			continue
		}
		h, err := openIn(d, n, windows.DELETE|windows.READ_CONTROL|windows.FILE_READ_ATTRIBUTES, 0, windows.FILE_OPEN, itself|aFile, nil)
		if err != nil {
			continue
		}
		if i, err := plain(h, owner); err == nil && time.Since(time.Unix(0, i.LastWriteTime.Nanoseconds())) > 5*time.Minute {
			deleteOpen(h)
		}
		windows.CloseHandle(h)
	}
	return err
}

// allow says who may do what with something that is open.
func allow(h windows.Handle, sddl string) error {
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return err
	}
	dacl, _, err := sd.DACL()
	if err != nil {
		return err
	}
	return windows.SetSecurityInfo(h, windows.SE_FILE_OBJECT, windows.DACL_SECURITY_INFORMATION|windows.PROTECTED_DACL_SECURITY_INFORMATION, nil, nil, dacl, nil)
}

// newDrop makes the drop folder for a person; one that is there goes. Who may put a file in a folder may make the folder itself
// a link, as long as it is empty. So it never is, for them: before they may do anything in it, there is a file they can't delete.
func newDrop(path, person string) error {
	if err := clearDrop(path); err != nil {
		return err
	}
	if err := makeFolder(path, dataSD); err != nil {
		return err
	}
	d, err := openFolder(path, windows.READ_CONTROL|windows.WRITE_DAC)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(d)
	sd, err := windows.SecurityDescriptorFromString(keepSD)
	if err != nil {
		return err
	}
	h, err := openIn(d, keepName, windows.GENERIC_WRITE, 0, windows.FILE_CREATE, aFile, sd)
	if err != nil {
		return err
	}
	windows.CloseHandle(h)
	return allow(d, fmt.Sprintf(dropSD, person))
}

// clearDrop deletes the drop folder with what is in it. From the first moment nobody but administrators may do anything in it;
// a link goes itself, whether it is in the folder or is the folder; and what can't be deleted now, because somebody has it open,
// stays: it's never left to the computer's next start, which would go by the path.
func clearDrop(path string) error {
	parent, err := openFolder(filepath.Dir(path), 0)
	if isNotThere(err) {
		return nil
	}
	if err != nil {
		return err
	}
	defer windows.CloseHandle(parent)
	for end := time.Now().Add(2 * time.Second); ; time.Sleep(100 * time.Millisecond) {
		// (by another program too, a virus scanner or whoever's: for a moment only, as a rule)
		if err = clearOnce(parent, filepath.Base(path)); err == nil || time.Now().After(end) {
			return err
		}
	}
}

func clearOnce(parent windows.Handle, name string) error {
	const access = windows.DELETE | windows.READ_CONTROL | windows.WRITE_DAC | windows.FILE_LIST_DIRECTORY | windows.FILE_READ_ATTRIBUTES
	d, err := openIn(parent, name, access, anyShare, windows.FILE_OPEN, itself, nil)
	if isNotThere(err) {
		return nil
	}
	if err != nil {
		return err
	}
	defer windows.CloseHandle(d)
	var i windows.ByHandleFileInformation
	if err = windows.GetFileInformationByHandle(d, &i); err != nil {
		return err
	}
	if i.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0 || i.FileAttributes&windows.FILE_ATTRIBUTE_DIRECTORY == 0 {
		return deleteOpen(d)
	}
	if err = allow(d, dataSD); err != nil {
		return err
	}
	for range 1000 {
		all, err := inFolder(d)
		if err != nil {
			return err
		}
		if len(all) == 0 {
			return deleteOpen(d)
		}
		// (what keeps the folder from being made a link goes last)
		var last error
		for _, n := range all {
			if n != keepName {
				last = errors.Join(last, deleteIn(d, n))
			}
		}
		if last != nil {
			return last
		}
		if len(all) == 1 && all[0] == keepName {
			if err = deleteIn(d, keepName); err != nil {
				return err
			}
		}
	}
	return errors.New("there is no end to what is in it")
}

func deleteIn(d windows.Handle, name string) error {
	h, err := openIn(d, name, windows.DELETE|windows.FILE_READ_ATTRIBUTES, anyShare, windows.FILE_OPEN, itself, nil)
	if isNotThere(err) {
		return nil
	}
	if err != nil {
		return err
	}
	defer windows.CloseHandle(h)
	return deleteOpen(h)
}
