English | [简体中文](guide.zh-CN.md)

# VPN Sync guide

[See](#see) · [Control](#control) · [Profiles](#profiles-and-ip-changes) ·
[Blocked networks](#blocked-networks) · [Add-ons](#add-ons) · [Lightsail](#aws-lightsail) ·
[iPhone](#iphone) · [Settings](#settings) · [Command line](#command-line) ·
[How it works](#how-it-works) · [Privacy](#privacy-and-security) · [Limits](#limits-worth-knowing)

## See

- **All servers:** switch between them, or see all of them in the menu bar. A server behind a
  firewall is reached through another one over a private network.
- **Live view:** who's connected, on which VPN, from which country and port, since when and how
  fast, with a log and a notification for each connect and disconnect.
- **Traffic:** speed over time, data per device and protocol, and the server's traffic per day.
- **Server health:** CPU, memory, disk and load. An alert when memory or disk passes 90%.
- **Speed test:** latency, download and upload over your network, and through the VPN you're on.
- **24-hour report** (Activity → **24-Hour Report…**, or **Last 24 Hours…** in a device's menu): when
  each device was connected, how often it dropped and why, refused certificates, VPN and server
  faults, and VPN ports that didn't answer from your Mac's network. Each device gets a verdict:
  good, unstable, problem, paused or not connected.
  - The server records it every minute, also while the apps are closed, and keeps 7 days.
  - A device stuck reconnecting is named as a problem, with whether others near it stayed connected.
  - A dropped OpenVPN connection often says why. WireGuard never does: a device counts as gone 3
    minutes after its last handshake. Reality and add-ons only show whether they were running.
  - A device that a network blocks never reaches the server, so the server can't see that. "Probably
    blocked" comes from the Mac's or iPhone's own checks, on the network it was on.

## Control

- **Devices:** add or remove one or many, on every VPN at once. Names are checked first.
- **Usage limits:** a daily or monthly limit per device that alerts at 80% and 100%, or also pauses
  it. Pause by hand too: the device stays connected, and nothing is revoked.
- **Last day:** the last day a device has internet, for a guest or a trial. After it the device is
  paused on every VPN until you change the day; nothing is revoked, and its profiles stay the same.
- **Services:** start, stop or restart each VPN, or reboot the server. Each asks first.
- **Ports:** move OpenVPN or WireGuard to another port. The server, its firewall, every profile and
  the Lightsail firewall change together.
- **A second OpenVPN port:** for example UDP 1194 next to TCP 443. New profiles list both, so a
  client can try the second when the first doesn't answer. Older profiles keep working.

- **Alerts from the server** (Settings → Alerts): each server can message you by itself through ntfy,
  Telegram or a webhook, also while your Mac and iPhone are off: a VPN that failed or works again, a
  restart, a new IP, memory or disk over 90%, and devices that reached a limit or their last day. Off
  until you set it up.

## Profiles and IP changes

- **Files:** `.ovpn` and WireGuard `.conf` with a QR code. Reality and add-on VPNs give a link and a
  QR code. They land in `~/Desktop/<server>-<ip>/`.
- **Check** compares the server's profiles with your copies and lists what a sync would change.
- **A new IP:** the server rewrites its own profiles at boot and every 15 minutes. The Mac pulls
  fresh copies and fixes OpenVPN Connect. With a Lightsail key, it finds the new IP by itself.
- **One address per device (early):** `vpn-sync sub` serves a device's Reality and add-on servers
  over HTTPS, for apps that take a subscription. Apps that read Clash profiles also get rules that
  send Chinese sites direct. Command line only for now; it opens TCP 80 and 8446.

## Blocked networks

- **Blocking alerts:** every few minutes, and when your network changes, the Mac sends a real
  handshake to each VPN port over Wi-Fi or Ethernet, not through the VPN. If a port is silent while
  others on that server answer, it tells you which is probably blocked and which works. The iPhone
  checks when you open a server. Hysteria2 and TUIC can't be checked this way.
- **VLESS + Reality:** looks like a visit to an ordinary HTTPS site, which makes it hard to block. Xray is
  downloaded from its release and checked against its checksum. Use it with V2Box, Streisand,
  FoXray or Shadowrocket.

## Add-ons

The **+** next to the services installs more on a server:

| VPNs | Services |
|---|---|
| Hysteria2 | AdGuard Home, as the VPNs' ad-blocking DNS |
| Shadowsocks 2022 | fail2ban for SSH |
| TUIC v5 | Automatic security updates |
| | TCP BBR |
| | Netdata |

- The VPNs run on sing-box. Each device gets a link and a QR code. Hysteria2 and TUIC links skip the
  certificate check.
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
- **Several servers in one address** is for the terminal, as it gives the holder those servers too:
  `vpn-sync sub <server> push <device> <other server>`.

## Backup and migration

From the terminal:

```
vpn-sync backup tokyo ~/tokyo.vpnbackup
vpn-sync restore osaka ~/tokyo.vpnbackup
```

- **In it:** OpenVPN's certificates, WireGuard's peers, the devices' profiles, Reality, Hysteria2,
  Shadowsocks 2022 and TUIC with their users, and the limits, last days, pauses and usage. Security
  updates, fail2ban and BBR are installed again.
- **Not in it:** subscription addresses (they have the server's IP in them), server alerts, AdGuard Home,
  Netdata, your own scripts and the 24-hour report. It says what you had, so you can set it up again.
- **The passphrase** isn't kept anywhere. Without it, the file can't be opened. A changed file or a wrong
  passphrase is refused before anything is decrypted.
- **Restore** needs a server you've added to VPN Sync. It installs the same VPNs on the same ports, puts the
  keys and devices in, and writes the new IP into every profile. If a VPN doesn't start, the server is put
  back as it was.
- **Devices just reconnect** if the new server gets the old static IP (as on Lightsail or EC2), or their
  profiles have a host name that you point at it (within a week). Otherwise they need their new profiles.
  If the IP is set on the server's own network interface, move it before you restore.
- **A server that has VPNs** is left alone unless you add `--replace`. Its devices then are those in the
  backup: ones added since stop working, and ones removed since work again. Reality and add-ons that
  aren't in the backup keep the users they have. What was there is kept in
  `/root/vpn-sync-backups/before-restore-….tar.gz` (not encrypted, readable by root; `vpn-backup restore` on the server takes it).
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
vpn-sync ports [server...]                 ports, and each device's port
vpn-sync ports set <server> openvpn <port> [tcp|udp] | wireguard <port>
vpn-sync ports fallback <server> on | off  OpenVPN's second port
vpn-sync speed <server>                    latency, download, upload
vpn-sync report <server> [device]          the last 24 hours: connects, drops and why, faults
vpn-sync backup <server> <file>            an encrypted backup: keys, devices, limits
vpn-sync backup --show <file>              when it was made, and what's in it
vpn-sync restore <server> <file> [--replace]    set up a server from it
vpn-sync addon <server> catalog | install <id> | uninstall <id>
vpn-sync sub <server> on --accept-tos | off | link <device>
vpn-sync service <server> <openvpn|wireguard|reality|all> <start|stop|restart|status>
vpn-sync server add | edit | install | list | remove | rename
vpn-sync server install <server> --reality also install VLESS + Reality
vpn-sync aws state | stop | start | allowance | static-ip | snapshot <server>
vpn-sync reboot <server>
```

`vpn-sync --help` lists everything. `install-mac.sh` puts it in `~/.local/bin`; add that to your `PATH`.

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

- **Usage and limits** count OpenVPN and WireGuard data. A pause (by hand, at a limit or after a last
  day) also takes the device out of Reality and the add-on VPNs, which restarts them for a moment. A
  VPN from your own script isn't covered; remove the device to cut that off.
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
