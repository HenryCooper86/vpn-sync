# vpn-sync-tunnel

Connects the Windows app's computer to the person's own WireGuard server. One program, `vpn-sync-tunnel.exe`, is both a
Windows service, which runs as SYSTEM and holds the tunnel, and the commands with which the app installs it and tells it what
to do. The tunnel is WireGuard's own service (`golang.zx2c4.com/wireguard/windows`, MIT) and driver (`wireguard.dll`).

```
go test ./...                                    # what needs no Windows: anywhere
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" -o out/amd64/vpn-sync-tunnel.exe .
./fetch-dll.sh amd64 out/amd64                   # the driver, checked; the same for arm64
```

The whole of it runs on GitHub's Windows, for x64; for ARM it is only built: `trial/`, the job "wintunnel" in `tests.yml`; alone with
`gh workflow run tests.yml --ref <branch> -f wintunnel=true`.

`wireguard.dll` is WireGuard LLC's, under its own licence (`wireguard-dll-LICENSE.txt`): it may be passed on unmodified, beside a
program that only uses its published interface. It isn't in the repository, and its licence has to be wherever it is.

## For the app

The app carries `vpn-sync-tunnel.exe`, `wireguard.dll` and `wireguard-dll-LICENSE.txt` in one folder, for the computer's own
kind of processor: an app for x64 on an ARM computer needs the ARM ones. The last line on stdout says what was done; when it
can't, one line on stderr says why, and the exit code is one of these.

| Command | Who | Last line |
|---|---|---|
| `install [--user SID] [--app PROGRAM]` | administrator | `INSTALLED` |
| `remove` | administrator | `REMOVED`, or `REMOVED<tab>restart`: some files go when the computer starts again |
| `connect [--block] [--start]`, the profile on stdin | the person | `UP` |
| `disconnect` | the person | `DOWN` |
| `start on`, `start off` | the person | `START<tab>on`, `START<tab>off` |
| `status` | anybody | `name=value` lines |
| `log` | administrator | the service's last lines |

| Code | |
|---|---|
| 0 | done |
| 2 | not how it's called, or not as an administrator |
| 10 | the profile is refused |
| 11 | the server's name wasn't found |
| 12 | `--block` with a profile that doesn't send everything through the VPN |
| 13 | it isn't installed; `install`: the driver isn't beside it or isn't the one, or it's for another processor |
| 14 | it didn't come up, or down |
| 15 | another change is going on, or the service doesn't answer |
| 16 | another person of this computer installed it |

After 10, 11 and 12 what was up still is.

- **`install`** needs Windows' question once: `ShellExecuteEx` with the verb `runas`, `SEE_MASK_NOCLOSEPROCESS` and `SW_HIDE`; error 1223
  means the person said no. Say who it's for with `--user` (the SID of who runs the app): when an administrator's password is typed in,
  the program runs as that administrator. `--app` is the app's own program: when it's gone, the service removes itself. It ends a
  connection that is up. Needed when `status` says `installed=no` or `installed=other`.
- **`connect`** takes the place of what is up. Block on or off is a new `connect` with or without `--block`. While one that blocks
  makes way for another that blocks, the block holds. When the new one then doesn't come up (14), nothing is up and nothing blocks.
  It takes one to four seconds, most of it Windows making the adapter; give it a minute and a half before giving up on it.
- **`--start`** connects when the computer starts, before anybody signs in. `start on|off` changes it without connecting again.
- **`disconnect`** needs neither a network nor the server, and takes the block and the start with it.
- **`status`**, all of it every time:

```
installed=yes            no; other: not the same as this program, so `install` is due
mine=yes                 no: another person installed it, and this one can't connect
state=on                 off, connecting, stopping
block=yes                no; pending: coming or going, so don't say it blocks
start=yes                it connects when the computer starts
peer=<public key>        whose server
since=1798500000         seconds since 1970; only when it's on, as the next two
rx=1234                  bytes received; rises whenever the server answers, also without traffic
tx=5678
```

With `installed=no` only that and `state=off` are there. `rx` and `tx` are the adapter's: `GetIfEntry2` for the one called `vpnsync` says
the same.

## What runs as SYSTEM, and what it takes

| | Where | Who may |
|---|---|---|
| program, driver, `status`, `result` | `C:\Program Files\VPN Sync Tunnel` | administrators write, everybody reads |
| profile, log, whose it is | `…\Data` | administrators |
| requests | `C:\ProgramData\VPN Sync Tunnel` | who installed it writes and reads, administrators |
| the service `WireGuardTunnel$vpnsync` | | who installed it starts and stops it; administrators change it |

- `connect` and the others put a file `request` in the drop folder and start or stop the service. The service opens it once, without
  following links, while nobody else has it open; looks at whose it is and that it has no second name; reads it; deletes it.
- The profile isn't passed on. It is read against a short list of keys (`profile.go`), each value checked, and written anew. Then it is
  read back as it will be at the computer's next start, before anything of what is up is changed.
- The block is WireGuard's own, which it puts up when `AllowedIPs` has a whole `/0`: so that is what it gets with the block, and two halves
  without. Beside it is one of this program's, for as long as its process lives: WireGuard's goes with its tunnel, this one when the next
  tunnel's is there. When WireGuard's service ends with an error, the process that still blocks starts the service again, for up to 45
  seconds. All of it goes with the process: when that is ended by force nothing blocks until Windows has started the next, about a second.
- When all of IPv4 goes through the VPN all of IPv6 does too, and the other way round. Without the block, questions for names still go
  only to the profile's name servers.
- `install` copies the program that is running, not what lies where it was started from, and the driver only with the checksum that is
  built in. A program that was replaced *before* Windows' question can't be told from the right one: only a signature could say so.
- The service loads the driver only from its own folder, and only with that checksum.

`keep.go` is what the service decides, without anything of Windows in it; `service_windows.go` is one process of it, from start to end.
