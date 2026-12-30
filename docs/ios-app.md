# VPN Sync for iPhone and iPad — design

A manager for the same servers the Mac app manages. It talks to each server over SSH itself
(no Mac needed once it's set up) and runs the same server tools the Mac CLI runs. Connecting
the phone to a VPN stays in the WireGuard, OpenVPN and Shadowrocket-style apps. A WireGuard connection by the app
itself is prepared behind the `VPNSYNC_TUNNEL` compile condition (the second target, `VPNSyncPhoneTunnel`): compiled
only, never run, and in no build that is handed out ([what it needs](apple-release.md#the-day-you-have-the-account-the-vpn-on-this-mac-and-iphone)).

## Scope

- **Servers:** every imported server with its services (OpenVPN, WireGuard, Reality), how many
  devices are online, a 15-minute speed sparkline and limit attention (paused / near a limit).
- **Server:** Devices · Traffic · Activity, like the Mac.
  - Above the tabs: the server's ports (OpenVPN, WireGuard, Reality, SSH) and the Check Profiles
    card: whether the profiles use the server's current IP (Update Profiles runs
    `vpn-endpoint-sync`), and the devices added, removed or given new profiles since the last
    check (from `vpn-export-profiles --hashes`; the fingerprints are kept on the phone). When the server has
    IPv6 on, the card also says so (`vpn-endpoint-sync --dry-run` prints `IPV6=`). Turning IPv6 on or off is done
    on the Mac or with `vpn-sync ipv6`.
  - Each port has a dot: green when that VPN answers a real handshake from the phone's Wi-Fi or
    cellular (not through a VPN), orange when it doesn't while the server's other ports do
    (probably blocked on this network), grey when the VPN isn't running. The keys the
    handshakes need come from `vpn-probe-info` and stay in memory.
  - With the key or token of Lightsail, Hetzner, Vultr, Tencent Cloud or Alibaba Cloud: this month's data against the
    plan's allowance. On all but Lightsail only data out counts, and the bar shows only that. DigitalOcean's
    API has no allowance for one droplet, so a server on it has no such card. And a speed test
    (latency, 10 MB down and 5 MB up over the SSH connection).
  - A device's VLESS + Reality link (from `vpn-reality`) and its add-on links (Hysteria2,
    Shadowsocks 2022, TUIC: `vpn-export-profiles` puts them in Links/<add-on>/) show as QR
    codes and can be copied.
  - Server care card (`Views/ServerCareViews.swift`, `Model/ServerCare.swift`), over the app's own SSH; older tools say
    so (`toolsTooOld`). Privacy: `vpn-privacy`, read by `ServerPrivacy` in shared/ (Views/PrivacyViews.swift). Security audit: `vpn-audit`, read by `SecurityAudit`/`AuditFinding` in shared/, **Apply Safe Hardening**
    is `vpn-audit --harden` behind a confirmation. Server alerts: `vpn-notify status|set|test|off|heartbeat`; the settings are
    JSON on stdin (`AlertsSetup`), never in a command line, never kept or shown again. Dynamic DNS: `vpn-ddns status|set|off`,
    the token on stdin (DuckDNS and Cloudflare; your own name, `set own`, has none). Backup: `vpn-backup create`
    sealed on the phone (`BackupSeal`, CommonCrypto + Compression, no new dependency) in the file `vpn-sync backup` makes (format in `shared/BackupFile.swift`; opened again before it is
    handed to the share sheet; the temporary file is deleted when the sheet closes); restoring stays on the computer.
  - Overage guard: a switch in the data allowance card. The phone has no pins, so turning it on asks which devices to
    keep (`--keep`); after each allowance reading `vpn-usage guard used BYTES YYYY-MM` is passed on while it is on.
  - Add-on VPNs join the services row (it scrolls); Server health shows CPU, memory and disk
    with the add-on services underneath. Add-ons are installed from the Mac or the CLI.
  - Devices: who's online (live, from `vpn-status --watch`), how and from where (address and
    port), speed, usage today / this month, the limit meter, Paused badge.
  - Device sheet: its connection on each VPN (the server port, its own address and port, its VPN
    address), Pause/Resume Internet, Set/Edit/Remove Usage Limit, its last day, profiles (WireGuard QR
    full screen; share or save the `.conf`, `.ovpn` and links),
    its subscription address (`vpn-sub`; turned on from the Mac) and one-time setup link, **Connect Automatically…** (`vpn-sub invite --auto`; Views/AutoConnectViews.swift), its own page (open, copy, share), its label,
    person, speed cap and internet hours, Replace Keys (`vpn-rekey`), Remove Device (confirm).
  - Traffic: speed chart (download above, upload below), today's VPN data, server traffic per
    day (vnstat), data per device this month (server-side counts).
  - Activity: connects/disconnects and limit events while the app is open, and the 24-hour report
    the server keeps (`vpn-report`).
  - Trends (on Traffic, and on a device's page for that device): this month against the last one, a calendar of days,
    a usual week, each month.
  - Message… (the server's **…** menu, with subscriptions on): a text and a contact on every device's page.
  - **Am I Protected?** (the shield above the servers; Views/ProtectionViews.swift, shared/Protection.swift and
    shared/ProtectionCheck.swift): this iPhone's address, DNS and IPv6, and what to do about a leak.
  - Guest Pass (the server's **…** menu: a device with a last day, an optional data cap and a one-time setup link;
    the WireGuard QR code without subscriptions) and Lost Device — Revoke & Re-issue… (the device's menu).
  - The servers list also shows the total speed, how long each server takes to answer and a "Best right now"
    line. Settings → Display has speeds in MB/s or Mbit/s; reports cover 24 hours, 3 days or 7 days; Update All…
    updates the server's programs; the iPhone also turns to landscape; Share CSV saves each device's data.
  - Upkeep (`vpn-update`), People, Networks (`vpn-report networks`) and the second SSH port
    (`vpn-ssh-port`).
  - **Reach Home** (`vpn-home`; Views/HomeViews.swift) and **Stronger Disguise** for AmneziaWG (`vpn-addon strong`;
    Views/DisguiseViews.swift), both in the server care card, and **Find a Better Site…** for Reality's cover site
    (Views/CoverSiteViews.swift).
  - **Choose Sites** (`vpn-sub sites`; Views/SitesViews.swift) and **Two Servers in a Row** (`vpn-relay`;
    Views/TwoServersViews.swift), on a device's page.
  - **Send to TV…** with a device's profiles, and **Send Servers to TV…** in Settings (Views/SendToTVViews.swift,
    Model/TvSender.swift; the TV app is in [tv-app.md](tv-app.md)).
  - Toolbar: Add Device; services menu (start/stop/restart each VPN, reboot, with confirmation;
    Stop/Start Server on Lightsail when the export included the Lightsail key, and on Hetzner,
    DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud or Huawei Cloud when it included that provider's token or key; see "Servers at a cloud provider"
    below).
- **Settings:** import servers, Face ID lock (on by default), warning level, language, remove a server,
  remove the Lightsail key or a provider's token.

Not in the app: background notifications (iOS gives no background time for a live SSH stream),
setting up new servers (`server install`), adding servers by hand, exporting them, and what is only on the Mac: creating
and deleting cloud servers, snapshots, static IPs, stopping idle servers, add-ons and port hopping, changing ports, the
IPv6 switch, turning subscriptions on, restoring and scheduling backups, removing old guest passes by itself, servers that
watch each other, renaming and uninstalling a server. With the
Lightsail key the phone finds a stopped-and-started server's new IP itself; without it, a check
or a Mac sync updates it. (On Hetzner, DigitalOcean and Vultr the address stays across a stop and
start, so there is nothing to find.)

## Servers at a cloud provider

The export knows where each server runs (Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud,
Alibaba Cloud or Huawei Cloud). With the Lightsail key, or the API token of the provider (the Mac's
"Include the Hetzner token" and so on; for Tencent Cloud, Alibaba Cloud and Huawei Cloud it is their
access key, "Include the Tencent Cloud key"), the phone does for the server by itself:

- the server's state (a "stopped" banner and the state in the list), and Stop/Start Server, which
  waits until it runs again;
- on Lightsail, Hetzner, Vultr, Tencent Cloud and Alibaba Cloud, this month's data allowance. On
  all but Lightsail only data out counts. DigitalOcean and Huawei Cloud have none to read;
- the firewall: stopping closes the VPN ports and starting opens them again (SSH stays open); the
  second SSH port is opened and closed there too; and the 24-hour report says when the firewall
  keeps a VPN port out.

The phone takes the same care as the command. It only takes away a rule VPN Sync added (on
Lightsail: a rule for exactly that port). What it takes away it remembers, with the firewall, and
opens again on start, in the same firewall if that is still there and still guards only this
server. A firewall that guards other servers too is never changed from the phone: it says so,
names the firewall and the other servers, and tells you that the Mac asks first. A server with no
firewall at its provider gets none. DigitalOcean's rules don't say who added them, so the phone
never closes them; on stop it says the DigitalOcean firewall is left as it is (it still opens a
missing VPN port on start, in a firewall that guards only this server).

A token is kept in the Keychain like the Lightsail key (this device only, when unlocked), is never
shown or logged, and is only sent to its provider. Settings has "Remove Hetzner Token…" and so
on for each token on the phone. Importing a file without tokens leaves the saved ones alone; removing
the last server removes them. The demo servers never read a token.

## Connection

- **SSH:** Apple's swift-nio-ssh + swift-nio + swift-crypto only (no third-party SSH code: the
  keys are root-capable). Ed25519 user keys (OpenSSH format, no passphrase) and Ed25519 host keys;
  anything else is reported as unsupported.
- **Host keys are pinned:** the import carries each server's pinned key from
  `~/.config/vpn-sync/known_hosts`; a different key refuses the connection.
- **Order:** through the jump server first when the server has one (a direct-tcpip channel to the
  private IP, with a second SSH session inside it), then the last known IP, then the configured
  host. The addresses and SSH ports are tried side by side, 2.5 seconds apart, and the first that logs in is used;
  port 8447 is tried too when no second SSH port is known, and kept when it works. When the provider says the
  server's address changed, the app connects again at once. One connection per server is shared by the live
  stream and every command.
- **A second SSH port,** when the server has one: tried when the normal port times out, is refused or goes
  silent, with the same pinned key. The one that worked last on this network is tried first. The live view notices
  a silent connection in about 15 seconds.
- **Shortcuts** (App Intents): Who's Online, Best VPN Server, Create Guest Pass, Start or Stop Server (cloud
  servers), Pause Device, Resume Device and Open Server. Pausing, stopping a server and making a guest pass ask
  first. Each opens its own connection and closes it. No widgets: they need App Groups, which a free Apple ID doesn't have.
