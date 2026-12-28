#!/usr/bin/env bash
# Whether the tests that only Windows can run notice when a check is missing: each is taken out of a copy, and a test has to fail.
#   wintunnel/trial/needed.sh        (on Windows, as an administrator)
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
rc=0
shopt -u patsub_replacement 2> /dev/null || true # (or & in what is put in its place would be what was there)
without() { # what is taken out, the test that has to notice, the file, what is there, what is put in its place
	cp ./*.go go.mod go.sum wireguard-dll-LICENSE.txt "$tmp/"
	local text; text=$(< "$3")
	[[ "$text" == *"$4"* ]] || { echo "FAIL $1: isn't in $3"; rc=1; return; }
	printf '%s\n' "${text/"$4"/$5}" > "$tmp/$3"
	if (cd "$tmp" && go vet . && go test -c -o t.exe .) > "$tmp/built" 2>&1; then
		if (cd "$tmp" && ./t.exe -test.run "^$2\$" -test.v) > "$tmp/said" 2>&1; then echo "FAIL $1: $2 doesn't notice"; rc=1
		elif grep -q -e "--- FAIL: $2" "$tmp/said"; then echo "ok   $1: $2 notices"
		else echo "FAIL $1: $2 didn't run"; tail -n 5 "$tmp/said"; rc=1; fi
	else echo "FAIL $1: isn't built"; cat "$tmp/built"; rc=1; fi
}
without "a link"                   TestDrop     drop_windows.go    'i.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0' 'i.FileAttributes == 1'
without "opened, not followed"     TestDrop     drop_windows.go    'windows.FILE_FLAG_OPEN_REPARSE_POINT, 0)' 'windows.FILE_ATTRIBUTE_NORMAL, 0)'
without "a second name"            TestDrop     drop_windows.go    'i.NumberOfLinks != 1' 'i.NumberOfLinks == 0'
without "open by somebody else"    TestDrop     drop_windows.go    'windows.GENERIC_READ|windows.DELETE, 0, nil' 'windows.GENERIC_READ|windows.DELETE, 7, nil'
without "whose it is"              TestDrop     drop_windows.go    '!who.Equals(owner) &&' '!owner.Equals(owner) &&'
without "deleted once read"        TestDrop     drop_windows.go    'defer deleteOpen(h)' '_ = deleteOpen'
without "the running program"      TestOwnImage install_windows.go 'windows.FILE_EXECUTE|windows.SYNCHRONIZE, isRunning)' 'windows.FILE_EXECUTE|windows.SYNCHRONIZE, nil)'
without "a person, not a group"    TestPeople   install_windows.go '|| kind != windows.SidTypeUser' '|| kind == 0'
without "a disk of this computer"  TestPeople   install_windows.go 'windows.GetDriveType(root) == windows.DRIVE_FIXED' 'windows.GetDriveType(root) != 0'
without "another's folder goes"    TestNewDrop  install_windows.go 'if err = os.RemoveAll(path); err == nil {' 'if err = nil; err == nil {'
without "who may use the folder"   TestNewDrop  install_windows.go 'fmt.Sprintf(dropSD, person)' 'fmt.Sprintf(dropSD, "BU")'
exit $rc
