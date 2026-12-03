# Release notes

## 1.3.0 (3 December 2026)

A swap file for small servers, a check of the whole setup, and a command line that completes itself.

**Server**
- **Swap file**, a new add-on: 1 GB of disk that stands in for memory, so a server with 512 MB or 1 GB gets through
  its own updates. Without it, an update that needs more memory than there is can leave the server not answering.
  It's only added where there is no swap yet, and removing it takes away what it added.

**Both**
- Upkeep says when a server has little memory and no swap. On the Mac, the button next to it opens the add-ons.

**Command line**
- `vpn-sync doctor` checks this Mac's setup and every server: its key, whether it answers, the version of its
  tools, services that have stopped, a full disk, a clock that's off, little memory. Each problem comes with the
  command that puts it right. Nothing is changed.
- `vpn-sync completion zsh` completes commands, servers and devices after a tab. In `~/.zshrc`, after `compinit`:
  `source <(vpn-sync completion zsh)`
- `vpn-sync version`, and `vpn-sync help` next to `--help`, with the help in clearer groups.
- `vpn-sync update <server>` mentions little memory without swap too.

**Mac**
- The app builds with older Xcode 26 again. With tools that are too old, the build says so before it starts.
- The install says when `~/.local/bin` isn't in your `PATH`.

After updating the apps, update each server's tools (Traffic tab → Upkeep, or `vpn-sync update <server> tools`).

## 1.2.3 (2 December 2026)

Fixes from a review and a walk-through of both apps.

**Mac**
- The menu bar panel no longer cuts a device's address in half: when "WireGuard from…" doesn't fit, it shows the
  flag and the whole address, and pointing at it shows the rest.
- Remove mode's buttons are never cut off. Hidden password fields show where to type.
- An add-on can't be installed on a port another VPN already uses: it says which one.
- **Start All** and **Start Server** are greyed out while everything already runs.
- A name that differs only in capital letters (IPAD and ipad, Alex and alex) is the same device or person.
- A device name can't start with -, and a server can't be named after a vpn-sync command; both say why.
- A report that fails to refresh keeps the last one. A backup made this minute counts as made.
- VoiceOver reads the names of icon buttons and checkboxes.

**iPhone**
- Server cards show add-on VPNs such as Hysteria2, and as many online names as fit, then "and 2 more".
- Adding a device lists the VPNs the server really has.
- The same rules for capital letters in names as on the Mac.

**Both**
- "OpenVPN and Reality work", not "works", when a network blocks one VPN and several others work.

**Server**
- A subscription renewal no longer holds up other tools while it waits for its certificate.

After updating the apps, update each server's tools (Traffic tab → Upkeep, or `vpn-sync update <server> tools`).

## 1.2.2 (1 December 2026)

- Mac: a Lightsail server that runs at the same address but doesn't answer is called that, with **Restart Server…**,
  instead of "Its IP has probably changed".
- Server: the 24-hour report doesn't start Xray's own program every minute while nobody uses Reality.

After updating the apps, update each server's tools (Traffic tab → Upkeep, or `vpn-sync update <server> tools`).

## 1.2.1 (1 December 2026)

**Mac**
- Windows have a deeper background, so text is easier to read. No scroll bars; a list that goes on fades at its edge.
- Devices: Pinned, Online and Offline apart, shorter rows, speeds in line. What kind of device it is shows when you
  point at it. Batch Add, Batch Remove, People and Open Folder are in the **…** menu.
- Light mode: buttons that were white on white can be read.
- Times in the 24-hour report no longer break in the middle.
- When one of a VPN's ports is blocked and another works, the message names the one that works.
- It installs to /Applications, and the copy in your own Applications folder is removed.

**iPhone**
- Devices: Online and Offline apart, speeds in line, no scroll bars on the servers and their pages.
- The same report times and blocked-port text as on the Mac.

The command and the server tools are the same as in 1.2.0, so there is nothing to update on the servers.

## 1.2.0 (1 December 2026)

**Limits that hold**
- Data on Reality and AmneziaWG counts: in usage, towards limits, and for people. Hysteria2, Shadowsocks 2022 and
  TUIC still don't, and the apps and the command say so.
- The 24-hour report and Networks have Reality and AmneziaWG too.

**Blocked networks**
- Reality: another port, and another site to look like, without new IDs for the devices.
- XHTTP: a second Reality link for every device, for networks that cut the first.
- Hysteria2: port hopping.

**Upkeep**
- The apps and the command say when a server's tools are older than they are, and update them.
- Alerts from the server: subscriptions that stopped, and a certificate that isn't renewed.
- Tests run on GitHub for each change.

After updating the apps, update each server's tools (Traffic tab → Upkeep, or `vpn-sync update <server> tools`). Reality
restarts once then, so that it counts. It uses a little more CPU than before: data that the kernel moved by itself
could only be counted when a connection ended.

## 1.1.1 (30 November 2026)

- Mac: opening the menu bar panel no longer crashes the app.

The iPhone app, the command and the server tools are the same as in 1.1.0.

## 1.1.0 (30 November 2026)

**Devices and people**
- People: a person's devices share a limit and a last day, and pause together.
- Labels, a speed cap and internet hours for a device.
- Last day: a device is paused after it, and nothing is revoked.
- Replace Keys, for a lost phone: settings stay, the old profile stops at once.

**Getting profiles to people**
- A one-time setup link: a page with the profiles, QR codes and what to install, in English or Chinese.
- Subscription addresses in both apps.
- Profiles that send most Chinese addresses past the VPN.

**Blocked networks**
- What worked on each network in the last 7 days, and which VPN connects there and then goes silent.
- AmneziaWG, as an add-on (Ubuntu 22.04 or newer).
- A second SSH port, for networks that cut SSH. Off until you turn it on.

**Upkeep**
- Updates of Xray and sing-box, undone when a VPN doesn't come up. Pending security updates and restarts.
- Encrypted backups, on a schedule from the Mac, and moving to another server.
- Alerts the server sends by itself, through ntfy, Telegram or a webhook.

**iPhone**
- Shortcuts and Siri: who's online, pause and resume a device, open a server.
- A connection that goes silent is noticed in about 15 seconds.

**Fixes**: a long list from two audits of the apps, the command and the server tools, with tests for each part.

After updating the apps, open **Set Up…** for each server to update its tools.

## 1.0 (November 2026)

The first version.
