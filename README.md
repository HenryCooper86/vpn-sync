English | [简体中文](README.zh-CN.md)

<p align="center">
  <img src="docs/images/icon.webp" width="96" height="96" alt="VPN Sync">
</p>

<h1 align="center">VPN Sync</h1>

<p align="center">
  <b>See and control your own VPN servers from your Mac, iPhone, iPad, Android phone, or Windows or Linux computer.</b><br>
  OpenVPN, WireGuard and VLESS + Reality. Free and open source.
</p>

<p align="center">
  <a href="#what-you-get">Features</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#install">Install</a> ·
  <a href="#first-steps">First steps</a> ·
  <a href="docs/guide.md">Guide</a> ·
  <a href="docs/architecture.md">How it works</a> ·
  <a href="https://vpnsync.bionicloud.net">Website</a>
</p>

<p align="center">
  <img src="docs/images/hero.jpg" alt="VPN Sync on the Mac and iPhone" width="820">
</p>

A one-command installer gets a VPN running in minutes. After that it's SSH and a text menu: you
can't see who's connected, how much they use, or which profile is out of date. VPN Sync keeps
the install you have, or makes a new one, and puts every server and device in one window.

## What you get

| | |
|---|---|
| **See** | Who's online, on which VPN, from which country, how fast, and how much data each device used, today, this month and by the hour. Trends: this month against the last, a calendar of every day, and when a limit is used up. How well the link holds up and which VPN is blocked where you are. Every server at once, and the best one to use now. A 24-hour report of connects, drops and why |
| **Control** | Add and remove devices on every VPN at once, set data limits and a last day per device or person (apps such as Hiddify show the device what it has left, and each device has a page of its own with charts of what it used and a message from you), internet hours and a speed cap per device, pause a device, restart a VPN. A guest pass in one step, removed by itself later. New keys for a lost device |
| **Profiles** | QR codes and files for each device, rewritten by the server when its IP changes, or with a dynamic DNS name that follows it. One subscription address per device for the link VPNs, a one-time setup link, a VPN that turns itself on away from home (iPhone, iPad, Mac), profiles with Chinese sites direct, and a choice of which sites use the VPN on each device. In through one server and out through another |
| **Blocked networks** | Finds out which VPN your network blocks, and which one still works. Remembers what worked on each network. Adds VLESS + Reality (with XHTTP), AmneziaWG (with a stronger disguise), Hysteria2 (with port hopping), Shadowsocks 2022 or TUIC |
| **Server care** | CPU, memory and disk, with alerts, also sent by the server itself; servers watch each other. Updates its own tools, Xray and sing-box, and installs the system's security updates when you say so. Encrypted backups on a schedule, and moving to another server. One-click add-ons: AdGuard Home, fail2ban, security updates, a swap file for small servers. Reach Home: shared folders, a printer or a camera at home, through the VPN. Privacy switches: devices kept apart, encrypted DNS, fewer logs. A security audit with safe hardening. **Am I Protected?** checks the device in your hands. `vpn-sync doctor` checks the whole setup |
| **Cloud servers** | On AWS Lightsail, Hetzner Cloud, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud: create a server, start, stop, delete, snapshots, firewall ports and the monthly data allowance (where the provider has them), with a guard that pauses devices before it runs out, and a static IP on Lightsail |
| **iPhone and iPad** | The same servers over SSH, with the Mac switched off. Shortcuts and Siri: who's online, the fastest server, a guest pass, pause a device, start or stop a server. On the iPad the servers sit in a sidebar beside the server's page. Some things are only on the Mac, see below |
| **Android, Windows and Linux** | The iPhone app's features on an Android phone or tablet and on a Windows or Linux computer. Servers come from the Mac's export, from a key and address typed in, or from the computer's own `vpn-sync` command; the app can export them for another device. Some things are only on the Mac, see below |
| **Android TV and Google TV** | Connects the TV itself to your VPN, with WireGuard: one button, and it can connect again whenever the TV starts. Your phone or computer sends the TV its profile; nothing is typed with the remote. It can also show your servers and, with a PIN, manage them: devices, limits, restarts and updates. [How](docs/guide.md#send-to-tv) |
| **Only on the Mac** (and mostly in the command) | Creating and deleting cloud servers, snapshots and static IPs, stopping idle servers, add-ons and port hopping, changing ports, IPv6, turning subscriptions on and choosing what they route, restoring and scheduling backups, removing old guest passes by itself, servers that watch each other, renaming and uninstalling a server, notifications and the menu bar |
| **Terminal** | The `vpn-sync` command, for scripts, with `--json` output, zsh and bash completion, and a small page in your browser (`vpn-sync web`) |

Every feature in detail: **[the guide](docs/guide.md)**. How it works inside, from the apps to the servers to a release: **[architecture](docs/architecture.md)**.

## Screenshots

Every app has the same look, in Dark (shown here on the Mac) and Light: on the Mac, iPhone and iPad, Android,
Windows and Linux.

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-devices.png" alt="Devices"></td>
    <td width="50%"><img src="docs/images/mac-traffic.png" alt="Traffic"></td>
  </tr>
  <tr>
    <td align="center"><b>Devices</b>: who's online, limits and pauses</td>
    <td align="center"><b>Traffic</b>: today, this month, link quality, data allowance</td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/iphone-tour.gif" alt="The iPhone app" width="195">
  &nbsp;
  <img src="docs/images/iphone-server.png" alt="A server on the iPhone" width="195">
  &nbsp;
  <img src="docs/images/iphone-traffic.png" alt="Traffic on the iPhone" width="195">
  &nbsp;
  <img src="docs/images/iphone-networks.png" alt="What works on each network" width="195">
</p>

<p align="center">
  <img src="docs/images/iphone-home.png" alt="Reach Home" width="195">
  &nbsp;
  <img src="docs/images/iphone-sites.png" alt="Choose Sites" width="195">
  &nbsp;
  <img src="docs/images/iphone-disguise.png" alt="Stronger Disguise" width="195">
  &nbsp;
  <img src="docs/images/iphone-two.png" alt="Two Servers in a Row" width="195">
  <br>
  <sub>Things at home through the VPN, which sites use it, a stronger disguise for AmneziaWG, and two servers in a row</sub>
</p>

<p align="center">
  <img src="docs/images/iphone-cover-site.png" alt="Finding a better cover site for Reality" width="195">
  &nbsp;
  <img src="docs/images/iphone-sample.png" alt="Trying the app with sample servers" width="195">
  <br>
  <sub>Finding a better cover site for Reality, and looking around with sample servers before you have one</sub>
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/images/desktop.png" alt="The app on Windows and Linux"></td>
    <td width="50%"><img src="docs/images/desktop-device.png" alt="A device, in dark mode"></td>
  </tr>
  <tr>
    <td align="center"><b>Windows and Linux</b>: the servers beside the one you look at</td>
    <td align="center"><b>A device</b>: its connection, data, profiles and QR codes</td>
  </tr>
</table>

<p align="center">
  <img src="docs/images/android-servers.png" alt="The servers on Android" width="195">
  &nbsp;
  <img src="docs/images/android-server.png" alt="A server on Android" width="195">
  &nbsp;
  <img src="docs/images/android-devices.png" alt="Devices on Android" width="195">
  &nbsp;
  <img src="docs/images/android-traffic.png" alt="Traffic on Android" width="195">
</p>

<p align="center">
  <img src="docs/images/icon-styles.webp" alt="The icon in the Default, Dark, Clear and Tinted styles" width="620"><br>
  <sub><b>The icon</b> in the Default, Dark, Clear and Tinted styles of the iPhone and Mac. With Android's themed icons on, the launcher draws it in its own colour.</sub>
</p>

<details>
<summary><b>More screenshots</b>: guest pass, all servers, privacy, menu bar, add-ons, ports, check, activity, people, the 24-hour report</summary>
<br>
<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-guest.png" alt="Guest Pass"></td>
    <td width="50%"><img src="docs/images/mac-fleet.png" alt="All Servers Overview"></td>
  </tr>
  <tr>
    <td align="center"><b>Guest Pass</b>: a device, a last day and a setup link in one go</td>
    <td align="center"><b>All servers</b>: each one at a glance, and the best one now</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-privacy.png" alt="Privacy & Protection"></td>
    <td><img src="docs/images/mac-menubar.png" alt="Menu bar"></td>
  </tr>
  <tr>
    <td align="center"><b>Privacy &amp; Protection</b>: four switches, and the security audit</td>
    <td align="center"><b>Menu bar</b>: every server at a glance</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-auto.png" alt="Connect Automatically"></td>
    <td><img src="docs/images/mac-protected.png" alt="Am I Protected?"></td>
  </tr>
  <tr>
    <td align="center"><b>Connect Automatically</b>: a device's VPN that turns itself on</td>
    <td align="center"><b>Am I Protected?</b> what the internet sees of this Mac, and what leaks</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-addons.png" alt="Add a VPN or service"></td>
    <td><img src="docs/images/mac-ports.png" alt="Change Ports"></td>
  </tr>
  <tr>
    <td align="center"><b>Add-ons</b>: more VPNs and services</td>
    <td align="center"><b>Change Ports</b>: profiles and firewall follow</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-check.png" alt="Check"></td>
    <td><img src="docs/images/mac-activity.png" alt="Activity"></td>
  </tr>
  <tr>
    <td align="center"><b>Check</b>: what a sync would change</td>
    <td align="center"><b>Activity</b>: connects, disconnects, limits</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-people.png" alt="People"></td>
    <td><img src="docs/images/mac-report.png" alt="The 24-hour report"></td>
  </tr>
  <tr>
    <td align="center"><b>People</b>: one limit for all of someone's devices</td>
    <td align="center"><b>24-hour report</b>: connects, drops and why</td>
  </tr>
</table>
</details>

<sub>All servers, devices and addresses shown are made up.</sub>

## Install

**Mac**, macOS 14 or later, Apple silicon or Intel. Download `VPN-Sync-….zip` from the
[newest release](https://github.com/HenryCooper86/vpn-sync/releases/latest), unzip it and move **VPN Sync** to
Applications. The app isn't notarized by Apple, so macOS asks once: open it, then **System Settings → Privacy &
Security → Open Anyway**. It brings the `vpn-sync` command with it. `shasum -a 256 -c SHA256SUMS`, next to the
download, checks that the file is the one the release made.

Only the command, with [Homebrew](https://brew.sh):

```bash
brew install HenryCooper86/vpn-sync/vpn-sync
```

Or build it yourself, with Xcode 26 or later, or its Command Line Tools:

```bash
git clone https://github.com/HenryCooper86/vpn-sync.git
cd vpn-sync
./install-mac.sh
```

**Linux**, for the command only (no Mac app): bash 3.2 or later, python3, OpenSSH and curl.

```bash
git clone https://github.com/HenryCooper86/vpn-sync.git
cd vpn-sync
./install-linux.sh
```

What works there and what doesn't: [On Linux](docs/guide.md#on-linux)

**iPhone and iPad**, iOS 17 or later: put your team in `ios/Local.xcconfig` (`DEVELOPMENT_TEAM = …`), open
`ios/VPNSyncPhone.xcodeproj` in Xcode and run it on your phone. With a free Apple ID, reinstall it
every 7 days.

**Android**, 8 or later: download `VPN-Sync-….apk` from the
[newest release](https://github.com/HenryCooper86/vpn-sync/releases/latest) on the phone and open it; Android asks
once to allow installs from the browser or Files. Updates install over it.

**Android TV and Google TV**, 8 or later: `VPN-Sync-…-android-tv.apk`. A TV has no browser of its own: enter the file's
address from the [newest release](https://github.com/HenryCooper86/vpn-sync/releases/latest) in an app such as
Downloader (from the TV's Play Store), or install it from a computer with `adb install`. After that the app updates
itself when you press **Update**.

**Windows**, 10 or later, x64: `VPN-Sync-…-windows-x64.msi`. It isn't signed, so SmartScreen warns: **More info →
Run anyway**.

**Linux** app, x64 or arm64: `VPN-Sync-…-linux-….deb` (Debian, Ubuntu) or `.rpm` (Fedora, RHEL and the like), or
the `.tar.gz` for any other: unpack it and run `vpn-sync-app/vpn-sync-app`. It reads the servers your
`vpn-sync` command already has (**File → This Computer's vpn-sync…**).

The servers come in by a `.vpnsync` file, which the Mac exports (**Settings → Other Devices → Export to Other Devices…**) and
so does this app on a computer (**File → Export to Other Devices…**), or by **Add Server…** with an address and a key.
The server's own tools are installed by this app, by the Mac app, or with `vpn-sync server install`.

**Server**: Ubuntu 22.04 to 26.04, Debian 12 or 13, AlmaLinux, Rocky Linux or CentOS Stream 9 or 10, or
Fedora, with SSH and `sudo`. The app installs what's needed.

**Just looking?** `demo/run-mac-demo.sh` runs the app on made-up servers and leaves your own alone.

## First steps

1. **Add Server…**: its address, SSH user and key.
2. **Set Up…**: keep the VPNs it has, or install new ones.
3. **Add Device**: scan its QR code, or import its file from the Desktop.
4. **Your other devices** (iPhone, iPad, Android, Windows, Linux): on the Mac, **Settings → Other Devices → Export to Other Devices…**, then open the file there with VPN Sync.

## Connecting devices

VPN Sync runs the servers; each device connects with a free app made for that kind of VPN. Send it a
**one-time setup link** (the device's menu, or a Guest Pass): the page shows the app to install and the profile
for the system it's opened on.

| | iPhone, iPad | Android | Mac | Windows, Linux |
|---|---|---|---|---|
| **WireGuard** | [WireGuard](https://www.wireguard.com/install/) | WireGuard | WireGuard | WireGuard |
| **Subscription** (Reality, Hysteria2, Shadowsocks, TUIC) | Streisand, V2Box, Shadowrocket | [Hiddify](https://hiddify.com), V2Box | Hiddify, Streisand, V2Box | Hiddify |
| **AmneziaWG** | [AmneziaWG](https://amnezia.org) | AmneziaWG | AmneziaWG | AmneziaVPN |
| **OpenVPN** | [OpenVPN Connect](https://openvpn.net/client/) | OpenVPN Connect | OpenVPN Connect | OpenVPN Connect, `openvpn` on Linux |

Which to use, TVs, and mainland China's App Store: [the apps page](https://vpnsync.bionicloud.net/apps/).

## Good to know

- **Private:** it talks to your servers over SSH with pinned host keys. No account with us, no
  telemetry. [What else it contacts](docs/guide.md#privacy-and-security)
- **Limits** count OpenVPN, WireGuard, Reality and AmneziaWG data, and Hysteria2, Shadowsocks and TUIC when counting is switched on for the server (a small program on it, about 20 MB of memory). Pause covers all of them.
- **After an IP change,** phones and TVs need their profile again. A static IP or dynamic DNS avoids that.
- **Removing a device** revokes its OpenVPN certificate, which can't be undone. The apps ask first.
- **Something doesn't work?** `vpn-sync doctor` (in the app: **Tools → Check Setup…**) checks this Mac and every server, and says what to fix and how.
- **App, menus or commands:** the Mac app, the menus of `vpn-sync tui` (in English or Chinese) and the command line do the same things. [Where each one is](docs/guide.md#three-ways-in)
- **IKEv2 (IPsec)** is no longer supported. [If your server still runs it](docs/guide.md#ikev2-ipsec)

## Learn more

| | |
|---|---|
| [Guide](docs/guide.md) | Every feature, settings, the Lightsail key and the other clouds' tokens, the command line, how it works |
| [iPhone app](docs/ios-app.md) | Design and security notes |
| [Website](https://vpnsync.bionicloud.net) | Try a toy copy in your browser |

Built on [Nyr](https://github.com/Nyr)'s installers, [Xray](https://github.com/XTLS/Xray-core),
[sing-box](https://github.com/SagerNet/sing-box), [swift-nio-ssh](https://github.com/apple/swift-nio-ssh),
[Lucide](https://lucide.dev) and [ip-location-db](https://github.com/sapics/ip-location-db).
[MIT licence](LICENSE); the software it installs keeps its own.