- **Commands:** the same server tools the Mac CLI runs, with `sudo -n` when the user isn't root, among them:
  `vpn-status --watch 3` (one stream per server while the app is open), `vpn-usage report |
  limit | expire | person | label | cap | hours | pause | resume`, `vpn-report`,
  `vpn-probe-info iphone`, `vpn-service`, `vpn-add-client`, `vpn-remove-client`,
  `vpn-endpoint-sync [--dry-run]`, `vpn-export-profiles --device NAME` (one device's files as an
  uncompressed tar) and `vpn-export-profiles --hashes`.

## Getting servers onto the phone

The Mac app's Settings has an **Other Devices** tab: **Export to Other Devices…** writes
`VPN Sync servers.vpnsync` and offers AirDrop, or a copy to an Android phone on the cable. The file is JSON (servers: name, host, user,
port, jump, private IP, last IP, pinned host key, the OpenSSH private key) encrypted with
AES-GCM; the key comes from a passphrase the Mac generates and shows (PBKDF2-SHA256, 600k
rounds, random salt). On the phone, opening the file (AirDrop, Files) asks for the passphrase;
keys go to the Keychain (this device only, when unlocked), the rest to app storage. A newer
import replaces servers with the same name.

## Code layout

- `shared/` — Foundation-only code compiled into both apps: live types (OpenVPN/WireGuard
  connections, rates, services, events, traffic points), the usage/limit model and its
  parsing, byte/speed formatting.
