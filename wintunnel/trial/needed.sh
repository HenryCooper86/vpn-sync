#!/usr/bin/env bash
# Whether the tests that only Windows can run notice when a defence is missing: each is taken out of a copy, and a test has to fail.
#   wintunnel/trial/needed.sh             what the program's own tests try
#   wintunnel/trial/needed.sh installed   what only the installed service shows (trial/harden_windows_test.go)
# (on Windows, as an administrator; "installed" needs out/amd64)
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
rc=0
shopt -u patsub_replacement 2> /dev/null || true # (or & in what is put in its place would be what was there)
mkdir -p "$tmp/trial/tools"
copy() { cp ./*.go go.mod go.sum ./*LICENSE*.txt "$tmp/"; cp trial/tools/*.go "$tmp/trial/tools/"; }
changed() { # a copy without it: what is taken out, the file, what is there, what is put in its place
	copy
	local text; text=$(< "$2")
	[[ "$text" == *"$3"* ]] || { echo "FAIL $1: isn't in $2"; rc=1; return 1; }
	printf '%s\n' "${text/"$3"/$4}" > "$tmp/$2"
}
noticed() { # what is taken out, the test that has to notice
	if grep -q -e "--- FAIL: $2 " "$tmp/said"; then echo "ok   $1: $2 notices"; grep -E 'FAIL |_test.go:[0-9]+: [^ ]' "$tmp/said" | grep -v -e ': ok ' -e '--- FAIL' | head -n 3 | cut -c1-300 || true
	elif grep -q -e "--- PASS: $2 " "$tmp/said"; then echo "FAIL $1: $2 doesn't notice"; rc=1
	else echo "FAIL $1: $2 didn't run"; tail -n 5 "$tmp/said"; rc=1; fi
}
without() { # what is taken out, the test that has to notice, the file, what is there, what is put in its place
	changed "$1" "$3" "$4" "$5" || return 0
	if (cd "$tmp" && go vet . && go test -c -o t.exe .) > "$tmp/built" 2>&1; then
		(cd "$tmp" && ./t.exe -test.run "^$2\$" -test.v) > "$tmp/said" 2>&1 || true
		noticed "$1" "$2"
	else echo "FAIL $1: isn't built"; cat "$tmp/built"; rc=1; fi
}
installed() { # the same, for the service as it's installed
	changed "$1" "$3" "$4" "$5" || return 0
	mkdir -p "$tmp/out"
	cp out/amd64/* "$tmp/out/"
	if (cd "$tmp" && go vet . && CGO_ENABLED=0 go build -trimpath -buildvcs=false -ldflags "-s -w" -o out/vpn-sync-tunnel.exe .) > "$tmp/built" 2>&1; then
		TRIAL_FOLDER=$(cygpath -w "$tmp/out") "$tmp/trial.exe" -test.run "^$2\$" -test.v -test.timeout 4m > "$tmp/said" 2>&1 || true
		noticed "$1" "$2"
	else echo "FAIL $1: isn't built"; cat "$tmp/built"; rc=1; fi
}

if [[ ${1:-} == installed ]]; then
	go test -c -tags trial -o "$tmp/trial.exe" ./trial
	installed "a folder only administrators can make" TestSquat install_windows.go 'p.drop = filepath.Join(p.program, dropName)' 'p.drop = filepath.Join(filepath.Dir(p.program), "..", "ProgramData", folder)'
	installed "what keeps the drop folder one"  TestFolder      drop_windows.go    'return allow(d, fmt.Sprintf(dropSD, person))' 'deleteIn(d, keepName); return allow(d, fmt.Sprintf(dropSD, person))'
	installed "no link on the way"              TestFolder      drop_windows.go    'windows.OBJ_CASE_INSENSITIVE | windows.OBJ_DONT_REPARSE' 'windows.OBJ_CASE_INSENSITIVE'
	installed "nothing goes later by its path"  TestRestart     install_windows.go 'errors.Join(err, atRestart(to))' 'errors.Join(err, atRestart(f))'
	installed "the app is looked for"           TestAppGone     service_windows.go 'if w == boot {' 'if false {'
	installed "only for certain"                TestAppGone     keep.go            '&& n >= len(parts)-2' ''
	installed "the driver goes too"             TestAppGone     service_windows.go 'takeDriver(s.p); err != nil' 'error(nil); err != nil'
	installed "nobody waits for a request"      TestStuck       service_windows.go 'const most = 500 * time.Millisecond' 'const most = 40 * time.Second'
	installed "an answer in time"               TestInTime      run_windows.go     'const most = 75 * time.Second' 'const most = 88 * time.Second'
	installed "the driver when it's loaded"     TestOtherDriver install_windows.go 'if !isDLL(b) {' 'if len(b) == 0 {'
	exit $rc
fi
without "a link"                   TestDrop     drop_windows.go    'i.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT != 0:' 'i.FileAttributes == 1:'
without "opened, not followed"     TestDrop     drop_windows.go    'windows.FILE_OPEN, itself|aFile, nil)' 'windows.FILE_OPEN, aFile, nil)'
without "a second name"            TestDrop     drop_windows.go    'i.NumberOfLinks != 1' 'i.NumberOfLinks == 0'
without "open by somebody else"    TestDrop     drop_windows.go    'windows.GENERIC_READ|windows.DELETE, 0, ' 'windows.GENERIC_READ|windows.DELETE, 7, '
without "whose it is"              TestDrop     drop_windows.go    '!who.Equals(owner) &&' '!owner.Equals(owner) &&'
without "deleted once read"        TestDrop     drop_windows.go    'defer deleteOpen(h)' '_ = deleteOpen'
without "only what may be"         TestDrop     drop_windows.go    'return "", true, err // (and it stays)' 'deleteOpen(h); return "", true, err'
without "no link on the way"       TestDropLink drop_windows.go    'windows.OBJ_CASE_INSENSITIVE | windows.OBJ_DONT_REPARSE' 'windows.OBJ_CASE_INSENSITIVE'
without "nobody waits for a request" TestStuck  service_windows.go 'const most = 500 * time.Millisecond' 'const most = 5 * time.Second'
without "half a request goes"      TestHalf     run_windows.go     'windows.FILE_CREATE, windows.FILE_DELETE_ON_CLOSE)' 'windows.FILE_CREATE, 0)'
without "it's taken back"          TestHalf     run_windows.go     'r.id == a.id && r.do == "connect"' 'r.id == a.id && r.do == ""'
without "only its own is"          TestHalf     run_windows.go     'r.id == a.id && r.do == "connect"' 'r.do == "connect"'
without "the running program"      TestOwnImage install_windows.go 'windows.FILE_EXECUTE|windows.SYNCHRONIZE, isRunning)' 'windows.FILE_EXECUTE|windows.SYNCHRONIZE, nil)'
without "a person, not a group"    TestPeople   install_windows.go '|| kind != windows.SidTypeUser' '|| kind == 0'
without "a disk of this computer"  TestPeople   install_windows.go 'windows.GetDriveType(root) == windows.DRIVE_FIXED' 'windows.GetDriveType(root) != 0'
without "what keeps the drop folder one" TestNewDrop drop_windows.go 'return allow(d, fmt.Sprintf(dropSD, person))' 'deleteIn(d, keepName); return allow(d, fmt.Sprintf(dropSD, person))'
without "that isn't the person's"  TestNewDrop  install_windows.go 'keepSD = "O:BAG:SYD:PAI(A;;FA;;;SY)' 'keepSD = "O:BAG:SYD:PAI(A;;FA;;;BU)(A;;FA;;;SY)'
without "another's folder goes"    TestNewDrop  drop_windows.go    'if err := clearDrop(path); err != nil {' 'if err := error(nil); err != nil {'
without "who may use the folder"   TestNewDrop  drop_windows.go    'fmt.Sprintf(dropSD, person)' 'fmt.Sprintf(dropSD, "BU")'
without "nobody else once it goes" TestNewDrop  drop_windows.go    'if err = allow(d, dataSD); err != nil {' 'if err != nil {'
without "nothing goes later by its path" TestClear install_windows.go 'errors.Join(err, atRestart(to))' 'errors.Join(err, atRestart(f))'
without "the driver when it's loaded" TestLoadDriver install_windows.go 'if !isDLL(b) {' 'if len(b) == 0 {'
without "the service, not its program" TestWall wall_windows.go    '"D:(A;;CC;;;" + service.String() + ")"' '"D:(A;;CC;;;WD)"'
without "a status being written anew" TestStatusRead keep.go 'if err == nil || errors.Is(err, fs.ErrNotExist) || i == 40 {' 'if err == nil || i >= 0 {'
without "the block is looked at"   TestGuard    wall_windows.go    'if r, _, _ := filterGet.Call(uintptr(e), uintptr(unsafe.Pointer(&w.rules[i])), uintptr(unsafe.Pointer(&f))); r != 0 {' 'if r := 0; i < r {'
exit $rc
