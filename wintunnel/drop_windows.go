package main

import (
	"errors"
	"io"
	"os"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// takeDrop reads a file somebody else could write, and deletes it. It is opened once, by itself and not what it may link to,
// while nobody else has it open; everything is asked of what was opened, and read from it: there is no moment in which it could
// be another file. It has to be a plain file with no second name, of the person who installed this (or of SYSTEM or the
// administrators, who could do without).
func takeDrop(path string, owner *windows.SID) (text string, found bool, err error) {
	name, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return "", false, err
	}
	var h windows.Handle
	for i := 0; ; i++ {
		h, err = windows.CreateFile(name, windows.GENERIC_READ|windows.DELETE, 0, nil, windows.OPEN_EXISTING, windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)
		// (whoever wrote it, or a virus scanner, may have it open for another moment)
		if err != windows.ERROR_SHARING_VIOLATION || i == 40 {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if err == windows.ERROR_FILE_NOT_FOUND || err == windows.ERROR_PATH_NOT_FOUND {
		return "", false, nil
	}
	if err != nil {
		return "", true, err
	}
	f := os.NewFile(uintptr(h), path)
	defer f.Close()
	defer deleteOpen(h)
	if t, err := windows.GetFileType(h); err != nil || t != windows.FILE_TYPE_DISK {
		return "", true, errors.New("it isn't a file")
	}
	var i windows.ByHandleFileInformation
	if err = windows.GetFileInformationByHandle(h, &i); err != nil {
		return "", true, err
	}
	switch {
	case i.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0:
		return "", true, errors.New("it's a link")
	case i.FileAttributes&windows.FILE_ATTRIBUTE_DIRECTORY != 0:
		return "", true, errors.New("it's a folder")
	case i.NumberOfLinks != 1:
		return "", true, errors.New("it has another name too")
	case i.FileSizeHigh != 0 || i.FileSizeLow > maxBytes+1024:
		return "", true, errors.New("it's too long")
	}
	sd, err := windows.GetSecurityInfo(h, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION)
	if err != nil {
		return "", true, err
	}
	who, _, err := sd.Owner()
	if err != nil {
		return "", true, err
	}
	if who == nil || !who.Equals(owner) && !who.IsWellKnown(windows.WinLocalSystemSid) && !who.IsWellKnown(windows.WinBuiltinAdministratorsSid) {
		return "", true, errors.New("it's somebody else's")
	}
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
func deleteOpen(h windows.Handle) {
	flags := uint32(windows.FILE_DISPOSITION_DELETE | windows.FILE_DISPOSITION_POSIX_SEMANTICS | windows.FILE_DISPOSITION_IGNORE_READONLY_ATTRIBUTE)
	if windows.SetFileInformationByHandle(h, windows.FileDispositionInfoEx, (*byte)(unsafe.Pointer(&flags)), 4) != nil {
		yes := byte(1)
		windows.SetFileInformationByHandle(h, windows.FileDispositionInfo, &yes, 1)
	}
}
