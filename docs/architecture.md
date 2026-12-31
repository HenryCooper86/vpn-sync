# How VPN Sync works

This is the inside view, for whoever wants to change VPN Sync or check what it does. It covers what runs where,
how the apps reach a server, what the server does every minute, how subscriptions and the pages for devices
work, where every secret lives, and how a change gets from a pull request to a release and onto the servers.
For what each feature does and how to use it, see [the guide](guide.md). 中文版：[architecture.zh-CN.md](architecture.zh-CN.md).

- [The big picture](#the-big-picture)
- [What's in the repository](#whats-in-the-repository)
- [How the apps reach a server](#how-the-apps-reach-a-server)
- [On the server](#on-the-server)
- [How data moves](#how-data-moves)
- [Security model](#security-model)
- [Build, test and release](#build-test-and-release)

## The big picture

VPN Sync has no service of its own: no account, no cloud, no telemetry. Everything is between your devices and
your own servers. There are three kinds of machines:

- **Your Mac, iPhone, Android phone or PC**, where VPN Sync runs. It manages the servers over SSH. An Android TV can
  manage them too, once you send them to it.
- **Your servers** (any Linux machine with SSH: Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud, Huawei Cloud, a box at home). They run
  the VPNs and a small set of VPN Sync tools that count, limit and report.
- **The devices that connect** (phones, laptops, TVs), which use ordinary VPN apps: WireGuard, OpenVPN Connect,
  AmneziaWG, Hiddify, Shadowrocket and others. They don't need VPN Sync at all. An Android phone that has VPN Sync
  can also connect with it, with WireGuard, AmneziaWG, Reality, Hysteria2, Shadowsocks or OpenVPN: the app fetches its
  own profiles over SSH and brings the tunnel up with a VPN service and libraries of its own, as the TV app does
  ([two libraries in one service](#two-libraries-in-one-vpn-service-on-android)). The first library
  ([androidtunnel/](../androidtunnel/README.md)) has three cores: WireGuard's code,
  AmneziaWG's, and the parts of Xray that Reality, Hysteria2 and Shadowsocks need (kind 3). For kind 3 the settings
  are JSON, which the library reads strictly and builds Xray's configuration from. The app makes that JSON from the
  server's link ([`link/ShareLink.kt` and `link/XrayConfig.kt`](../multiplatform/shared/src/jvmShared/kotlin/local/vpnsync/link/)).
  The golden files in `androidtunnel/testdata/xray/` hold links and the settings they become; the Kotlin tests, the Go
  tests and the server tests all use them. The app keeps a WireGuard profile as the secret `this.<server>`, another as `this/<type>/<server>`, and the
  choice in the setting `this.types` ([more](multiplatform-app.md#connecting-this-phone)). TUIC still
  needs its own app. A Linux computer that has the app can too, with the kernel's WireGuard
  ([below](#what-runs-as-root-on-a-linux-computer)), and a Windows computer, with WireGuard's driver
  ([below](#what-runs-as-system-on-a-windows-computer)). The Mac and iPhone apps don't yet: what would connect them
  (WireGuardKit in a Network Extension, `apple/`) is built only with `VPNSYNC_TUNNEL`, is in no download, and has
  been compiled but never run, because signing it needs a paid Apple account
  ([the steps for then](apple-release.md#the-day-you-have-the-account-the-vpn-on-this-mac-and-iphone)).

```mermaid
flowchart LR
    subgraph you["Where you manage"]
        mac["Mac app"] --> cli["vpn-sync command"]
        term["Terminal (Mac or Linux)"] --> cli
        phone["iPhone and iPad app"]
        kmp["Android, Windows and Linux app"]
        tv["Android TV app"]
    end
    subgraph server["Each of your servers"]
        tools["Server tools<br/>/usr/local/sbin/vpn-*"]
        vpns["The VPNs<br/>OpenVPN, WireGuard, AmneziaWG,<br/>Xray Reality, sing-box add-ons"]
        sub["HTTPS file server<br/>subscriptions and pages"]
        tools --> vpns
        tools --> sub
    end
    cli -- "SSH" --> tools
    phone -- "SSH" --> tools
    kmp -- "SSH" --> tools
    tv -- "SSH" --> tools
    devices["Devices with ordinary VPN apps"] -- "VPN traffic" --> vpns
    devices -- "HTTPS: subscription,<br/>setup page, own page" --> sub
```

The server tools are the one place that knows how to do things on a server. Every client, whether the command,
the Mac app or the phone apps, asks them; none edits the server's files directly. That is why the Mac app, the
iPhone app and the Android/desktop app can all do the same things and agree on what they see.

## What's in the repository

| Folder or file | What it is | Language |
|---|---|---|
| `vpn-sync` | The command for the Mac and Linux. Sync, devices, limits, servers, backups, cloud providers, the `tui` menus, the local `web` dashboard and `doctor` | bash 3.2 |
| `app/` | The Mac app: a window and a menu bar panel. It runs the `vpn-sync` command for everything it does | SwiftUI |
| `ios/` | The iPhone and iPad app, with its own SSH client (`ios/VPNSyncPhone/SSH/`, on swift-nio-ssh) | SwiftUI |
| `shared/` | Swift used by the Mac app, the iPhone app and the demo: parsers for what the server tools print, cloud provider APIs, the sealed export file, the English and Chinese strings | Swift |
| `apple/` | What would connect the Mac and the iPhone, compiled only with `VPNSYNC_TUNNEL` and never run: WireGuard's Apple library (`WireGuardKit/`), the tunnel extension (`Tunnel/`, `Mac/`, `Phone/`), what the app tells the system (`Engine/`) and what app and extension share (`Link/`) | Swift, C, Go |
| `multiplatform/` | The Android, Windows and Linux app and the Android TV app, one codebase (`shared/`, `androidApp/`, `desktopApp/`, `tvApp/`), with its own SSH client (sshj) | Kotlin, Compose Multiplatform |
| `androidtunnel/` | The library that connects the Android phone's and TV's apps, with WireGuard's code, AmneziaWG's and parts of Xray | Go, C |
| `androidopenvpn/` | The second library of those apps: OpenVPN's client core (openvpn3) with OpenSSL, and the way in from Java | C++, bash |
| `wintunnel/` | The Windows service that connects the Windows app's computer, on WireGuard's own tunnel code and signed driver | Go |
| `homegate/` | The program that lets this Mac be the one at home for Reach Home | Go |
| `server/` | Everything that goes onto a server: `install.sh`, the tools in `bin/`, their libraries in `lib/`, add-ons in `addons/`, systemd units in `systemd/` | bash, Python |
| `install-mac.sh`, `install-linux.sh` | Put the command and the server bundle on this computer, and build the Mac app | bash |
| `packaging/` | The Homebrew formula and cask | Ruby |
| `demo/` | Made-up servers for screenshots and the Mac app's button tests | Swift |
| `tests/` | Everything that is tested; see [Build, test and release](#build-test-and-release) | Python, bash, Swift |
| `docs/` | The guide, the phone app notes and this file | Markdown |

## How the apps reach a server

There are two paths, and both end at the same server tools.

**The Mac app runs the command.** For each action it starts `~/.local/bin/vpn-sync` with the right arguments
(`runCLI` in `app/VPNSync.swift`) and shows what it prints. So everything the app does can be done in a terminal,
and the app, the `tui` menus and the command stay level; `tests/test_cli.py` and the button test check that.

**The phone and desktop apps speak SSH themselves.** The iPhone app (swift-nio-ssh) and the Android/Windows/Linux
app (sshj) log in to the server and run the tools directly, as `sudo -n /usr/local/sbin/<tool>` (without sudo
when they log in as root). No Mac is needed
once a server is set up; the Mac hands its servers to the iPhone in a sealed file (`vpn-sync iphone`).

**The command** logs in with OpenSSH: key only (`BatchMode`, `IdentitiesOnly`), the server's host key pinned in its
own `~/.config/vpn-sync/known_hosts` with `StrictHostKeyChecking=yes`, and one shared connection per server for two
minutes (`ControlMaster`). To find a server it tries, in order, its private IP through another server when it is set
up behind one (`JUMP`, an SSH `-W` hop), the last IP it saw, the configured address, the cloud provider's idea
of the address, and the VPN tunnel addresses; at each address the usual SSH port first, then the second one.

### Two libraries in one VPN service on Android

The Android phone's and TV's apps have one `VpnService`, `TunnelService`, and two native libraries behind it: the Go one
([androidtunnel/](../androidtunnel/README.md)) for every type but OpenVPN, and the C++ one
([androidopenvpn/](../androidopenvpn/README.md)) for OpenVPN. The C++ one brings no runtime of its own, so both can be
in one process. `AndroidTunnel.kt` holds at most one tunnel and puts up and takes down under one lock, so neither
library gets a tunnel while there is one in the other. A tun is up before anything connects. For the Go library's types
it is the final one. For OpenVPN the server says what it should be like, so first there is a holding tun that takes all
of IPv4 and that nobody reads (`TunSpec.meanwhile`; it has nothing of IPv6, which Android therefore refuses; a server with IPv6 gives its own later). The real
one is made while the holding one is still there. When the server gives another address later, as over its TCP port,
Android puts the new tun in the place of the old one, and for a few milliseconds packets can go outside: 1 to 8 of
one a millisecond when tried, which only Android's own block prevents. The app keeps a second number (`dup`) of every
tun that it hands to openvpn3. So when a connection that was up ends for good and openvpn3 closes its own, the tun stays, nobody
reads from it and nothing gets out, until Disconnect or until another tunnel is in its place. `LinkStats.over` says that to the model, which shows
**No Answer** with the reason. A first connection that fails for good is just over. What ends the held state: a connection that
succeeds; another type's tunnel, once it's up; Disconnect; Get Its Profile Again or new keys, after a warning; Stop Using, or removing the server or this device from it; a trusted
Wi-Fi, when that setting is on and Android's Always-on VPN isn't (`Away.kt`); and another VPN app. A profile that was fetched again, and whatever connects after the
state has ended, is a first connection.

The setting `this.reached` (`tv.reached`) says that a connection was up. When Android ends the app and starts it again, or
the device restarts and is to connect then, the empty tun goes up first with OpenVPN (`LinkEngine.shutAgain`): before the profile is
read and before the server's name is looked up. A profile that can't be read leaves it held, with that as the reason. The other types come back
without it: a server given by its address lets nothing out from the moment its tunnel is up, which is at once, and one given by a name is
outside until the name is found, as it's looked up in the usual way first. When another type was chosen in the held state, its server's name wasn't
found and the app is then ended, it doesn't come back held. With OpenVPN one thing comes before it: on a
device whose clock is behind the last time the server answered, the clock is waited for, up to 2 minutes and with everything outside, since Android's
network time doesn't come in while a tun leads nowhere (tried on the emulator). Whatever leaves the app Off clears the setting.

Nothing the app does from there opens it (`LinkEngine.shut`, `OneTunnel.shut`), whichever server, type or choice of apps comes next. The
library is stopped and the tun stays. That goes as far as the next tunnel. OpenVPN's is held until it's connected. The Go library's types have no held
state: once the tunnel of one is up, answered or not, it's that type's connection. It lets nothing out while it's up, but what is chosen after it is an
ordinary change, as between any two types: the name is asked for through the tunnel, which is taken down when it isn't found, so things can get out for a few
seconds, and Get Its Profile Again doesn't warn first.

The server's
name can't be asked for through a tun that leads nowhere, so it's asked for on the networks under the VPN
(`Network.getAllByName`). Android lets the app that is the VPN do that for itself, and no other app's packets get out with it. When that finds
nothing within 5 seconds on each network, the addresses that the name led to last are used, for as long as the app runs (`Names` in `TunSpec.kt`); without
any, and with a name server that says nothing, the app says that the name wasn't found after about 50 seconds, several tries together. From the held state a name may lead where it may
lead otherwise with that type: on a TV a WireGuard or AmneziaWG server may be on the home network, one of the other types may not.

While it's held and tried again, the app looks once a second, and before each try, at whether its tun is still the VPN (`LinkModel.up`). Asking
Android for the VPN takes it from any other app, so once another VPN app has it, it isn't asked: the state is over, the app says that another
app took over, and nothing is tried until Connect or, with Connect away from Wi-Fi you trust on, until the next network that isn't trusted, if no
other VPN is up then. The same look says whether Always-on VPN is on, so that a trusted Wi-Fi doesn't end
the state and the notification doesn't offer Disconnect then.

A lookup can't be stopped, so it has a thread of its own that is left to itself. Disconnect, or anything else that is asked for meanwhile, calls the
connection off (`LinkEngine.callOff`): the tun goes at once (0.05 to 0.4 seconds after the press when tried), and an answer that comes later starts nothing. openvpn3
then begins with the tun that is there, if it takes all the apps that are to use the VPN, so Android changes over
once, to the server's own tun. Every failure on the way leaves the tun where it is. What got out in the trial on the
emulator, with a packet each millisecond:

| | Packets |
|---|---|
| Held, and Connect that fails: another certificate, no such name, name server gone | 0 |
| Connect that works, to OpenVPN or WireGuard | 3 to 10, as Android changes over |
| The same with fewer apps in the VPN than before | 89; 0 when it fails |
| With more apps in the VPN than before | 80, also when it fails: they are taken in at once |
| The app's process killed, until Android has started it again | 1,658; between half a second and two seconds |
| From then on with OpenVPN, held, with a name that isn't found | 0 |
| Get Its Profile Again, which says so first, with a server that answers in half a second | 1,028 |

With other apps Android can't change its VPN over in one step, so it takes about a tenth of a second there. Only its own block closes these gaps.

When openvpn3 can't be stopped because a call to Android is stuck,
nothing of any type is put up until it has let go, since the tun of that call would take its place (`OneTunnel.kt`). openvpn3 never gives up by itself, so
the app keeps the time (`OpenVpnLink.kt`): 15 seconds for the first answer, 27 or 39 when the profile has two or three
addresses, and as long again when a connection that was up is being made anew. Then it says **No Answer**, and the
library goes on trying until Disconnect.

### What runs as root on a Linux computer

The Linux app runs as you. To connect the computer itself it needs root, for which there is one helper, `vpn-sync-link`
(`multiplatform/desktopApp/linux/link/`). The `.deb` and `.rpm` bring it; the app from the `.tar.gz` installs it with your password.

| File | What it is |
|---|---|
| `/usr/lib/vpn-sync-link/vpn-sync-link` | the helper: `up`, `down`, `start on\|off`, `trust on\|off`, `network`, `boot`, `remove`, all as root; `here` (which network this is) needs none |
| `/usr/share/polkit-1/actions/local.vpnsync.link.policy` | who may run it with `pkexec`: anyone, with an administrator's password. At the screen it isn't asked for again for a few minutes |
| `/usr/share/polkit-1/rules.d/50-local.vpnsync.link.rules` | the exception: an administrator (a member of `sudo` or `wheel`) at the screen isn't asked at all |
| `vpn-sync-link-block.service`, `vpn-sync-link.service` | the block before there's a network, then the tunnel; enabled only while **Connect when this computer starts** is on and it's connected |
| `90-vpn-sync-link`, among NetworkManager's dispatcher scripts | run by NetworkManager as root when a network comes or goes; while the helper connects by itself or the block is on, it starts `network`, and passes nothing on |
| `/var/lib/vpn-sync-link/` | root only: the profile, the options, the server's last address, the trusted Wi-Fi names |
| `/run/vpn-sync-link/status` | for everyone: how it's connected, no secrets |

- **Who can do what.** A connection, its block and their removal hold for everyone who uses the computer, so they take what a system-wide
  connection of NetworkManager's takes on Ubuntu: an administrator. An administrator at the screen isn't asked; anyone else at the
  screen needs an administrator's password, and so does everybody over SSH, administrators too. polkit before 0.106 (Ubuntu 22.04)
  doesn't read the rule: there the `.deb` says the same in that polkit's own form
  (`/var/lib/polkit-1/localauthority/10-vendor.d/local.vpnsync.link.pkla`), and with the `.tar.gz` everyone is asked.
- **It trusts nothing it's given.** Any program of yours could call it, so it reads the profile against a short list of keys, checks
  each value and writes a new one: a `PostUp` line would be a command as root, and is refused. Wi-Fi names, which anyone nearby can choose,
  come and are kept in hex and are only compared.
- **The tunnel** is a connection of NetworkManager's, kept in `/run`, or `wg-quick`'s where NetworkManager doesn't run or is told to
  leave the network alone (Ubuntu, installed as a server). NetworkManager
  brings it back when networking was off; `wg-quick`'s routing rules are marked so that systemd-networkd leaves them alone.
- **The block** is a table of its own in nftables (`inet vpn_sync_link`). It lets out the tunnel, its own packets to the server,
  DHCP and finding the router, and is there from `up` to `down`, whatever becomes of the tunnel or the app. `nftables.service` empties
  the whole firewall when it's started, loaded again or stopped; systemd then runs the helper, which puts the block back a moment later
  (`/run/systemd/system/nftables.service.d/90-vpn-sync-link.conf`, there while the block is). The status says `block=yes` before the
  block is on and until it's off. Only `nft` can lift it, so the packages require `nftables`; if it's gone all the same, `down` and
  `remove` end with 12 and say so, and a restart of the computer lifts it.
- **IPv6** goes through the tunnel, or nowhere, when the profile has `::/0`, also where it's switched off by sysctl: NetworkManager and
  systemd-networkd switch it on again for the interfaces they set up.
- `down` works without a network and without the server, and leaves routes, rules, firewall and names as they were.

### What runs as SYSTEM on a Windows computer

The Windows app runs as you. To connect the computer itself there is one program, `vpn-sync-tunnel.exe` ([wintunnel/](../wintunnel/README.md)):
a Windows service that runs as SYSTEM (the account Windows itself runs as, with full rights), and the commands with which the app
installs it and tells it what to do. The service is called **VPN Sync Tunnel** (`WireGuardTunnel$vpnsync`). The tunnel is WireGuard's
own service code and its signed driver, `wireguard.dll`.

| Where | What is there | Who may |
|---|---|---|
| `C:\Program Files\VPN Sync Tunnel` | the program, the driver and its licence, the licences of what is built into the program, how it's connected (`status`), the answer to the last request (`result`) | administrators write, everybody reads |
| `…\Data` in it | the profile, the log, who installed it | SYSTEM and administrators |
| `…\Requests` in it | the drop folder: requests to the service | who installed it writes and reads; SYSTEM and administrators |
| the service | | who installed it starts and stops it; only administrators change it |

- **Why it's safe to run as SYSTEM.** `install` asks Windows' permission question once, then copies the running program and the
  driver, only with the checksum that is built in, into Program Files. After that only the person who installed it can start and
  stop the service and hand it a profile. It writes the profile anew from a short list of checked values (`PostUp` and the like are
  refused) and never runs commands from it. It loads the driver only from its own folder, and only with that checksum. A program
  that was replaced *before* Windows' question can't be told from the right one: only a signature could say so, and it isn't signed.
- **How the app hands the profile over.** It runs `connect` as the person, with the profile on its input, never in an argument. The
  command puts a request file in the drop folder and starts the service. The service opens the request once, while nobody else has
  it open, looks at whose it is, that it is a file and that it has no second name, reads it and deletes it. What isn't as it should
  be stays where it is and is logged, and the next request takes its place. The profile is checked and read back as it will be at
  the computer's next start before anything that is up is changed. A refused one leaves what was up. `connect`, `disconnect` and
  `start` answer within 75 seconds; the app waits 90.
- **Why the drop folder holds.** It is where SYSTEM meets what a person without its rights can change. No part of the way to it may
  be a link: it is opened from the disk's first folder on without following any, and what is in it by name inside that open folder.
  A file in it that only administrators can delete keeps the person from turning the folder itself into a link. `install` makes the
  folder anew, and refuses when Program Files is reached through a link. Nothing in it is left to be deleted at the next restart.
- **The block** is WireGuard's own, which it puts up in Windows' filter when the profile's `AllowedIPs` has a whole `/0`: with the
  block the service gives it that, without it two halves. Beside it is a second set of rules of this program's, which lives as long
  as its process: WireGuard's goes with its tunnel, this one only once the next tunnel's is there. They let through the computer
  itself, the tunnel, the service itself (not any other run of its program), DHCP and finding the router. Every ten seconds the
  service looks whether they are still in Windows' filter; when they aren't, it ends as after a crash and is started again. When WireGuard's service ends with an error, the
  process that still blocks starts the service again, for up to 45 seconds. When the process is ended by force, nothing blocks until
  Windows has started the next, about a second. A profile that doesn't send everything through the VPN is refused with the block.
- **IPv6 and names.** When all of IPv4 goes through the VPN, all of IPv6 does too, and the other way round. Without the block,
  questions for names still go only to the profile's name servers.
- **At start-up** the service starts with Windows, before anybody signs in, and ends at once if there is nothing to connect with.
  With **Connect when this computer starts** it connects with the profile it kept; nothing blocks before that. Without the block it
  looks the server's name up again first; with it, or when nothing answers, it takes the address it had. When Windows isn't ready for
  the new adapter it tries again, up to three times, and Windows starts a service that failed again.
- **When the app is gone.** When the computer starts, and when the service is started with nothing to do, it looks whether the app
  that installed it is still there; not while it's connected. **Gone** (the app or its folder is missing, and the folder above that
  is there): it doesn't connect, so nothing is blocked, and removes itself, also with **Connect when this computer starts** on.
  **It can't tell** (more is missing, its disk isn't there, something can't be looked at; a person's folder may come only when they
  sign in, from another computer or a file of its own): it doesn't connect at that start, keeps the profile and removes nothing. On
  such a computer connecting at the start does nothing until the folder is there at the start, and after the app was deleted only
  `remove` takes the service away. With Windows' fast startup, **Shut down** isn't a start for services.
- **How it removes itself.** `remove`, after Windows' question, and the service itself when the app is gone: the service is stopped
  and deleted, WireGuard's driver is taken out (unless another WireGuard needs it) and the folders are deleted. A file in use, such
  as the service's own program when it removes itself, is moved into a folder `VPN Sync Tunnel.old-…` beside them and goes at the
  next restart. Only such moved files are ever registered for that, so installing again before the restart is safe. After `remove`,
  Windows' stopped `WireGuard` driver entry stays.

**What the tools print** is a small line protocol: one record per line, tab-separated, an upper-case word first.
For example `vpn-update status` prints, among other lines,

```
TOOLS	1.24.0
UPDATE	xray	Xray	26.10.2	26.11.9	1	urgent
```

`vpn-status` streams `SNAPSHOT`, `WG`, `OVPN`, `USAGE`, `LIMIT`, `PAUSED` and other lines, and ends a snapshot
with `END`; `vpn-status --watch 3` keeps sending one every 3 seconds, which is what the live views show. Each
tool's header comment defines its lines and its exit codes (64 usage, 65 refused, 66 not installed, 69 no answer,
70 failed, 75 busy). The Swift parsers in `shared/` (`Snapshot.swift`, `UsageModel.swift`, `Report.swift`,
`Upkeep.swift`) and their Kotlin twins read them. For scripts, the command also gives JSON (`--json`).

**Versions.** The server tools have a version (`server/lib/VERSION`, on the server in
`/usr/local/lib/vpn-sync/VERSION`). Every client knows the version it was built with
(`shared/ServerTools.swift`, `ServerTools.kt`) and says when a server's tools are older or newer.

## On the server

`install.sh` runs as root. It installs OpenVPN and WireGuard with Nyr's installers (pinned to a commit and
checked against a SHA-256 before they run, and driven by `expect`), keeps them if they're already there, copies
the tools, and enables the timers. Other VPNs are added later with their own tools.

| What | How it runs |
|---|---|
| OpenVPN, WireGuard | Nyr's road-warrior setups: `openvpn-server@server`, `wg-quick@wg0` |
| VLESS + Reality | Xray, `xray.service`, set up by `vpn-reality` |
| Hysteria2, Shadowsocks 2022, TUIC | sing-box, one `vpnsync-<id>.service` each, as `nobody`, by `vpn-addon` |
| AmneziaWG, AdGuard Home, Netdata, Pocket ID, fail2ban, swap, BBR, automatic security updates | add-ons, `vpn-addon install <id>` |
| The tools | `/usr/local/sbin/vpn-*`, libraries in `/usr/local/lib/vpn-sync/` |
| Settings | `/etc/vpn-sync.conf`, `/etc/vpn-sync/` (add-ons, subscriptions, alerts, dynamic DNS, IPv6, second SSH port) |
| State | `/var/lib/vpn-sync/` (usage, the 24-hour report, alert state, upkeep), `/var/lib/vpn-sync-sub/` (the subscription web root) |

**What runs by itself:**

| Unit | When | What it does |
|---|---|---|
| `vpn-usage.timer` | every minute | `vpn-usage collect` (count, enforce limits, pauses and hours), then `vpn-report collect` (connects and drops, and from how many places each device is in use), then `vpn-notify check` (alerts) |
| `vpn-endpoint-sync.timer` | every 15 minutes | Rewrites the profiles' endpoint when the server's public IP changes, and updates dynamic DNS |
| `vpn-upkeep.timer` | daily | `vpn-update check`: are Xray and sing-box current, are security updates or a reboot waiting. Changes nothing |
| `vpnsync-sub.service` | always, when subscriptions are on | The HTTPS file server for subscriptions and pages |
| `vpnsync-sub-renew.timer` | every 6 hours | Renews the Let's Encrypt certificate when it's due, writes the files and restarts the file server on new code |
| `vpnsync-count.service` | always, when counting is on | Counts the sing-box add-ons' data per device |
| `vpnsync-ssh.service` | always, when a second SSH port is on | A second sshd on another port, kept in step with the main one |

## How data moves

### Sync: profiles onto the Mac

`vpn-sync` (or **Sync Now**) finds the server, fixes its address in the profiles if the IP changed, and copies
each device's profiles to `~/Desktop/<server>-<ip>/` (OpenVPN, WireGuard, Reality, links). It also rewrites the
profiles already saved in OpenVPN Connect, so they follow the server's new IP. `--check` looks without changing
anything.

### Usage, limits and pauses

```mermaid
flowchart LR
    t["vpn-usage.timer<br/>every minute"] --> c["vpn-usage collect"]
    c --> r1["Read counters:<br/>OpenVPN status, WireGuard,<br/>Xray stats, AmneziaWG,<br/>sing-box via vpnsync-count"]
    r1 --> d["Add the change to<br/>day, hour and per-device<br/>hour files"]
    d --> e{"Paused, past its last day,<br/>over a limit, outside<br/>its hours?"}
    e -- "yes" --> b["Block the device:<br/>firewall chain VPNSYNC-BLOCK;<br/>taken out of Reality and<br/>sing-box until resumed"]
    e -- "no" --> u["Let it through"]
    d --> s["Subscription info files<br/>(what's left, the device page)"]
    c --> rep["vpn-report collect"] --> n["vpn-notify check<br/>ntfy, Telegram, webhook"]
```

- Counts live in `/var/lib/vpn-sync/usage/`: one file per day (`day-YYYY-MM-DD.tsv`), per hour, and per device per
  hour, plus `seen.tsv` (which VPN a device last used, and since when). Hour files go after 2 days, day files
  after 400. `vpn-usage history` adds the day files up: each day, and each device's months. The apps work out the
  trends from that (`UsageHistory`), the same way in Swift, Kotlin and the command (`tests/parity/history.txt`).
- Limits are daily or monthly, per device or per person (the sum of their devices), and either alert or pause. A
  last day, internet hours (up to 7 rules, in the owner's time zone) and a manual pause work the same way. Each
  run works it out again, in this order: manual pause, last day, limits, hours, places at once.
- Places at once: `vpn-report collect` keeps what it saw of each device in the last 30 minutes (networks only) in
  `/var/lib/vpn-sync/report/places.json` and replaces `places.tsv` next to it every minute with the counts. The next
  minute's `vpn-usage collect` compares them with the limits (`places.tsv` and `pplaces.tsv` in
  `/var/lib/vpn-sync/usage/`), keeps running pauses in `places-held.tsv` and who is over in `places-over.tsv` (which
  `vpn-notify` reads). A count older than 3 minutes pauses nobody. Reality's times come from Xray's online list, the
  add-ons' networks from `vpnsync-count`.
- A pause doesn't revoke anything: the device's VPN addresses are dropped in the `VPNSYNC-BLOCK` chain, first in
  `FORWARD`, for IPv4 and IPv6. On Reality, AmneziaWG and the sing-box add-ons the device is taken out of the running
  configuration until it is resumed.
- A speed cap is a `tc` policer on WireGuard and OpenVPN.
- `vpn-notify` sends alerts through ntfy, Telegram or a webhook: a VPN down or back, a reboot, a new IP, memory or
  disk over 90%, a pause, a last day close, a certificate or dynamic DNS problem, a watched server down. Failed
  sends are tried again for a day. A server can watch others (`vpn-notify watch`) and send a heartbeat.

### Subscriptions, setup pages and device pages

When subscriptions are on, the server gets a Let's Encrypt certificate for its IP (or its dynamic DNS name) with
`lego`, and `subserve.py` serves HTTPS, by default on TCP 8446, as its own unprivileged user. It answers three
kinds of addresses, each with a secret in it:

| Address | What it is | Its secret |
|---|---|---|
| `/s/TOKEN` | The subscription: the device's VLESS + Reality, Hysteria2, Shadowsocks and TUIC links, or a Clash config for apps that ask for one | 43 random characters. It holds the device's VPN keys, like a password; `vpn-sync sub <server> rotate <device>` replaces it |
| `/p/TOKEN` | The one-time setup page: the right app for the system it's opened on, the profiles and QR codes, "Add it to Hiddify" | Opens with a button press (so a chat preview can't use it up), then stays readable for 15 minutes. Expires after 24 hours unless set otherwise |
| `/u/PAGE` | The device's own page: in use or not, why it's paused, what it has left, today's and the last 30 days' use, and the owner's message and contact (`notice.json` in the web root) | Derived one way from the subscription token (SHA-256), so it can't be turned back into it. Opens the page only, not the VPN |

```mermaid
sequenceDiagram
    participant D as Device app (e.g. Hiddify)
    participant S as File server on your server
    participant U as vpn-usage (every minute)
    U->>S: info files: used, total, last day, page data
    D->>S: GET /s/TOKEN
    S-->>D: links or Clash config<br/>subscription-userinfo: upload, download, total, expire<br/>profile-web-page-url: https://…/u/PAGE<br/>support-url: the owner's contact
    D->>S: GET /u/PAGE (when the person opens it)
    S-->>D: the device's page (no scripts, updates every minute)
```

The web root keeps files under the SHA-256 of each token, not the token, and no token is written to a log.

### Alerts, upkeep and the rest

- **Upkeep:** `vpn-update check` (daily) and `vpn-update apply` (when you press Update): new Xray or sing-box
  releases are downloaded, checked against GitHub's SHA-256, tried, and rolled back if they don't start.
  Security updates come from the system's package manager.
- **Backups:** `vpn-backup` on the server; the command encrypts the copy on your computer (AES-256 with
  HMAC-SHA256, the key from your passphrase with PBKDF2), and can do it every hour by itself.
- **Dynamic DNS** (DuckDNS, Cloudflare, a name of your own), **IPv6**, a **second SSH port**, a **security audit**
  (`vpn-audit`, `--harden`) and **servers watching each other** are each one tool on the server.
  With a name of one's own (`vpn-ddns set own`), `/etc/vpn-sync/ddns.conf` holds no token and `update` only looks
  the name up, with exit status 1 while it doesn't lead to the server. `vpn-notify` then sends the alert `ddnsown`,
  or `ipown` after a new IP, and says once when the name leads there again.
- **Privacy** (`vpn-privacy`): firewall rules that keep devices apart and block the cloud's metadata address, a DNS
  forwarder over TLS, and how long the system's logs are kept. Each is its own switch and can be taken back.
- **Reach Home** (`vpn-home`): a WireGuard interface of its own (`wghome`) that something at home calls, addresses that
  stand for what is shared (10.80-111.77.0/24), firewall rules that let only the named devices through and nothing back,
  and a resolver that answers the `.home` names to them alone. At home: a script on Linux, `homegate/` (WireGuard and a
  network stack inside one program, without root) in the Mac app, or a router's own WireGuard.
- **Two Servers in a Row** (`vpn-relay`): the first server passes the device's WireGuard packets on to the second one's
  port and has no key for them; the device's profile names the first and holds the second one's keys. A name that leads
  elsewhere is followed within a minute.
- **Stronger Disguise** (`vpn-addon strong`): a second AmneziaWG interface with version 3.1's settings (version 2's on a server from before 1.19 until it's renewed), beside the first.
- **Choose Sites** (`vpn-sub sites`): rules in the Clash profile of one device's subscription, written by `lib/subrender.py`.
- **Connect Automatically:** `vpn-sub invite --auto` makes a setup page with a configuration profile for WireGuard's app,
  with the on-demand rules in it (`lib/subauto.py`). Nothing on the server decides when a device connects.
- **Am I Protected?** runs in the app alone, on the device: it asks two public services for the address they see, and
  looks up which interface the DNS servers are reached by.
- **Cloud providers:** the apps ask Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud or Huawei Cloud for a server's address, its data
  allowance, its firewall, and can stop and start servers; the Mac app and the command can also create and delete them. VPN Sync only removes firewall rules it added.

## Security model

**Where secrets live:**

| Secret | Mac | iPhone and iPad | Android | Windows, Linux | On the server |
|---|---|---|---|---|---|
| SSH key | `~/.config/vpn-sync/keys/` (only you can read it) | Keychain, this device only, when unlocked | Android Keystore wraps it; private app storage | Credential Manager; Secret Service (or a file only you can read) | your public key in `authorized_keys` |
| Lightsail key, provider tokens | Keychain; passed to curl on its input, never its command line | Keychain | as the SSH key | as the SSH key | not there |
| Backup passphrase | Keychain | not there | not there | not there | not there |
| Subscription tokens | asked of the server when needed | the same | the same | the same | `/etc/vpn-sync/sub/tokens.tsv` (root only) |
| Devices' VPN keys | in the profiles you sync to the Desktop | read from the server when shown | the same | the same | in each VPN's configuration |

- **The apps lock:** Touch ID or the password on the Mac, Face ID on the iPhone, the biometric prompt on Android, Windows
  Hello on Windows. The TV asks for its PIN before a change.
- **A Linux computer that connects by itself** keeps its WireGuard profile where the app keeps its SSH keys, and from **Connect**
  to **Disconnect** (and for as long as it's to connect by itself) once more in `/var/lib/vpn-sync-link`, for root only. A computer that
  loses its power, or is turned off, while it's connected keeps that copy, with its key, also when it isn't to connect at the start: until
  the next **Disconnect**, or until the app is removed.
- **A Windows computer that connects by itself** keeps its WireGuard profile where the app keeps its SSH keys, and while it's connected
  (or is to connect by itself) once more in `C:\Program Files\VPN Sync Tunnel\Data`, which only SYSTEM and administrators can open.
  **Disconnect** deletes that copy. One that was up when the computer went down, and isn't to connect at the start, is deleted when the
  service next starts.
- **A TV** keeps its own profile, and the SSH keys of the servers sent to it, in private app storage, wrapped by the
  Android Keystore; it gets no cloud keys.
- **Host keys are pinned** when a server is added, and a changed key stops every connection until you trust the
  new one (**Fetch New Host Key…**). The iPhone gets the pinned keys in the Mac's export; the Android and desktop
  app shows the fingerprint on the first connection and pins it.
- **The iPhone export** is sealed (AES-GCM) with a passphrase shown once. From the Mac app it carries the
  Lightsail key or a provider's token only when you tick it; `vpn-sync iphone` includes the saved ones unless
  you add `--no-key`.
- **What a secret opens:** a subscription address or a setup link gives the VPN to whoever has it; a device page
  address shows that device's use and nothing else; the local `vpn-sync web` dashboard listens on 127.0.0.1 only,
  with a key that is new at every start.
- **Downloads are checked:** Nyr's installers are pinned by commit and SHA-256; Xray, sing-box, lego, Pocket ID and AdGuard
  Home are checked against the SHA-256 published with their GitHub release (which catches a damaged or swapped
  download, not a release that was itself tampered with). AmneziaWG comes from its package repository through
  the system's package manager.
- **On the server**, files with secrets are root only (written with umask 077); `vpn-audit --harden` also turns
  off SSH password login when a key is in place. The 24-hour report keeps only a device's /24 (or /48), not its
  address.
- **What leaves your devices:** SSH to your servers; your cloud provider's API; GitHub's API once a day for the
  newest version number (can be turned off); Let's Encrypt; an IP lookup service; your dynamic DNS provider;
  your alert service. Nothing else. The full list is in the guide's
  [Privacy and security](guide.md#privacy-and-security).

How to report a problem: [SECURITY.md](../SECURITY.md).

## Build, test and release

```mermaid
flowchart LR
    pr["Pull request"] --> ci["Tests workflow"]
    ci --> m["main<br/>(pull requests only,<br/>required checks passing)"]
    m --> rel["GitHub release vX.Y.Z"]
    rel --> rw["Release workflow:<br/>Mac zip and dmg, APKs (phone, TV),<br/>Windows msi, Linux deb, rpm,<br/>tar.gz (x64, arm64), SHA256SUMS"]
    rw -.->|updated from it| site["Website download pages"]
    rw -.->|updated from it| brew["Homebrew tap"]
    m --> mac["Your Mac: install-mac.sh"]
    mac --> srv["Your servers:<br/>vpn-sync update SERVER tools"]
    m --> ios["iPhone: built from source in Xcode"]
```

**Code scanning** (`.github/workflows/codeql.yml`) is GitHub's CodeQL over the workflows, C, Go, Kotlin, Python,
Ruby and Swift, on every pull request, every push to `main` and once a week; what it finds is under **Security** on
GitHub. Kotlin and Swift are compiled there with this project's own steps, so GitHub's "default setup" for code
scanning stays off. Swift needs a Mac, so a pull request has it scanned only when it changes Swift.

**Tests** (`.github/workflows/tests.yml`) run on every pull request and push to `main`. `main` takes pull requests
only, and only with the `server`, `mac` and `mac-controls` checks passing. Every Monday `server`, `multiplatform`
and `real` run again on their own:

| Job | Runs on | What it checks |
|---|---|---|
| `server` | Ubuntu | ShellCheck; the Python tests (subscriptions, reports, alerts, counters, the web dashboard, docs, versions); the server tools in throwaway Docker containers with real WireGuard, OpenVPN, iptables and `tc` |
| `linux` | Ubuntu | The command (`tests/test_cli.py`, with stand-ins for ssh, the cloud and the Keychain) and the Linux install |
| `mac` | macOS | The command again, the shared Swift, the iPhone app's logic, the Mac app built for Apple silicon and Intel, the iPhone app built for the simulator, a build with the oldest supported Xcode, the Go helper for Reach Home, and the release signing script |
| `mac-controls (1)`–`(4)` | macOS | The Mac app's own buttons, pressed one by one on made-up servers (`tests/app-buttons.txt`): each must run exactly the command its line names, and the menus must have the same |
| `multiplatform` | Ubuntu | The Kotlin tests, the Android app, the TV app and the desktop app; the Go tests of the Android apps' VPN (`androidtunnel/`) and its library; the OpenVPN library (`androidopenvpn/`) and its checks; no APK has a native library that isn't on the list, or another VPN service than the app's |
| `desktop` | Ubuntu, Windows | The desktop app packaged, installed and started (`.msi`, `.deb`, `.rpm`, `.tar.gz`); the `.msi` carries the part that connects, byte for byte as built |
| `wintunnel` | Windows | What connects the Windows app's computer, for pull requests that change it and with its box ticked: built, installed for a standard account, connected to a server on the same machine, the block, a second account, removed, the app deleted; each defence is taken out of a copy, and a test has to fail; then the app's side drives the same program |
| `real` | Ubuntu | Weekly or on request: real installs on Debian, Ubuntu, AlmaLinux, Rocky, Fedora and CentOS Stream, real Reality, AmneziaWG, AdGuard and certificates |

**Versions** live in `app/Info.plist` (the Mac app; the Android, TV and desktop apps take theirs from it), the
iPhone project's `MARKETING_VERSION`, the `VPN_SYNC_VERSION` line of `vpn-sync` (the command) and
`server/lib/VERSION` (the server tools, also in `shared/ServerTools.swift` and `ServerTools.kt`).
`tests/test_version.py` keeps them in step: the Mac app and the command have the same version, the server tools
match `ServerTools.swift`, the apps share the server tools' major and minor and are at least as new, and
`CHANGELOG.md` has a section for each.

**A release** is published on GitHub with the changelog section as its notes. `.github/workflows/release.yml` then
builds and attaches the files: the Mac app as a zip and a dmg (signed ad hoc, so macOS asks once), the Android APKs
for phones and TVs (signed with VPN Sync's own key, kept in GitHub secrets, so updates install over the old one), the Windows `.msi`,
and for Linux `.deb`, `.rpm` and `.tar.gz` for x64 and arm64, then one `SHA256SUMS` over all of them. It checks that
the tag matches the app's version before it builds anything.

**After a release:**

- `packaging/sign-release.sh vX.Y.Z`, on the maintainer's Mac, signs `SHA256SUMS`. Until then the apps' **Update** button
  says the update isn't ready ([updates.md](updates.md)).
- The website's download pages are filled in from that release, every file with its size and SHA-256 (a script
  in the website's own repository).
- The Homebrew tap (`HenryCooper86/homebrew-vpn-sync`) is given the new tag's URL and SHA-256 with
  `packaging/homebrew/update-formula.sh`; the release workflow prints the formula and cask to compare, and
  pushes nothing.
- Servers get the new tools with `vpn-sync update <server> tools` (or **Update** in the apps): the command packs
  the server bundle, pipes it over SSH into a private folder on the server, runs `install.sh` there with sudo and
  removes it. `install.sh` writes the version last, so an install that stopped half way still counts as the old one.
- The iPhone app isn't in the release: it is built from source with Xcode ([ios-app.md](ios-app.md)).

How to make a change, and what a new command needs (help, completion, a menu entry, a place in the Mac app,
both languages, a test): [CONTRIBUTING.md](../CONTRIBUTING.md).