- `ios/` — `VPNSyncPhone.xcodeproj` (synchronized folder, Swift packages above) and the app:
  `SSH/` (client, key parsing, jump, exec streams), `Model/` (store, watcher per server,
  import), `Views/`.
- Mac: `app/build.sh` also compiles `shared/`; the export lives in the Mac app.

## Look

Native iOS: NavigationStack on the iPhone, a NavigationSplitView on the iPad, SF Symbols, Swift Charts, light and dark.
The look is the Mac app's (`Views/Style.swift`): a dusk backdrop from indigo to violet (a pale version on Light), flat
cards with a hairline edge, pills, the purple accent in place of the system's, purple capsules for main buttons, and
each device's avatar in the colour the Mac gives it. The bars and their buttons stay the system's (Liquid Glass on
iOS 26).

## iPad

The same app (device family iPhone and iPad, all four orientations on the iPad, the iPhone
upright and on its side). `ServersView` picks by device: the iPhone keeps its NavigationStack (`ServersStack`), the
iPad gets `ServersSplit`: the server cards in the sidebar, the server's page in the detail column
(its own NavigationStack), and a "No server chosen" empty state until one is picked. The chosen
server is kept (`chosenServer` in UserDefaults) and shown at the next launch; a server that was
removed or renamed by an import falls back to the empty state. In a narrow window (Slide Over, a
narrow Split View) the split view shows one column at a time, like the iPhone: the list first,
then the server. The server's page is at most 820 points wide and centred, so a large window
doesn't stretch its cards. Sheets stay sheets: on the iPad the system shows them as panels in the
middle of the screen. The Settings button answers ⌘, and the cards react to the pointer.

The Face ID / Touch ID lock, the Keychain and the settings import are the iPhone's code, unchanged:
the lock has its own window over the app's scene, the Keychain items are per device, and the
`.vpnsync` file opens through the same document type (Files, AirDrop, Mail).

## Installing

Free Apple ID from Xcode: the app has to be reinstalled every 7 days. Bundle ID
`local.vpnsync.phone` (no paid capabilities: no push, no App Groups, no Network Extension).
That is the `VPNSyncPhone` scheme; `VPNSyncPhoneTunnel` needs Network Extensions and Keychain Sharing, so a paid account.
