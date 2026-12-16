# VPN Sync for Android, Windows and Linux — design

One app for Android phones and tablets, Windows and Linux desktops, built from one Kotlin codebase with Compose
Multiplatform. It does what the iPhone app does (see [ios-app.md](ios-app.md)): it talks to each server over SSH
itself and runs the same server tools, so no Mac is needed once a server is set up. Connecting a device to a VPN
stays in the WireGuard, OpenVPN and v2rayNG/Hiddify-style apps, as on the iPhone.

## Scope

The iPhone app's set, screen for screen:

- **Servers:** every saved server, its VPNs, how many devices are online, a 15-minute speed line, limit attention,
  the total speed, how long each server takes to answer, and "Best right now".
- **Server:** the ports with their dots (does each VPN answer from this network), Check Profiles, the data
  allowance (Lightsail, Hetzner, Vultr), the speed test, then Devices · Traffic · Activity.
  - Devices: who's online (live, `vpn-status --watch`), from where, speed, usage, limit meter, Paused.
  - A device: its connections, Pause/Resume, usage limit, last day, profiles (QR codes; share or save the
    `.conf`, `.ovpn` and links), subscription address, its own page and one-time setup link, label, person, speed cap, internet
    hours, Replace Keys, Lost Device — Revoke & Re-issue, Remove.
  - Traffic: speed chart, today and this month, Other, link quality, by hour, by day, per device, Trends, Share CSV.
  - Activity: events while the app is open, and the 24-hour (3-day, 7-day) report.
  - Guest Pass, People, Message… (on every device's page), Networks, Upkeep (updates, security updates, Update All), the second SSH port, services
    (start/stop/restart a VPN, reboot), Start/Stop Server at the cloud provider when its key or token was imported.
- **Settings:** servers (import, add, remove), app lock, warning level, language (system, English, 中文), speeds in
  MB/s or Mbit/s, remove a provider's key or token.

Not in this app, as on the iPhone: setting up a new server, add-ons, changing ports, backups, cloud accounts
(the Mac app and the `vpn-sync` command do these). Siri and Shortcuts are the iPhone's own; nothing stands in for
them here. No background notifications in the first version.

## Getting servers in

Three ways, since a Windows or Android user may have no Mac:

1. **Import a `.vpnsync` file** (all three): the file the Mac exports for the iPhone (`shared/ServerBundle.swift`:
   AES-GCM, PBKDF2-SHA256 600,000 rounds), opened with its passphrase. Android opens it from Files or a share; the
   desktop from a file dialog or by dropping it on the window.
2. **Add a server by hand** (all three): name, address, SSH port, user and private key (pasted or a file; Ed25519,
   ECDSA or RSA, in OpenSSH, PEM — Lightsail's `.pem` — or PuTTY `.ppk` format). On the first connection the app shows the server's host key fingerprint and
   pins it once it is accepted, as `ssh` does. The server needs VPN Sync's server tools (installed from a Mac or
   with `vpn-sync server install` on Linux); if they are missing the app says so.
3. **This computer's `vpn-sync`** (desktop): the servers the command already knows (`~/.config/vpn-sync/*.conf`
   and their keys), with their pinned host keys from its known_hosts. On Linux this is the usual way in.

The desktop app can also **export a `.vpnsync` file** for a phone (same format, same passphrase rules as the Mac),
so an Android phone can be set up from Windows or Linux.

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
signatures in `WindowsHelloTest`, and off Windows every call is a no (the app stays locked); the question itself,
the session check and the menus have only been compiled here, not run on Windows.

## Connection

sshj (pure Java, works on Android and the desktop) with the server's pinned host key, key-only login, a jump
through another server where the server has one (`jump` and `privateIP`), and the iPhone's dial race: the last
known IP and the configured host, the SSH port and the second SSH port, started 2.5 seconds apart, the first to
log in wins, the rest are closed. One connection per server, reused, with keepalives; commands run with `sudo -n`
unless the user is root, and stream line by line where the iPhone streams (`vpn-status --watch`). The commands
and their output are the iPhone's; nothing changes on the servers.

