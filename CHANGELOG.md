# Release notes

## 1.5.0 (5 December 2026)

Security updates, installed when you say so.

**Mac, iPhone, menus and command line**
- **Install Now…** next to a server's pending security updates (Traffic tab → Upkeep on the Mac, **Install…** on
  the server's page on the iPhone, **Updates → Install the security updates now** in `vpn-sync tui`,
  `vpn-sync update <server> security`): the server fetches its package lists and installs the security updates
  that wait, right away. Until now they waited for the Security updates add-on's daily run, or for nothing at all
  where that add-on isn't there. Nothing else is upgraded and the server isn't rebooted: when an update wants a
  restart, Upkeep says so afterwards, as before. A service that gets an update may restart, so devices can drop
  for a few seconds. It says how many were installed and how many still wait.

**Server**
- `vpn-update security` does the work, on Debian and Ubuntu (apt) and on AlmaLinux, Rocky and Fedora (dnf). A
  question about a changed settings file is answered with the file that's there. While the system is installing
  packages itself it says so and changes nothing, and a lost connection doesn't stop an install half way.

After updating the apps, update each server's tools (Traffic tab → Upkeep, or `vpn-sync update <server> tools`):
the button needs them.

## 1.4.0 (3 December 2026)

Menus in the terminal, and the Mac app, the menus and the command line brought level: what one can do, the
others can.

**Command line**
- **`vpn-sync tui`**: every command from menus, for when you don't remember how it's typed. Pick a server, then
  a device or a subject; it asks for what the command needs and shows the command it ran, so the menus also
  teach the commands. Arrows or `j` `k`, Return, Esc to go back, `/` to find an entry, `q` to quit.
- **`vpn-sync live <server>`**: who's connected, on which VPN, from where, and how fast right now, as a table
  that updates, with the server's health above it and a small chart of each device's last speeds. `--once`
  prints it and stops. It and `vpn-sync events` work out who is connected as the apps do: OpenVPN from its
  log, which is instant, and WireGuard from its handshakes. One stream of snapshots in `tests/parity` is asked
  of the apps' code and of the commands, and both must say the same. So are a list of speeds (the command
  writes them as the app does: `467 KB/s`, `1.6 MB/s`), a list of device names (what a device is, worked out
  from its OpenVPN app and its name, is shown by `vpn-sync usage` and the menus as the app shows it;
  `vpn-sync prefs kind <server> <device>` says it), and the rules for when a backup is due and which older
  ones go. Every entry of the menus and every command line in the Mac app's code is also run
  against the command in the tests, which must take each one. That found three menu entries that ended in a
  usage message when every answer was left empty: `vpn-sync cap <server> <device>`, `vpn-sync person <server>
  limit <person>` and `vpn-sync backups set` with nothing after them now show what is set. The app's
  own buttons, menus and sheets are pressed by a test as well (`tests/test_app_buttons.py`, on the demo
  servers, in a scratch copy that is never installed; a job of its own in the workflow):
  `tests/app-buttons.txt` lists what each one must hand to `vpn-sync`, keep, copy or open, the menus must
  have an entry that runs the same, and the command must take it. What would leave the app (the clipboard,
  Finder, another app, a file panel, the question about notifications) goes through one place that the test
  reads instead, so those buttons are pressed too and nothing leaves. The backups plan, what `vpn-sync aws
  policy` prints and the file `vpn-sync iphone` makes are compared with the real command's. What the app's
  window shows of each command it ran is compared, to the letter, with what that command printed; a test of
  the menus does the same for `vpn-sync tui`.
