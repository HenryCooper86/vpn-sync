# VPN Sync for Android, Windows and Linux — design

One app for Android phones and tablets, Windows and Linux desktops, built from one Kotlin codebase with Compose
Multiplatform. It does what the iPhone app does (see [ios-app.md](ios-app.md)): it talks to each server over SSH
itself and runs the same server tools, so no Mac is needed once a server is set up. On Android,
Linux and Windows it also connects the device it's on, with WireGuard (see [Connecting this phone](#connecting-this-phone) and
[Connecting this computer](#connecting-this-computer)). Everything else stays in the WireGuard, OpenVPN and v2rayNG/Hiddify-style apps, as on the iPhone.

## Scope

The iPhone app's set, screen for screen:

- **Servers:** every saved server, its VPNs, how many devices are online, a 15-minute speed line, limit attention,
  the total speed, how long each server takes to answer, and "Best right now".
- **Server:** the ports with their dots (does each VPN answer from this network), Check Profiles, the data
  allowance (Lightsail, Hetzner, Vultr, Tencent Cloud, Alibaba Cloud), the speed test, then Devices · Traffic · Activity.
  - Devices: who's online (live, `vpn-status --watch`), from where, speed, usage, limit meter, Paused.
  - A device: its connections, Pause/Resume, usage limit, last day, profiles (QR codes; share or save the
    `.conf`, `.ovpn` and links), subscription address, its own page, one-time setup link, Connect Automatically (`vpn-sub invite --auto`), label, person, speed cap, internet
    hours, Replace Keys, Lost Device — Revoke & Re-issue, Remove.
  - Traffic: speed chart, today and this month, Other, link quality, by hour, by day, per device, Trends, Share CSV.
  - Activity: events while the app is open, and the 24-hour (3-day, 7-day) report.
  - **Am I Protected?** (above the servers): this device's address, DNS and IPv6, and what to do about a leak
    (`model/Protection.kt`, `probe/ProtectionCheck.kt`, and a `DeviceNet` for each platform).
  - **Server care** (a card under Upkeep): Privacy & Protection (the four switches of `vpn-privacy`, and as its second tab the security audit: `vpn-audit`, each check ok, warning or problem, and
    **Apply Safe Hardening** behind a question, `vpn-audit --harden`); the server's own alerts (`vpn-notify`: ntfy,
    Telegram or a webhook, their language, a test, off, and a heartbeat); dynamic DNS (`vpn-ddns`: DuckDNS or
    Cloudflare, or your own name, which has no token; or off; a token goes over stdin, the command may take
    minutes, and a lost answer is read back);
    and an encrypted backup (`vpn-backup create`, sealed here with a passphrase typed twice into the file
    `vpn-sync backup` makes and opened again before it's handed out; Android shares or saves it, a computer saves it
    where you pick). In the data allowance card, the **overage guard** (`vpn-usage guard`): a switch, a sheet to tick
    the devices to keep (one the guard keeps stays listed and kept also before the device list is read), and the
    provider's own number passed on after each allowance reading while it's on. Turning it on or saving waits for a
    reading being passed on and is then sent; the number goes with it only from a reading of the last 15 minutes (an
    older one is read again first; if that fails a guard that is on keeps its own count, and one that is off gets the
    old reading when it is of this month, UTC).
    Tokens, the heartbeat address and the passphrase go over stdin or stay on the device, are in no command line, log
    or saved state, and are cleared when the sheet closes. Servers with older tools say so where the feature is.
    Code: `model/SecurityAudit.kt`, `ServerAlerts.kt`, `DynamicDNS.kt`, `BackupFile.kt`, `BackupSeal.kt`,
    `ServerGuard.kt`; `store/ServerCare.kt`; `ui/server/ServerCareCard.kt`, `ServerAlertsSheet.kt`, `BackupSheet.kt`,
    `OverageGuard.kt`.
  - Guest Pass, People, Message… (on every device's page), Networks, Upkeep (updates, security updates, Update All), the second SSH port, services
    (start/stop/restart a VPN, reboot), Start/Stop Server at the cloud provider when its key or token was imported.
  - **Reach Home** (`vpn-home`; `ui/server/HomeSheet.kt`), **Stronger Disguise** for AmneziaWG (`vpn-addon strong`;
    `DisguiseSheet.kt`) and **Find a Better Site…** for Reality's cover site (`CoverSite.kt`), on the server's page.
  - **Choose Sites** (`vpn-sub sites`; `ui/devices/SitesSheet.kt`) and **Two Servers in a Row** (`vpn-relay`;
    `TwoServersSheet.kt`), for a device.
  - **Send to TV…** for a device, and **Send Servers to TV…** in Settings (`ui/devices/SendToTv.kt`, `tv/TvSender.kt`). The
    TV app is a part of its own: [tv-app.md](tv-app.md).
- **Settings:** servers (import, add, remove), app lock, warning level, language (system, English, 中文), speeds in
  MB/s or Mbit/s, remove a provider's key or token.

Not in this app, as on the iPhone: creating and deleting cloud servers, snapshots, static IPs, stopping idle servers,
add-ons and port hopping, changing ports, the IPv6 switch, turning subscriptions on, restoring and scheduling backups,
removing old guest passes by itself, servers that watch each other, renaming and uninstalling a server (the Mac app and
the `vpn-sync` command do these). Linux has no app lock. Setting up a new server is in this app (see below). Siri and Shortcuts are the iPhone's
own; nothing stands in for them here. No notifications about the servers in the background (the phone's own connection
has its notification while it's on).

## Connecting this phone

A card on the first screen (`ui/link/`) sets the phone up as one of a server's devices, fetches that device's
profiles over SSH and connects with WireGuard, AmneziaWG, Reality, Hysteria2, Shadowsocks or OpenVPN
(`androidMain/link/AndroidTunnel.kt`, also the TV's).
The model is shared and tested without a phone (`link/`): what is wanted against what is up (`LinkModel.kt`), this
device's profiles (`ThisDevice.kt`), the apps (`AppChoice.kt`, `LinkProfile.kt`) and trusted Wi-Fi (`Away.kt`). It
lives outside the activity and the app lock: a foreground service (`androidApp/LinkService.kt`), a receiver for the
phone's start, a quick-settings tile, and Android's Always-on VPN (`VpnSyncApp.kt`). The block is Android's
**Block connections without VPN**; the app only opens the settings and says what it finds. Android exempts the VPN
app itself from the block, so the port checks still get out. While the tunnel is up the app's own SSH goes through
it; **Get Its Profile Again** takes the tunnel down first, so it reaches a server that no longer answers the phone,
with the block on too. Where nothing gets out because an OpenVPN connection ended for good, or because Android ended the app while OpenVPN was connected,
that opens everything until it's connected again, and for good if the new profile never connects, so the app asks before (`ThisDevice.blockLifts`). Another type chosen
from there opens nothing on the way, but once its tunnel is up, answered or not, it's an ordinary connection, and the app doesn't ask any more.

**What runs the tunnel.** Two libraries of the app's own and one `VpnService` of its own, `TunnelService` (`shared/`,
`androidMain/link/`), for every type. `libvpnsync-tunnel.so` ([androidtunnel/](../androidtunnel/README.md): Go) has
three cores: WireGuard's own code, AmneziaWG's and the parts of Xray that Reality, Hysteria2 and Shadowsocks need.
`libvpnsync-openvpn.so` ([androidopenvpn/](../androidopenvpn/README.md): C++) is OpenVPN's own client core, openvpn3.
WireGuard's Android library is still
there, only to read profiles: its service is taken out of the manifest and its native libraries are left out of the
APK. The libraries are compressed in the APK. They are built for arm64-v8a, armeabi-v7a and x86_64, not 32-bit x86.

**Types** (`link/LinkType.kt`). **Connect with** (`ui/link/TypeRow.kt`) chooses among what the device has on the
server. A WireGuard profile is kept as the secret `this.<server>`, any other as `this/<type>/<server>` (the TV:
`tv.<server>/<device>` and `tv/<type>/<server>/<device>`); the setting `this.types` (`tv.types`) holds which types
there are and which is chosen, and nothing when it's WireGuard alone. A chosen type that the server no longer has
is never swapped for another, and neither is a choice that can't be read (a later version's type, or broken settings):
connecting is refused until a type is chosen. A type other than WireGuard goes straight to its server, not through another one
first. Other types are looked up once each time the app runs, for whatever the device doesn't have yet, and when the
person asks. The Linux and Windows engines have WireGuard only, so their apps show no choice.

**Reality, Hysteria2 and Shadowsocks.** Their profile is the server's link. `link/ShareLink.kt` reads it and takes only
what the server writes: a parameter too many, one twice or one missing refuses the link, and so does a Reality link over
XHTTP. A Hysteria2 link without the server's certificate (`pinSHA256`) isn't connected with. `link/XrayConfig.kt` turns
a link into the JSON the library takes (kind 3), with the server's name already looked up; the library reads it strictly
again ([its README](../androidtunnel/README.md#what-settings-is)). The golden files in `androidtunnel/testdata/xray/`
are what `XrayConfig` gives, and the Go tests and the server tests (`tests/server/xray_try.sh`) use them too. A link
says nothing about the tun, so `TunSpec.kt` does: all of IPv4 and IPv6 goes in, IPv6 is blocked there, and the DNS
servers are 1.1.1.1 and 8.8.8.8. Telling Xray of another network cuts its connections, so the app tells it only when it
has to. Being connected means something came back through the tunnel.

**OpenVPN.** Its profile is the device's `.ovpn` from the server. `link/OpenVpnConf.kt` is a list of the lines the
server writes: any other line, another spelling of one, or one written twice refuses the whole profile. Before the
library gets it, the servers' names are looked up and the comments taken out. The server says what the tun is to be
like, so until it does there is a holding tun (`TunSpec.meanwhile`) that nobody reads. `link/OpenVpnLink.kt` answers
the library's calls, tells it of another network and of a long sleep, and turns its codes into sentences. The library
never gives up by itself, so the app times it (`OpenVpnConf.Profile.patience`). When a connection that was up ends for
good, the app still has its own number of the tun, so nothing gets out until Disconnect or Connect
([more](architecture.md#two-libraries-in-one-vpn-service-on-android)). `link/OneTunnel.kt` has the order of it all, for both libraries, without anything of Android's,
so that the tests can run it.

Permissions beyond the rest of the app: to be the VPN (Android asks), a notification, and, only for trusted Wi-Fi, the
precise location (the Wi-Fi's name), with the service type `location`. No background location: the service gets the type
when it is started from the open app, so after a restart the name isn't known until the app is opened, and an unknown
Wi-Fi is untrusted.

## Connecting this computer

### Linux

The card, the sheet and the model are the phone's; the engine is `desktopMain/link/LinuxLink.kt`. It runs one
helper as root, `vpn-sync-link` (bash, `desktopApp/linux/link/`), through `pkexec` and a polkit action of its own: the person at the
screen who is an administrator isn't asked, anyone else needs an administrator's password. What the helper is, keeps and refuses is in
[architecture.md](architecture.md#what-runs-as-root-on-a-linux-computer). The app gives it the profile on its input and
reads the rest without root: `/sys/class/net/vpnsync`, `/run/vpn-sync-link/status`, and `vpn-sync-link here` for which network
this is.

The tunnel and the block outlive the app, so at its start, and every 3 seconds, it looks at what is there and shows it
(`LinuxDevice.look`); what no profile here goes with gets a card with only **Disconnect**. Stop Using is one `remove` of the
helper's, before a profile is deleted. Nothing lifts a block on the way without the person having been told: Get Its Profile
Again and new keys say so first and put it back, removing this computer's device or its server leaves it. When the server last answered is when the received bytes last rose: the kernel counts handshakes among
them. A tunnel that is gone while its status is there (networking off) is No Answer, with **Disconnect**. One that is gone together with its status was taken down on purpose (a trusted Wi-Fi, or a command), and nothing is
said about it.

Trusted Wi-Fi (`LinuxAway.kt`) is the helper's work, since it goes on with the app closed: NetworkManager runs a small script when
the network is another. The app only hands over the names and the profile, and acts itself at the moment the choice changes. The
decision is written twice, `awayDecision` in `Away.kt` and `decide` in the helper; `LinuxLinkTest` runs both on the same cases.
Names travel and are kept in hex, as NetworkManager gives them. As on Android, it acts once on each network, and what blocks
the internet keeps the connection on a trusted Wi-Fi too.

A copy from the `.tar.gz` carries the helper's files and installs them with one `pkexec` (`LinuxLink.ask`), again when an update
brings others; what a package installed is never touched.

### Windows

The same card, sheet and model; the engine is `desktopMain/link/WindowsLink.kt`, over `WindowsTunnel.kt`, which runs
`vpn-sync-tunnel.exe` as the person, or with Windows' permission question (`ShellExecuteEx`, `runas`) to install and remove
it. The program is [wintunnel/](../wintunnel/README.md), in Go: a service that runs as SYSTEM, and the commands. Its full
interface is there, and what it keeps and refuses is in
[architecture.md](architecture.md#what-runs-as-system-on-a-windows-computer). The profile goes in on its input. The app looks at
`status` at its start and every 5 seconds (`WindowsDevice.look`), and shows a tunnel or a block that is there. The sheet adds one
row, **Block the internet without the VPN** (`ui/link/WindowsRows.kt`); there is no trusted Wi-Fi and no choice of apps. When the
app brings a program that differs from the installed one, byte for byte, the next **Connect** installs it, with Windows' question;
a connection that is up is left alone.

Building the Windows package needs Go (the version in `wintunnel/go.mod`). `wintunnel/build.sh` builds the program for x64 and
ARM64 into `wintunnel/out/`, and `wintunnel/fetch-dll.sh` puts WireGuard's signed driver and its licence beside each: WireGuardNT
1.1, checked against a SHA-256 written in the script, and each `wireguard.dll` against the one the program itself compares with
(`dll.go`). `build.sh` also copies `vpn-sync-tunnel-LICENSES.txt` there, the MIT and BSD licence texts of what is built into the
program. So four files travel with the app, for each processor: `vpn-sync-tunnel.exe`, `wireguard.dll`,
`wireguard-dll-LICENSE.txt` and `vpn-sync-tunnel-LICENSES.txt`. `tests/server/test_pins.sh --upstream` compares the pin with WireGuard's own and says when there is a newer one.
`desktopApp/build.gradle.kts` puts the files into the app's resources, and no `.msi` or app folder is made on Windows without them.
The driver isn't in the repository: its own licence allows passing it on only unchanged, beside a program that uses it through its
published interface, and its licence text goes wherever it does.

## Getting servers in

Three ways, since a Windows or Android user may have no Mac:

1. **Import a `.vpnsync` file** (all three): the file the Mac exports for the iPhone (`shared/ServerBundle.swift`:
   AES-GCM, PBKDF2-SHA256 600,000 rounds), opened with its passphrase. Android opens it from Files or a share; the
   desktop from a file dialog or by dropping it on the window.
2. **Add a server by hand** (all three): name, address, SSH port, user and private key (pasted or a file; Ed25519,
   ECDSA or RSA, in OpenSSH, PEM — Lightsail's `.pem` — or PuTTY `.ppk` format). On the first connection the app shows the server's host key fingerprint and
   pins it once it is accepted, as `ssh` does. A server with no VPN Sync tools on it is saved all the same, and
   **Set Up This Server** opens for it (see below).
3. **This computer's `vpn-sync`** (desktop): the servers the command already knows (`~/.config/vpn-sync/*.conf`
   and their keys), with their pinned host keys from its known_hosts. On Linux this is the usual way in.

The desktop app can also **export a `.vpnsync` file** for another device (same format, same passphrase rules as the Mac),
so an Android phone can be set up from Windows or Linux.

## Setting a server up

A fresh server needs no Mac. **Set Up This Server…** (the server page's menu, a card on the page when the server
answers but its tools aren't there, and straight after adding such a server) does what `vpn-sync server probe` and
`server install` do, over the app's own SSH (`store/StoreSetup.kt`, `model/ServerSetup.kt`, `ui/server/SetUp.kt`):

1. **Probe.** The command's own probe script (a test compares it with `vpn-sync`'s) runs as root: system, package
   manager, OpenVPN, WireGuard, Reality, tools. The login needs `sudo` without a password, or root.
2. **Choices**, with the Mac panel's defaults and checks: a fresh server gets OpenVPN on UDP 1194, WireGuard on UDP
   443 and VLESS + Reality on TCP 443 (without Reality OpenVPN takes TCP 443), DNS, the first device's name. VPNs
   that are installed are kept and their ports are not changed here.
3. **Install.** The server folder is packed by the Gradle build (`serverTools` in `shared/build.gradle.kts`: the same
   bytes every time) into the resource `files/server-tools.tgz`, not kept in git. `install.sh` gets the command's
   arguments, but `--dns` only when a VPN is installed or a DNS was picked (else the server keeps its own), and
   `--client` only when a VPN is installed. The installer runs on the server by itself, not over the app's connection,
   since a phone in the background, or a network that drops, would end it halfway:
   - each run has a name of its own (16 hex digits). The bundle is unpacked as the login's user into
     `/tmp/vpn-sync-bundle-<name>` (mode 700, never a folder that is there already); a fixed script then runs as root
     (`sudo -n bash -s`, or as root itself) and, under a lock, moves it into `/var/lib/vpn-sync-setup/<name>/`
     (root's only: arguments and output may be private), writes the runner and the follower there, and starts the
     runner in a session of its own (`setsid`, or `nohup` without it). The runner sends the installer's output to
     `log`, takes the bundle away, and writes the exit code to `rc`;
   - when a run is going (a runner or installer of this kind, a `vpn-sync server install` from
     `/tmp/vpn-sync-bundle`, or one started in the last minute) nothing starts and the app says so. Ended runs lose
     their bundle at the next start and are taken away after a week;
   - the app follows `log` over SSH from the line it got to (`follow N`: "|line", then `=RC <code>`, or `=GONE` when
     neither the runner nor the installer is there and no exit code was left: the server restarted or it was ended,
     and a VPN may be half set up, which the sheet says). When the connection goes it connects again and follows on;
     in the background or locked it waits, and after about half an hour without the server it stops following and
     says the setup goes on there. Once the end is known the run's folder is taken away.
   - one run per server: the Store keeps it (`SetupRun`), every way in (the page's card and menu, Update Tools…)
     shows it instead of starting another, and its end is said in a toast when no sheet shows it. Its name is kept in
     the settings until the end is known, so an app that Android ended follows it again when it opens.

   The run needs an exit code 0. After it the ports the server listens on are read; where the app holds the
   provider's key or token they are opened in its firewall with the care of the other firewall code (a shared firewall
   or a rule the owner narrowed stays as it is), and otherwise the sheet says which ports to open and where. The app
   takes no provider snapshot first (the Mac does).
4. **Update the server tools** (Upkeep card, when they are older than the app) is the same run with
   `--no-openvpn --no-wireguard`, as `vpn-sync update NAME tools`.
5. The live view starts again and the device list is read: the first device's profile and QR code are on the page.

`scripts/` has no container script for it: `SetupIntegrationTest` (`VPNSYNC_SETUP_TEST=1`, with
`VPNSYNC_SETUP_HOST`, `_PORT`, `_USER`, `_KEY`, `_HOSTKEY`) runs it against a Debian or Ubuntu container with systemd and
sshd.

## Keys and storage

Private keys and provider tokens never sit in plain files:

- Android: a key in the Android Keystore (AES-GCM, this device only) encrypts them; the app's private storage
  holds the result. The app lock uses the device's biometrics or screen lock (BiometricPrompt).
- Windows: the Credential Manager. Linux: the Secret Service (GNOME Keyring, KWallet), through D-Bus. Where a Linux
  desktop has neither, the app says so and keeps them in a file only its user can read, encrypted with a key in
  the same folder (no better than ssh's own key files, and the app says that too).
- Everything else (server list, cached ports and devices, profile fingerprints, settings) is plain app data.

## The app lock on a computer

As the Mac app's (`app/AppLock.swift`), and only on Windows: off until it's turned on in **Settings → Lock VPN Sync**,
and turning it off asks too. It asks for **Windows Hello** (face, fingerprint or PIN) through the system's
`UserConsentVerifier`, its window belonging to the app's (`IUserConsentVerifierInterop`), reached over COM with JNA,
which the app already ships for the keyring (`WindowsHello.kt`). It locks when the app opens, when the Windows session
is locked (`WTSQuerySessionInformation`, looked at every 5 seconds), after the computer slept (a look that comes more
than a minute late, on either clock), and after 1, 5, 15 minutes or an hour without a key, click or scroll in the
window (`DesktopLockWatch`, `LockClock`; System.nanoTime, so setting the date doesn't stretch it). While locked the
window is covered as on Android (not in the semantics tree, the keyboard stays on Unlock), the File menu's items and
their shortcuts are greyed out, a file dropped on the window isn't taken, and the live views and connections stop.
Two Unlock presses ask once; a yes to a question that was up when it locked again doesn't count; a cancel or an error
(no Windows Hello, a policy that turns it off, the call failing) is a no, and the lock says why. Without Windows
Hello set up for the account, Settings says so and the lock can't be turned on.

Linux has no app lock (`canLock` false; Settings says why). polkit would need an action installed for the app as root,
and asking PAM from the app's own user needs a service file of its own; a stock one (`login`, `other`) varies between
distributions, can refuse outright, and on some counts a wrong password towards the account's own lockout
(`pam_faillock`). A lock that can't be counted on to ask, or that can lock the user out of their own account, is
worse than none.

It covers the app, and encrypts nothing: the `vpn-sync` command and the app's files aren't behind it.

What of the Windows side was tried, and how: the interface IDs are worked out again from their Windows Runtime
signatures in `WindowsHelloTest`, and off Windows every call is a no (the app stays locked). CI runs the same test on
Windows itself, on a machine without Windows Hello: the system has to answer, the app has to stay locked and say why,
and the session check has to find the session unlocked. Nobody has yet answered the question itself with a face, a
fingerprint or a PIN, and the menus have only been compiled.

## Connection

sshj (pure Java, works on Android and the desktop) with the server's pinned host key, key-only login, a jump
through another server where the server has one (`jump` and `privateIP`), and the iPhone's dial race: the last
known IP and the configured host, the SSH port and the second SSH port, started 2.5 seconds apart, the first to
log in wins, the rest are closed. One connection per server, reused, with keepalives; commands run with `sudo -n`
unless the user is root, and stream line by line where the iPhone streams (`vpn-status --watch`). The commands
and their output are the iPhone's; nothing changes on the servers.

Cloud APIs (Lightsail with AWS Signature V4, Hetzner, DigitalOcean, Vultr, and Tencent Cloud, Alibaba Cloud and Huawei Cloud with each one's own signature) for the allowance and Start/Stop go
through Ktor's client.

## Look

Material 3 pieces in the Mac app's look (`ui/Theme.kt`), light and dark following the system: a dusk backdrop from
indigo to violet (a pale version on Light), flat cards with a hairline edge, pills, the purple accent, and the colours
that carry meaning (the VPNs' dots, download blue and upload orange, limit amber and red). Narrow windows and phones: the servers list,
then a server. Wide windows, tablets and desktops: the servers in a sidebar beside the server's page, as on the
iPad. Desktop has a menu bar (File: Import Servers, Add Server, This Computer's vpn-sync, Export to Other Devices, Settings, Quit; Help) and keyboard shortcuts
on a server's page (Ctrl+R check, Ctrl+N add device, Ctrl+1/2/3 tabs).

## A newer version

As on the Mac, the app says when a newer VPN Sync is out: once a day while it is open it asks GitHub's public
releases API (`api.github.com/repos/HenryCooper86/vpn-sync/releases/latest`) for the newest release's `tag_name`
and reads nothing else of the answer. The request has no query, token or identifying header (a plain
`User-Agent`); a failure is silent and keeps the last answer. Only a tag of the form `v1.12.0` is accepted, compared
numerically with the app's own version, and the release page's address is built in the app from that number. When
it is newer, a line at the top of the servers list ("VPN Sync 1.12.0 is out (this is 1.11.1).") has **Release
Page**, which opens the page in the browser, **Update** where this copy can replace itself, and a button to hide it
for that version. **Settings → Check for new versions** (on by default) turns it off: no request, and the line goes.
The sample never asks, and under the app lock the line is covered like the rest of the screen. The logic is
`model/VersionCheck.kt` and `store/NewVersion.kt`; the request goes through the store's `CloudTransport`, which tests replace.

### Update

As [updates.md](updates.md) says: `SHA256SUMS` and `SHA256SUMS.sig` of that version, the signature checked against the
public keys in `model/SignedRelease.kt` (the same list as `packaging/update-keys.txt`, which a test compares), then
this app's file, its SHA-256 checked, then the platform's installer. The download (`cloud/Downloads.kt`) is HTTPS
only, redirects too, with the sizes capped; the file goes to the app's cache folder (`update/`), which is emptied
after every try and when the app starts. The states (downloading with progress and **Cancel**, checking, installing,
or a sentence when it stopped) are `store/Update.kt`; an update waits while a server is being set up. The sample and
a locked app have no Update button.

Each platform's part is a `SelfUpdate` (`platform/Platform.kt`), or none, and then only **Release Page** (with "This
copy of VPN Sync can't replace itself…" on Windows and Linux):

- **Android** (`AndroidUpdate.kt`): a PackageInstaller session, with Android's own question every time. The first
  time, Android has to let VPN Sync install apps (`REQUEST_INSTALL_PACKAGES`): the note says so, and Update opens that
  switch in Settings. Android ends the app while it replaces it and, for an install the app asked for itself, shows
  no **Open** button: the new version is opened from the launcher. Play Protect may ask to scan an app it hasn't seen.
- **Windows** (`DesktopUpdate.kt`): only the per-user MSI in `%LOCALAPPDATA%\VPN Sync`. The app hands the `.msi` to a
  hidden PowerShell helper (its script fixed in the app, the values in its environment), and quits; the helper waits
  for it to end, checks the SHA-256 again, runs `msiexec /i … /passive`, and opens the app again. If the installer
  fails, the app says so the next time it starts.
- **Linux** `.deb` / `.rpm` (the package `vpn-sync-app` owns `/opt/vpn-sync-app`): one `pkexec` call runs a fixed
  script that copies the file to a folder only root can write to, checks its SHA-256 there, and installs it with
  `apt-get`, `dnf` or `zypper` (or `dpkg` / `rpm`); then the app opens again. **`.tar.gz`** (a `vpn-sync-app` folder the
  person can write to, with its `vpn-sync-app` link): the new folder is unpacked beside it and the two change places,
  and the old one is deleted once the app has closed, before the new one opens. Anything else on Linux, and macOS, has no Update button.

The tests: `SignedReleaseTest` (on `tests/updates/`), `UpdateTest` (every outcome, with a fake download and a fake
installer), `HttpsDownloadsTest` (a local HTTPS server), `DesktopUpdateTest` (finding the install, the helper's and
`pkexec`'s command lines, a real `.tar.gz` swap) and `NewVersionNoteTest`. `tests/updates/linux-trial.sh` does the whole
Linux update for real in a container: old and new builds, a stand-in GitHub, a throwaway key.

## Languages

English and Simplified Chinese, from the same catalog as the Apple apps: a build step reads
`shared/Localizable.xcstrings` and writes the Chinese strings the Kotlin code uses into a resource; the code calls
`tr("English text", args…)` with the English text as the key, as the Swift code does. A test fails when a string
in the Kotlin code has no Chinese, so the two apps can't drift apart.

## Demo

`--demo` (desktop) or the launcher's demo extra (Android, debug builds) runs on `shared/DemoData.swift`'s demo
servers, ported, with no network: for pictures and for the UI tests.

## Code layout

`multiplatform/` is one Gradle build (Gradle 9.9, Kotlin 2.4, AGP 9.5, Compose Multiplatform):

- `shared/` — Kotlin Multiplatform, Android and desktop (JVM) targets. Both targets are JVM, so nearly all the
  code is in `jvmShared` (a source set of ours that both build on) with Java's time, regex, crypto and sockets:
  - `local.vpnsync.model`: models and parsing ported from `shared/` and the iPhone's `Model/` (live types,
    snapshot, usage, report, formatting, device kinds and rules, allowance, upkeep, subscription, server list,
    profiles, demo data);
  - `local.vpnsync.ssh`: SSH (sshj), OpenSSH keys, the `.vpnsync` file;
  - `local.vpnsync.probe`: the VPN handshakes that colour the port dots;
  - `local.vpnsync.cloud`: Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud;
  - `local.vpnsync.store`: the store, the server watcher, the extras (upkeep, networks, SSH port);
  - `local.vpnsync.tv`: the TV app's logic, and sending to a TV;
  - `local.vpnsync.ui`: the screens (Compose).
  `commonMain` holds the strings (`tr`) and the resources; `androidMain` / `desktopMain` the platform parts (key
  storage, file pickers, sharing, the app lock, opening links), behind interfaces in `jvmShared`.
- `androidApp/` — the Android application (minSdk 26, Android 8). `local.vpnsync.android`.
- `tvApp/` — the Android TV application (minSdk 26). `local.vpnsync.tvapp`; see [tv-app.md](tv-app.md).
- `desktopApp/` — the desktop application and its packages: Windows `.msi` (x64), Linux `.deb`, `.rpm` and a
  `.tar.gz` of the app folder (x64, arm64). The `.msi` also carries what connects the computer, for x64 and ARM64
  ([Connecting this computer](#windows)).

The Android and TV apps need the two VPN libraries built first: `androidtunnel/build.sh` (Go and Android's NDK) and
`androidopenvpn/build.sh` (Android's NDK and CMake).

## Tests

- Unit tests (JVM) for every parser and model, on the same fixtures as the Swift tests (`tests/parity/`, and the
  cases of `tests/test_shared.swift` and `tests/test_ios.swift` ported), the `.vpnsync` format both ways (a file
  the Swift code wrote opens here, and one written here opens in Swift), host key pinning and jump connections
  against a local `sshd` in a container.
- The Linux computer's connection: `LinuxLinkTest` with a script standing in for `pkexec` and the helper; the helper itself in
  `tests/server/test_link.sh`, in containers with and without NetworkManager.
- The Windows computer's connection: `WindowsLinkTest` with a made-up Windows; the program's own tests (`go test` in `wintunnel/`);
  and, on a real Windows, the `wintunnel` job of `tests.yml`: it installs the service for a standard account, connects to a server on
  the same machine, tries the block, a second account and removal (`wintunnel/trial/`), takes each defence out of a copy and expects a
  test to fail (`wintunnel/trial/needed.sh`), then drives the same program from the app's
  side (`WindowsTunnelTrialTest`). It runs for pull requests that change it, and by itself with
  `gh workflow run tests.yml --ref <branch> -f wintunnel=true`. The `desktop` job also checks that the `.msi` carries the program,
  the driver and both licence files, byte for byte as built (`.github/msi-tunnel.sh`). None of this has run on a real PC, on
  Windows 10 or 11, or on ARM, and a restart is only imitated.
- A UI test on the desktop in demo mode that opens every screen.
- The Android VPN library: `go test` in `androidtunnel/`; `tests/server/test_amneziawg.sh` connects its code to a
  real AmneziaWG server in containers, and `test_reality.sh` and `test_certs.sh` to Reality, Hysteria2 and Shadowsocks
  from the server's own links. On an Android device all six types have only been tried by hand: step by
  step on emulators, and before 1.25.0 on one real phone and one real 32-bit TV, where no list was kept of what was tried.
- The OpenVPN library: `androidopenvpn/check/library.sh`, `notices.py` and `tun.sh` need no device;
  `check/emulator.sh` connects it to a real server from an emulator and is run by hand. The apps with it have been tried
  step by step only on emulators with Android 17 and 64-bit ARM. The 32-bit ARM and x86_64 builds were never run there;
  the 32-bit one is on that real TV. No real sleep, TV over UDP or stuck Disconnect (but in the tests, with a made-up
  library) has been tried.
- CI: `gradle check` on Linux in `tests.yml`; `release.yml` builds the APKs (this app's and the TV app's, [tv-app.md](tv-app.md)), the `.msi` and the Linux packages on
  their own runners and attaches them to the release.

## Installing

From the GitHub release: the APK (Android asks to allow installs from the browser or Files), the `.msi` (Windows
SmartScreen warns, since it isn't signed; More info → Run anyway), the `.deb`, `.rpm` or the `.tar.gz` (unpack, run
`vpn-sync-app/vpn-sync-app`). One SHA256SUMS covers every file of the release. The version is the Mac app's
(`app/Info.plist`); the Gradle build reads it there.

The APKs are signed with VPN Sync's own release key so updates install over the old version. The key lives in the
repository's Actions secrets — `VPNSYNC_ANDROID_KEYSTORE_BASE64` (the keystore, base64),
`VPNSYNC_ANDROID_KEYSTORE_PASSWORD`, `VPNSYNC_ANDROID_KEY_ALIAS`, `VPNSYNC_ANDROID_KEY_PASSWORD` — with a copy kept
somewhere safe outside GitHub: losing it means users must uninstall to update. Without them the release's Android
job stops with an error, and the other files still go out.
