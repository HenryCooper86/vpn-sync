English | [简体中文](guide.zh-CN.md)

# VPN Sync guide

[See](#see) · [Control](#control) · [Profiles](#profiles-and-ip-changes) ·
[Blocked networks](#blocked-networks) · [Add-ons](#add-ons) · [Subscriptions](#subscriptions) ·
[Backup](#backup-and-migration) · [Lightsail](#aws-lightsail) · [iPhone](#iphone) · [Settings](#settings) ·
[Command line](#command-line) · [How it works](#how-it-works) · [Privacy](#privacy-and-security) ·
[Limits](#limits-worth-knowing)

## See

- **All servers:** switch between them, or see all of them in the menu bar. A server behind a
  firewall is reached through another one over a private network.
- **Live view:** who's connected, on which VPN, from which country and port, since when and how
  fast, with a log and a notification for each connect and disconnect.
- **Traffic:** speed over time, data per device and protocol, and the server's traffic per day.
- **Server health:** CPU, memory, disk and load. An alert when memory or disk passes 90%.
- **Upkeep** (Traffic tab): whether the server wants a restart, its pending security updates, and newer
  versions of Xray and sing-box. **Update** downloads the new one, checks it against its checksum, tests your
  settings with it, and goes back to the old one if a VPN doesn't come up. Nothing updates by itself. It also says
  when the server's own tools are older than the app; **Update** there replaces them and leaves the VPNs as they are.
- **Networks** (24-hour report): what worked on each network in the last 7 days. A VPN that connects and
  goes silent within 5 minutes, most times, is named as probably blocked there, with what works instead.
  Only networks are kept (203.0.113.0). Reality is said to work once a connection lasted 5 minutes, and never to be
  cut: it doesn't show why it went quiet. Of the add-ons only AmneziaWG is recorded.
- **Speed test:** latency, download and upload over your network, and through the VPN you're on.
- **24-hour report** (Activity → **24-Hour Report…**, or **Last 24 Hours…** in a device's menu): when
  each device was connected, how often it dropped and why, refused certificates, VPN and server
  faults, and VPN ports that didn't answer from your Mac's network. Each device gets a verdict:
  good, unstable, problem, paused or not connected.
  - The server records it every minute, also while the apps are closed, and keeps 7 days.
  - A device stuck reconnecting is named as a problem, with whether others near it stayed connected.
  - A dropped OpenVPN connection often says why. WireGuard never does: a device counts as gone 3
    minutes after its last handshake; nor does AmneziaWG. Reality only shows while it's in use, so a phone doing
    nothing isn't a drop. The other add-ons only show whether they were running.
  - A device that a network blocks never reaches the server, so the server can't see that. "Probably
    blocked" comes from the Mac's or iPhone's own checks, on the network it was on.

## Control

- **Devices:** add or remove one or many, on every VPN at once. Names are checked first.
- **Usage limits:** a daily or monthly limit per device that alerts at 80% and 100%, or also pauses
  it. Pause by hand too: the device stays connected, and nothing is revoked.
- **Last day:** the last day a device has internet, for a guest or a trial. After it the device is
  paused on every VPN until you change the day; nothing is revoked, and its profiles stay the same.
- **People:** give devices to a person. They count together for one limit and one last day, and pause with
  one button. A device keeps its own limits too.
- **Labels:** a name of your own for a device. Its real name and its profiles stay.
- **Speed cap:** the most a device gets, down and up, on WireGuard and OpenVPN.
- **Internet hours:** when a device has internet, up to 7 times a week. Outside them it's paused, and back by
  itself. **Resume** gives it internet until its next hours begin.
- **Replace Keys:** for a lost phone. The old profile stops working on every VPN at once, as do its
  subscription address and setup link; the limit, person, label and the rest stay.
- **Services:** start, stop or restart each VPN, or reboot the server. Each asks first.
- **Ports:** move OpenVPN, WireGuard or Reality to another port. The server, its firewall, every profile and
  the Lightsail firewall change together.
- **A second OpenVPN port:** for example UDP 1194 next to TCP 443. New profiles list both, so a
  client can try the second when the first doesn't answer. Older profiles keep working.
- **Alerts from the server** (Settings → Alerts): each server can message you by itself through ntfy,
  Telegram or a webhook, also while your Mac and iPhone are off: a VPN that failed or works again, a
  restart, a new IP, memory or disk over 90%, devices that reached a limit or their last day, and subscriptions that
  stopped or whose certificate isn't renewed. Off until you set it up.

## Profiles and IP changes

- **Files:** `.ovpn` and WireGuard `.conf` with a QR code. Reality and add-on VPNs give a link and a
  QR code. They land in `~/Desktop/<server>-<ip>/`.
- **Check** compares the server's profiles with your copies and lists what a sync would change.
- **A new IP:** the server rewrites its own profiles at boot and every 15 minutes. The Mac pulls
  fresh copies and fixes OpenVPN Connect. With a Lightsail key, it finds the new IP by itself.
- **China direct** (**Make China-Direct Profiles…** in a device's menu, or `vpn-sync split`): a WireGuard and
  an OpenVPN profile that send most Chinese addresses (about 90%) past the VPN, from the Mac's country table.
  They're files, too big for a QR code, and a sync keeps them current. With the WireGuard one, other private
  networks aren't reached through the VPN.
- **One address per device:** see [Subscriptions](#subscriptions).

## Blocked networks

- **Blocking alerts:** every few minutes, and when your network changes, the Mac sends a real
  handshake to each VPN port over Wi-Fi or Ethernet, not through the VPN. If a port is silent while
  others on that server answer, it tells you which is probably blocked and which works. The iPhone
  checks when you open a server. Hysteria2 and TUIC can't be checked this way.
- **VLESS + Reality:** looks like a visit to an ordinary HTTPS site, which makes it hard to block. Xray is
  downloaded from its release and checked against its checksum. Use it with V2Box, Streisand,
  FoXray or Shadowrocket. **Change Ports…** also has the site it looks like, and XHTTP: a second link for every device,
  over HTTP requests instead of one long connection, for networks that cut the first (TCP 8448). Not every app knows
  XHTTP; a Clash profile leaves it out.
- **A second SSH port** (**Edit Server…** on the Mac, the server's page on the iPhone): when a network cuts SSH,
  the apps try this port next, and remember which one worked. Off until you turn it on, as it opens another port
  (TCP 8447) to the internet. It takes keys only and runs apart from the server's own SSH, which isn't touched.

## Add-ons

The **+** next to the services installs more on a server:

| VPNs | Services |
|---|---|
| Hysteria2 | AdGuard Home, as the VPNs' ad-blocking DNS |
| Shadowsocks 2022 | fail2ban for SSH |
| TUIC v5 | Automatic security updates |
| AmneziaWG | TCP BBR |
| | Netdata |
| | Swap file, for a server with 512 MB or 1 GB of memory |

- Hysteria2, Shadowsocks and TUIC run on sing-box. Each device gets a link and a QR code. Hysteria2 and TUIC
  links skip the certificate check.
- **Port hopping** (Hysteria2's entry in the **+**): a range of UDP ports, 20000-20199 unless you choose, leads to
  Hysteria2's own and is named in its links, for networks that slow one port down. Off until you turn it on. On other
  providers than Lightsail, open the range in their firewall.
- **Swap file:** for a server with 512 MB or 1 GB of memory and no swap. 1 GB of its disk stands in for memory, so
  an update of the server itself can't use all of it up and leave the server not answering. Upkeep says when a
  server would do well with one. Swap that a server has already is never touched.
- **AmneziaWG** is WireGuard that's harder to recognise. Each device gets a profile and QR code for the AmneziaWG
  app. It needs Ubuntu 22.04 or newer, 900 MB of memory with swap, and no Secure Boot. Installing builds a kernel
  module: about 5 minutes, during which other changes to that server wait or ask you to try again.
- **Your own script:** you see it before it runs, as root. VPN Sync then manages the services and ports it added.
- Removing an add-on takes out what it installed and restores the settings it changed. Packages it
  pulled in may stay. A custom script's files stay too.

## Subscriptions

One https address per device, with its Reality, Hysteria2, Shadowsocks and TUIC servers. Shadowrocket,
Stash, Hiddify, Streisand or V2Box reads it again by itself, so new servers and changed links arrive
without sending anything. Apps that read Clash profiles also get Chinese sites going direct.

- **Turn on** per server: the **+** next to its services, **Subscriptions** → **Turn On…**. The server makes a
  Let's Encrypt account and gets a certificate for its IP. It needs TCP 80 and 8446, opened for you on Lightsail.
- **A device's address:** **Subscription Address…** in its menu on the Mac, or its page on the iPhone: QR code,
  copy, and **New Address…**, which makes the old one useless.
- The address has the server's IP in it. With a static IP it stays; otherwise a new IP means a new address.
- **One-time setup link** (on the Mac with the address, on the iPhone on the device's page): a page with the
  device's profiles, QR codes and which app to install, in English or Chinese. It can be opened once, within 1 hour
  to 7 days, and stays for 15 minutes after that. Opening it takes a press, so a chat app's preview doesn't use it
  up. **Take Back** ends it.
- **Several servers in one address** is for the terminal, as it gives the holder those servers too:
  `vpn-sync sub <server> push <device> <other server>`.

## Backup and migration

In the Mac app, **Settings → Backups**: a folder, a passphrase (kept in this Mac's Keychain), every day or week,
and how many to keep. It runs while the app is open, and a missed one runs the next time. **Restore…** is there
too. Or from the terminal:

```
vpn-sync backup tokyo ~/tokyo.vpnbackup
vpn-sync restore osaka ~/tokyo.vpnbackup
```

- **In it:** OpenVPN's certificates, WireGuard's peers, the devices' profiles, Reality, Hysteria2,
  Shadowsocks 2022 and TUIC with their users, and the limits, last days, pauses and usage. Security
  updates, fail2ban and BBR are installed again.
- **Not in it:** subscription addresses (they have the server's IP in them), server alerts, AdGuard Home,
  Netdata, AmneziaWG, your own scripts and the 24-hour report. It says what you had, so you can set it up again.
- **The passphrase** isn't kept on the server or in the file (the Mac's Keychain has it if you use Settings).
  Without it, the file can't be opened. A changed file or a wrong passphrase is refused before anything is
  decrypted.
- **Restore** needs a server you've added to VPN Sync. It installs the same VPNs on the same ports, puts the
  keys and devices in, and writes the new IP into every profile. If a VPN doesn't start, the server is put
  back as it was.
- **Devices just reconnect** if the new server gets the old static IP (as on Lightsail or EC2), or their
  profiles have a host name that you point at it (within a week). Otherwise they need their new profiles.
  If the IP is set on the server's own network interface, move it before you restore.
- **A server that has VPNs** is left alone unless you add `--replace`. Its devices then are those in the
  backup: ones added since stop working, and ones removed since work again. Reality and add-ons that
  aren't in the backup keep the users they have. What was there is kept in
  `/root/vpn-sync-backups/before-restore-….tar.gz` (not encrypted, readable by root; `vpn-backup restore`
  on the server takes it).
- Turn the old server off once the new one works. While both run, the same keys open both.

## AWS Lightsail

With a Lightsail key (**Settings → Lightsail** shows the policy it needs):

- **Start and stop** servers from the Mac, menu bar or iPhone. Stopping closes their VPN ports in the
  Lightsail firewall (SSH stays open); starting opens them again.
- **Make IP Static:** one click. The address changes once, then stays.
- **Data allowance:** this month's data against the plan, and where the month is heading.
- **Snapshots:** one before an install or a port change; only the newest finished one is kept.
  Going back is done by hand in the Lightsail console. Lightsail charges for snapshots.
- **Firewall:** ports are opened and closed as you install, move or remove VPNs.

The key can read instances and their data use, start and stop them, change their firewall ports,
attach a static IP, and take and delete snapshots. It can't create or delete instances.

## iPhone

The same servers over SSH, without the Mac: live view, the 24-hour report, ports, data allowance, server health, speed
test, limits, devices and profiles, services, start and stop. **Check Profiles** says whether the
profiles use the current IP and what changed since last time.

**Shortcuts and Siri:** "Who's online", "Pause device", "Resume device" and "Open server". With the app's lock on
they ask for Face ID, and pausing asks first. There are no widgets: they need a paid Apple account.

Set it up with **Settings → iPhone → Export for iPhone…** on the Mac. Tick **Include the Lightsail
key** for the Lightsail features. More in [the iPhone notes](ios-app.md).

To use the Mac app's own icon (`app/logo.local.png`), run `swift make-local-icon.swift` in `ios/` and
add `VPNSYNC_APP_ICON = AppIconLocal` to `ios/Local.xcconfig`.

## Settings

Open with the gear or ⌘, for notifications, limit alerts, appearance, the Lightsail key and the
iPhone export. Both apps are in English and Simplified Chinese. To choose one: on the Mac,
**Settings → Appearance → Language**; on the iPhone, **Settings → Language**.

## Command line

```
vpn-sync [server...]                       sync profiles to the Desktop
vpn-sync --check [server]                  what a sync would change (changes nothing)
vpn-sync --add a,b,c <server>              add devices
vpn-sync --remove a,b <server>             remove devices
vpn-sync status | watch <server>           who's connected, once or live
vpn-sync usage | limits [server...]        data per device; only those with a limit
vpn-sync limit <server> <device> --daily 2GB --monthly 50GB --action alert|pause
vpn-sync expire <server> <device> <yyyy-mm-dd | 30d | never>    its last day with internet
vpn-sync pause | resume <server> <device>
vpn-sync alerts <server> set ntfy|telegram|webhook | status | test | off
vpn-sync label <server> <device> <text> | --clear         the name shown for it
vpn-sync person <server> list | set | limit | expire | pause | resume …
vpn-sync cap <server> <device> --down 20 --up 5 | --clear    Mbit/s
vpn-sync hours <server> <device> "1-5 07:00-22:00" | always  when it has internet
vpn-sync rekey <server> <device>           new keys on every VPN, settings kept
vpn-sync networks <server>                 what worked on each network, 7 days
vpn-sync split <server> <device>           profiles with Chinese addresses direct
vpn-sync update <server> status | check | apply xray|sing-box|all | tools
vpn-sync reality <server> status | site HOST | xhttp on [port] | off
vpn-sync ssh-port <server> status | on [port] | off
vpn-sync sub <server> invite <device> [--hours N] | uninvite <device> | invites
vpn-sync ports [server...]                 ports, and each device's port
vpn-sync ports set <server> openvpn <port> [tcp|udp] | wireguard <port> | reality <port>
vpn-sync ports fallback <server> on | off  OpenVPN's second port
vpn-sync speed <server>                    latency, download, upload
vpn-sync report <server> [device]          the last 24 hours: connects, drops and why, faults
vpn-sync backup <server> <file>            an encrypted backup: keys, devices, limits
vpn-sync backup --show <file>              when it was made, and what's in it
vpn-sync restore <server> <file> [--replace]    set up a server from it
vpn-sync addon <server> catalog | install <id> | uninstall <id>
vpn-sync addon <server> hop hysteria2 on [from-to] | off
vpn-sync sub <server> on --accept-tos | off | link <device>
vpn-sync service <server> <openvpn|wireguard|reality|all> <start|stop|restart|status>
vpn-sync server add | edit | install | list | remove | rename
vpn-sync server install <server> --reality also install VLESS + Reality
vpn-sync aws state | stop | start | allowance | static-ip | snapshot <server>
vpn-sync reboot <server>
vpn-sync doctor [server...]                this Mac's setup and each server, checked
vpn-sync completion zsh                    completion for zsh
vpn-sync version
```

`vpn-sync help` lists everything. `install-mac.sh` puts it in `~/.local/bin`; add that to your `PATH`.

- **`vpn-sync doctor`** is where to start when something doesn't work. It checks this Mac (the command, the app,
  the AWS key) and each server: its SSH key and pinned host key, whether it answers, the version of its tools,
  services that have stopped, a full disk, a clock that's off, little memory without swap, and updates that wait.
  A line marked `!!` is something to fix, and ends with the command that does it; `--` is advice. It changes
  nothing.
- **Completion:** with `source <(vpn-sync completion zsh)` in `~/.zshrc`, after `compinit`, a tab completes
  commands, your servers, and a server's devices (those of its last sync).

## How it works

| Where | What |
|---|---|
| `vpn-sync` | The Mac command. Finds each server and connects over SSH with a pinned host key, sharing one connection so most actions take about a second |
| `app/` | The Mac app (SwiftUI). Runs `vpn-sync`; logs commands to `~/.config/vpn-sync/history.log` |
| `ios/` | The iPhone app (SwiftUI), with its own SSH client on swift-nio-ssh |
| `shared/` | Code both apps share: live data, probes, Lightsail, the encrypted export |
| `server/install.sh` | Installs the tools, and the VPNs that are missing |
| `server/bin/` | Small tools on the server: status, usage, devices, profiles, ports, add-ons |
| `server/addons/` | One script per add-on |

The VPN installs stay as their scripts left them; VPN Sync adds its tools beside them. Removed
profile files are kept on the server in `/root/vpn-sync-backups/`.

## Privacy and security

- **Your servers only:** SSH with pinned host keys. VPN Sync has no account, no server of its own and
  no telemetry.
- **What else it contacts:** Lightsail, if you add a key. Servers ask a public service for their own
  IP (checkip.amazonaws.com, then ipify.org or no-ip.com), and download software you install from its makers
  and GitHub. Subscriptions use Let's Encrypt. The Mac refreshes the country table from GitHub about once a month.
- **Country flags** come from that offline table; no device address is looked up online.
- **Keys:** on the Mac in `~/.config/vpn-sync/`, readable by you; the Lightsail key is in the Keychain.
  On the iPhone in its Keychain, on that device only; Face ID locks the app, not the Keychain items.
- **iPhone export:** encrypted (AES-GCM) with a passphrase shown once.
- **Backups** are encrypted on the Mac (AES-256, with HMAC-SHA256 and PBKDF2) and hold every key of the server.
- **Labels and people's names** stay on your servers and in your apps.
- **A setup link** holds a device's VPN keys: whoever opens it first gets them. The server keeps only a hash of
  the link, and the page loads nothing from anywhere else.
- **Updates** of Xray and sing-box come from their GitHub releases. A server asks for the newest versions once a day.
- **Blocking alerts** use a WireGuard peer made only for them on each server. It isn't a device and
  carries no traffic.
- **The 24-hour report** keeps 7 days on the server, readable by root. Of a device's address it keeps
  only the network (203.0.113.0); the full one only while an OpenVPN connection is open, and for 15 minutes
  after. Removing a device removes its record.
- **Alerts from the server** go through the service you choose, which can read them: they name the
  server and the device, never where it connects from. The address is kept on the server, readable by
  root, and not on the Mac.
- **Subscription addresses** hold a device's VPN secrets. Treat them like passwords;
  **New Address…**, or `vpn-sync sub <server> rotate <device>`, replaces one.

## Limits worth knowing

- **Usage and limits** count OpenVPN, WireGuard, Reality and AmneziaWG data. Hysteria2, Shadowsocks, TUIC and a VPN
  from your own script aren't counted; the limit's window names those on the server. When Xray restarts (a device
  added or removed, a pause), up to a minute on Reality isn't counted. A pause (by hand, at a limit or after a last
  day) also takes the device out of Reality and the add-on VPNs, which restarts them for a moment. A
  VPN from your own script isn't covered; remove the device to cut that off.
- **Speed caps** cover WireGuard and OpenVPN only. **AmneziaWG** isn't capped or filtered by AdGuard Home;
  a pause does stop it.
- **Removing a device** revokes its OpenVPN certificate, which can't be undone, and ends its
  subscription address at once. If it's connected over OpenVPN, that restarts for a few seconds so it's
  cut off now; the others reconnect by themselves.
- **What was there stays:** an Xray or AdGuard Home that VPN Sync didn't set up, and profiles of other
  servers in the same folder, are left alone.
- **Subscriptions** need TCP 80. With AdGuard Home on it, remove that, turn subscriptions on and install
  it again (its panel is then on port 3001).
- **OpenVPN speeds** update once a minute, with its status file. Connects show within seconds.
- **A WireGuard device** counts as connected while its last handshake is under 3 minutes old.
- **Phones and TVs** can't be updated remotely: after an IP change they need their profile again.
- **macOS** asks once for access to the Desktop folder and for notifications.

### IKEv2 (IPsec)

It was supported until November 2026. A server that still runs it keeps it, but VPN Sync no longer
manages it: removing a device there doesn't revoke its IKEv2 certificate. VPN Sync warns you and
names the command.