Cloud APIs (Lightsail with AWS Signature V4, Hetzner, DigitalOcean, Vultr) for the allowance and Start/Stop go
through Ktor's client.

## Look

Material 3, light and dark following the system, with the iPhone app's colours where they carry meaning (the
VPNs' dots, download blue and upload orange, limit amber and red). Narrow windows and phones: the servers list,
then a server. Wide windows, tablets and desktops: the servers in a sidebar beside the server's page, as on the
iPad. Desktop has a menu bar (File: Import, Add Server, Export for Phone, Settings, Quit; Help) and keyboard shortcuts
on a server's page (Ctrl+R check, Ctrl+N add device, Ctrl+1/2/3 tabs).

## A newer version

As on the Mac, the app says when a newer VPN Sync is out: once a day while it is open it asks GitHub's public
releases API (`api.github.com/repos/HenryCooper86/vpn-sync/releases/latest`) for the newest release's `tag_name`
and reads nothing else of the answer. The request has no query, token or identifying header (a plain
`User-Agent`); a failure is silent and keeps the last answer. Only a tag of the form `v1.12.0` is accepted, compared
numerically with the app's own version, and the release page's address is built in the app from that number. When
it is newer, a line at the top of the servers list ("VPN Sync 1.12.0 is out (this is 1.11.1).") has **Release
Page**, which opens the page in the browser, and a button to hide it for that version; nothing is downloaded or
installed. **Settings → Check for new versions** (on by default) turns it off: no request, and the line goes.
The sample never asks, and under the app lock the line is covered like the rest of the screen. The logic is
`model/VersionCheck.kt` and `store/NewVersion.kt`; the request goes through the store's `CloudTransport`, which tests replace.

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
  - `local.vpnsync.cloud`: Lightsail, Hetzner, DigitalOcean and Vultr;
  - `local.vpnsync.store`: the store, the server watcher, the extras (upkeep, networks, SSH port);
  - `local.vpnsync.ui`: the screens (Compose).
  `commonMain` holds the strings (`tr`) and the resources; `androidMain` / `desktopMain` the platform parts (key
  storage, file pickers, sharing, the app lock, opening links), behind interfaces in `jvmShared`.
- `androidApp/` — the Android application (minSdk 26, Android 8). `local.vpnsync.android`.
- `desktopApp/` — the desktop application and its packages: Windows `.msi` (x64), Linux `.deb`, `.rpm` and a
  `.tar.gz` of the app folder (x64, arm64).

## Tests

- Unit tests (JVM) for every parser and model, on the same fixtures as the Swift tests (`tests/parity/`, and the
  cases of `tests/test_shared.swift` and `tests/test_ios.swift` ported), the `.vpnsync` format both ways (a file
  the Swift code wrote opens here, and one written here opens in Swift), host key pinning and jump connections
  against a local `sshd` in a container.
- A UI test on the desktop in demo mode that opens every screen.
- CI: `gradle check` on Linux in `tests.yml`; `release.yml` builds the APK, the `.msi` and the Linux packages on
  their own runners and attaches them to the release.

## Installing

From the GitHub release: the APK (Android asks to allow installs from the browser or Files), the `.msi` (Windows
SmartScreen warns, since it isn't signed; More info → Run anyway), the `.deb`, `.rpm` or the `.tar.gz` (unpack, run
`vpn-sync-app/vpn-sync-app`). One SHA256SUMS covers every file of the release. The version is the Mac app's
(`app/Info.plist`); the Gradle build reads it there.

The APK is signed with VPN Sync's own release key so updates install over the old version. The key lives in the
repository's Actions secrets — `VPNSYNC_ANDROID_KEYSTORE_BASE64` (the keystore, base64),
`VPNSYNC_ANDROID_KEYSTORE_PASSWORD`, `VPNSYNC_ANDROID_KEY_ALIAS`, `VPNSYNC_ANDROID_KEY_PASSWORD` — with a copy kept
somewhere safe outside GitHub: losing it means users must uninstall to update. Without them the release's Android
job stops with an error, and the other files still go out.