- **`vpn-sync iphone --airdrop`** opens AirDrop's window for the file, as the app's AirDrop… button does (the
  app's program does it, with no other window), and **`--show`** has the Finder show it.
- **`vpn-sync app`** says whether the Mac app is running; **`vpn-sync app open`** opens it and **`vpn-sync app
  quit`** has it quit, as its own Quit button does. In the menus: The Mac app…
- **`vpn-sync traffic <server>`**: data a day, as bars (`--days N`).
- **`vpn-sync show <server> <device>`**: what a device has in the Desktop folder. `--qr` opens its QR codes,
  `--open` the folder, `--copy` puts a link or a profile on the clipboard, `--import openvpn|wireguard` opens
  the profile in that app on this Mac, as the app's device menu does.
- **`vpn-sync history`**: the commands run from this Mac, by the app or in a terminal, and when.
- **`vpn-sync backups`**: where every server's backups go and the newest of each; `backups now` backs them all
  up into that folder with the passphrase from the Keychain, and removes the oldest past the number to keep.
- **`vpn-sync aws restart <server>`** stops a Lightsail server and starts it again; `aws console` opens its page
  at Lightsail; `aws policy` prints the permissions the key needs.
- **`vpn-sync events <server>`**: a line when a device connects or leaves, a VPN stops or starts, memory or disk
  runs low, or the server can't be reached. `--notify` also posts a notification, for when the app isn't open.
  **`vpn-sync online`** says how many devices are connected in one line, as the app's menu bar does.
- **`vpn-sync reach`**: a real handshake to each VPN port from the network you're on: which answer, and which are
  blocked on the way. `--interval 300 --notify` keeps checking and says what changed.
- **Backups without the app:** `backups set` is the plan (folder, how often, how many to keep, servers to leave
  out), `backups passphrase` puts the passphrase in the Keychain, and `backups auto on` has this Mac make the
  backups that are due every hour, also while the app is closed. The app and the command share one plan, and
  only one of them makes a backup at a time.
- **`vpn-sync iphone`**: the servers in a file for the iPhone app, as Settings → iPhone makes it.
- **`vpn-sync prefs`**: the app's own saved choices, from a terminal: language, appearance, MB/s or Mbit/s,
  devices under their person, pinned devices, and what a device is. Light and dark color the menus too, the whole window in any terminal.
  `vpn-sync live` and `vpn-sync usage` follow
  them: pinned devices come first, and `live` shows speeds in MB/s, as the app does, until you choose Mbit/s
  (`vpn-sync prefs units bits`). So are the rest of the app's choices in Settings → Limits and General:
  `vpn-sync prefs warn off|50|70|80|90` (how full a limit is when the app warns; `vpn-sync usage` then says
  "near its limit"), `prefs notify`, `prefs limit-notify`, `prefs menubar` and `prefs live`, each `on|off`.
- **The menus are in Chinese too**, when the app is (`vpn-sync prefs language zh`). `/` finds an entry by its
  English or its Chinese name.
- **`vpn-sync completion install`** adds completion to `~/.zshrc`, once. Completion for zsh knows all of these.
- `vpn-sync doctor` says when a server has the name of a command (`history`, `show`, `live`…), which the command
  now answers to, and how to rename it.

**Mac**
- A **Tools** menu: **Check Setup…** (what `vpn-sync doctor` finds, a mark on each line), **Sync All Servers**,
  **Check All Servers**, **Command History…**, **Open Menus in Terminal**, **Command Reference…** (what
  `vpn-sync help` says, with a field to find a word) and **Set Up Tab Completion for zsh**.
- **Settings → Backups:** **Also while VPN Sync is closed** has this Mac make the backups that are due every
  hour by itself. Backups made by `vpn-sync backups` show here, and are not made a second time.
- **Stop Server…** and **Make IP Static…** say in their question what Lightsail would be told.
- **Upkeep:** Check for Updates asks for newer versions now, not what the server found up to 6 hours ago.
  With more than one to install, **Update All…** installs them one after the other.
- **Report:** the last 24 hours, 3 days or 7 days.
- **Ports:** **Allow Them in the Lightsail Firewall** opens every port the server listens on, for when the
  firewall and the server disagree. Change Ports… can leave the Lightsail firewall to you, and can change the
  second OpenVPN port on the server only, not in the profiles.
- **Power:** services that add-ons brought (AdGuard Home, fail2ban, Netdata…) can be started, stopped and
  restarted like the VPNs. **Open the Lightsail Console** is there for Lightsail servers.
- **Subscription Address…:** a device that's on several servers can have one address for all of them
  (**Add These Servers to Its Address on…**).
- **Settings → General:** whether a change updates the profiles in OpenVPN Connect on this Mac, whether a
  Lightsail snapshot is taken before installs and port changes, and a field that says where an address is.

**All three**
- [A table in the guide](docs/guide.md#three-ways-in) says where each thing is in the app, in the menus and on
  the command line. Tests keep them level: every command and option in `vpn-sync help` has to be in the menus,
  and has to be run by the Mac app or have a named place there. What the app alone had (notifications, the number
  in the menu bar, port checks, backups on a schedule, the export for the iPhone, language and appearance) the
  terminal has now, and what the terminal alone had (completion, `--dry-run`, the list of commands) the app has.

The server tools didn't change in this version, only their number: updating them (Traffic tab → Upkeep, or
`vpn-sync update <server> tools`) is quick and changes nothing on the server.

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
