English | [简体中文](README.zh-CN.md)

<p align="center">
  <img src="docs/images/icon.webp" width="96" height="96" alt="VPN Sync">
</p>

<h1 align="center">VPN Sync</h1>

<p align="center">
  <b>See and control your own VPN servers from your Mac, iPhone, iPad, Android phone or TV, or Windows or Linux computer.</b><br>
  OpenVPN, WireGuard and VLESS + Reality. Free and open source.
</p>

<p align="center">
  <a href="#what-you-get">Features</a> ·
  <a href="#install">Install</a> ·
  <a href="#first-steps">First steps</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="docs/guide.md">Guide</a> ·
  <a href="docs/architecture.md">How it works</a> ·
  <a href="https://vpnsync.bionicloud.net">Website</a>
</p>

<p align="center">
  <a href="https://github.com/HenryCooper86/vpn-sync/releases/latest"><img src="https://img.shields.io/github/v/release/HenryCooper86/vpn-sync?label=release" alt="Newest release"></a>
  <a href="https://github.com/HenryCooper86/vpn-sync/actions/workflows/tests.yml"><img src="https://github.com/HenryCooper86/vpn-sync/actions/workflows/tests.yml/badge.svg?branch=main" alt="Tests"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/HenryCooper86/vpn-sync" alt="MIT licence"></a>
</p>

<p align="center">
  <img src="docs/images/hero.jpg" alt="VPN Sync on the Mac and iPhone" width="820">
</p>

A one-command installer gets a VPN running in minutes. After that it's SSH and a text menu: you
can't see who's connected, how much they use, or which profile is out of date. VPN Sync keeps
the install you have, or makes a new one, and puts every server and device in one window.

## What you get

|  |  |
|---|---|
| **See** | Who's online, on which VPN, from where and how fast. Data per device and person by the hour, day and month, with trends and a 24-hour report. |
| **Control** | Add, pause or remove a device on every VPN at once. Limits, a last day, internet hours and a speed cap per device or person, a limit on places at once, and guest passes. |
| **Profiles** | QR codes and files that follow the server's IP. A subscription address and a one-time setup link per device, a VPN that turns itself on away from home, and a choice of which sites use the VPN. |
| **Blocked networks** | Finds out which VPN your network blocks and which one still works. Adds VLESS + Reality, AmneziaWG, Hysteria2, Shadowsocks 2022 or TUIC. |
| **Server care** | Load, alerts, updates, encrypted backups, add-ons such as AdGuard Home and Pocket ID (sign-in with passkeys), privacy switches and a security audit. Reach Home: folders, a printer or a camera at home, through the VPN. |
| **Cloud servers** | Create, start, stop, snapshot and delete on AWS Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud, with the data allowance watched. |
| **Every platform** | Mac, iPhone and iPad, Android, Windows and Linux manage the same servers over SSH, each without the others. On Android, Windows and Linux the app also connects the phone or computer itself, with WireGuard (on Android also AmneziaWG, Reality, Hysteria2, Shadowsocks and OpenVPN). Shortcuts and Siri on the iPhone. |
| **Android TV** | Connects the TV itself, with one button. Your phone or computer sends it the profile. With a PIN it manages your servers too. [How](docs/guide.md#send-to-tv) |
| **Terminal** | The `vpn-sync` command: menus (`vpn-sync tui`), `--json` for scripts, and a small page in your browser (`vpn-sync web`). |

<details>
<summary><b>Only on the Mac</b> (and mostly in the command)</summary>

Creating and deleting cloud servers, snapshots and static IPs, stopping idle servers, add-ons and port hopping, changing ports, IPv6, turning subscriptions on and choosing what they route, restoring and scheduling backups, removing old guest passes by itself, servers that watch each other, renaming and uninstalling a server, notifications and the menu bar.

</details>

Every feature in detail: **[the guide](docs/guide.md)**. How it works inside, from the apps to the servers to a release: **[architecture](docs/architecture.md)**.

## Install

|  | Needs | Get it |
|---|---|---|
| **Mac** | macOS 14 or later, Apple silicon or Intel | `VPN-Sync-….dmg` from the [newest release](https://github.com/HenryCooper86/vpn-sync/releases/latest). It brings the `vpn-sync` command |
| **Only the command** | A Mac, or Linux with bash, python3, OpenSSH and curl | `brew install HenryCooper86/vpn-sync/vpn-sync` on a Mac, `./install-linux.sh` on Linux |
| **iPhone and iPad** | iOS 17 or later | Built with Xcode from `ios/` |
| **Android** | Android 8 or later | `VPN-Sync-….apk` |
| **Android TV, Google TV** | Android 8 or later | `VPN-Sync-…-android-tv.apk` |
| **Windows** | Windows 10 or later, x64 | `VPN-Sync-…-windows-x64.msi` |
| **Linux app** | x64 or arm64 | `.deb`, `.rpm` or `.tar.gz` |
| **Server** | Ubuntu, Debian, AlmaLinux, Rocky Linux, CentOS Stream or Fedora, with SSH and `sudo` | The app installs what's needed |

Every file is in the [newest release](https://github.com/HenryCooper86/vpn-sync/releases/latest), and on the website's [download page](https://vpnsync.bionicloud.net/download/).

<details>
<summary><b>Each platform, step by step</b>: the warning at the first start, checking the download, building it yourself, how the servers get into the other apps</summary>

**Mac**, macOS 14 or later, Apple silicon or Intel. Download `VPN-Sync-….dmg` (or the `.zip`) from the
[newest release](https://github.com/HenryCooper86/vpn-sync/releases/latest), open it and move **VPN Sync** to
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
Run anyway**. To [connect the computer itself](docs/guide.md#the-vpn-on-your-windows-computer), Windows asks for permission once
more, at the first **Connect**, and says the publisher is unknown. So far this was tried only on GitHub's Windows Server.

**Linux** app, x64 or arm64: `VPN-Sync-…-linux-….deb` (Debian, Ubuntu) or `.rpm` (Fedora, RHEL and the like), or
the `.tar.gz` for any other: unpack it and run `vpn-sync-app/vpn-sync-app`. It reads the servers your
`vpn-sync` command already has (**File → This Computer's vpn-sync…**).

The servers come in by a `.vpnsync` file, which the Mac exports (**Settings → Other Devices → Export to Other Devices…**) and
so does this app on a computer (**File → Export to Other Devices…**), or by **Add Server…** with an address and a key.
The server's own tools are installed by this app, by the Mac app, or with `vpn-sync server install`.

**Server**: Ubuntu 22.04 to 26.04, Debian 12 or 13, AlmaLinux, Rocky Linux or CentOS Stream 9 or 10, or
Fedora, with SSH and `sudo`. The app installs what's needed.

**Just looking?** `demo/run-mac-demo.sh` runs the app on made-up servers and leaves your own alone.

</details>

## First steps

1. **Add Server…**: its address, SSH user and key.
2. **Set Up…**: keep the VPNs it has, or install new ones.
3. **Add Device**: scan its QR code, or import its file from the Desktop.
4. **Your other devices** (iPhone, iPad, Android, Windows, Linux): on the Mac, **Settings → Other Devices → Export to Other Devices…**, then open the file there with VPN Sync.

## Screenshots

Every app has the same look, in Dark (shown here on the Mac) and Light: on the Mac, iPhone and iPad, Android,
Windows and Linux.

<sub>All servers, devices and addresses shown are made up.</sub>

### Mac

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-devices.webp" alt="Devices"></td>
    <td width="50%"><img src="docs/images/mac-traffic.webp" alt="Traffic"></td>
  </tr>
  <tr>
    <td align="center"><b>Devices</b>: how each device connects, how fast, and its limit</td>
    <td align="center"><b>Traffic</b>: today, the month, the speed and the data allowance</td>
  </tr>
</table>

<details>
<summary><b>More of the Mac app</b>: activity, all servers, the menu bar, home, sites, two servers, disguise, privacy, the audit, guest pass, add-ons and more</summary>
<br>

<b>See</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-activity.webp" alt="Activity"></td>
    <td width="50%"><img src="docs/images/mac-fleet.webp" alt="All Servers Overview"></td>
  </tr>
  <tr>
    <td align="center"><b>Activity</b>: every connect, disconnect and limit, newest first</td>
    <td align="center"><b>All servers</b>: side by side, and the best one now</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-menubar.webp" alt="Menu bar"></td>
    <td><img src="docs/images/mac-report.webp" alt="The 24-hour report"></td>
  </tr>
  <tr>
    <td align="center"><b>Menu bar</b>: every server at a glance</td>
    <td align="center"><b>24-hour report</b>: connects, drops and why</td>
  </tr>
</table>

<b>Go further</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-home.webp" alt="Reach Home"></td>
    <td width="50%"><img src="docs/images/mac-sites.webp" alt="Choose Sites"></td>
  </tr>
  <tr>
    <td align="center"><b>Reach Home</b>: what's at home, wherever you are</td>
    <td align="center"><b>Choose Sites</b>: which sites use the VPN, for each device</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-two.webp" alt="Two Servers in a Row"></td>
    <td><img src="docs/images/mac-disguise.webp" alt="Stronger Disguise"></td>
  </tr>
  <tr>
    <td align="center"><b>Two Servers in a Row</b>: in through one, out through another</td>
    <td align="center"><b>Stronger Disguise</b>: for networks that block the usual one</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-auto.webp" alt="Connect Automatically"></td>
    <td><img src="docs/images/mac-tv.webp" alt="Send to TV"></td>
  </tr>
  <tr>
    <td align="center"><b>Connect Automatically</b>: when a device's VPN turns on by itself</td>
    <td align="center"><b>Send to TV</b>: a profile to the TV, with nothing to type on it</td>
  </tr>
</table>

<b>Protect</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-privacy.webp" alt="Privacy &amp; Protection"></td>
    <td width="50%"><img src="docs/images/mac-protected.webp" alt="Am I Protected?"></td>
  </tr>
  <tr>
    <td align="center"><b>Privacy &amp; Protection</b>: who can reach whom, and what the server keeps</td>
    <td align="center"><b>Am I Protected?</b> what the internet sees of this Mac</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-audit.webp" alt="Security audit"></td>
    <td><img src="docs/images/mac-check.webp" alt="Check"></td>
  </tr>
  <tr>
    <td align="center"><b>Security audit</b>: what to tighten on the server, and safe hardening</td>
    <td align="center"><b>Check</b>: what a sync would change, before it runs</td>
  </tr>
</table>

<b>Set up</b>

<table>
  <tr>
    <td width="50%"><img src="docs/images/mac-guest.webp" alt="Guest Pass"></td>
    <td width="50%"><img src="docs/images/mac-addons.webp" alt="Add a VPN or service"></td>
  </tr>
  <tr>
    <td align="center"><b>Guest Pass</b>: a visitor's device, its last day, cap and setup link in one go</td>
    <td align="center"><b>Add-ons</b>: more VPNs and services, next to what's there</td>
  </tr>
  <tr>
    <td><img src="docs/images/mac-ports.webp" alt="Change Ports"></td>
    <td><img src="docs/images/mac-people.webp" alt="People"></td>
  </tr>
  <tr>
    <td align="center"><b>Change Ports</b>: profiles and firewall follow</td>
    <td align="center"><b>People</b>: one limit for all of someone's devices</td>
  </tr>
</table>

</details>

### iPhone and iPad

<p align="center">
  <img src="docs/images/iphone-tour.gif" alt="The iPhone app" width="195">
  &nbsp;
  <img src="docs/images/iphone-server.webp" alt="A server on the iPhone" width="195">
  &nbsp;
  <img src="docs/images/iphone-traffic.webp" alt="Traffic on the iPhone" width="195">
  &nbsp;
  <img src="docs/images/iphone-networks.webp" alt="What works on each network" width="195">
</p>

<details>
<summary><b>More of the iPhone app</b>: things at home, which sites use the VPN, a stronger disguise, two servers in a row, a better cover site, sample servers, Am I Protected? and a VPN that turns itself on</summary>
<br>

<p align="center">
  <img src="docs/images/iphone-home.webp" alt="Reach Home" width="195">
  &nbsp;
  <img src="docs/images/iphone-sites.webp" alt="Choose Sites" width="195">
  &nbsp;
  <img src="docs/images/iphone-disguise.webp" alt="Stronger Disguise" width="195">
  &nbsp;
  <img src="docs/images/iphone-two.webp" alt="Two Servers in a Row" width="195">
  <br>
  <sub>Things at home through the VPN, which sites use it, a stronger disguise for AmneziaWG, and two servers in a row</sub>
</p>

<p align="center">
  <img src="docs/images/iphone-cover-site.webp" alt="Finding a better cover site for Reality" width="195">
  &nbsp;
  <img src="docs/images/iphone-sample.webp" alt="Trying the app with sample servers" width="195">
  &nbsp;
  <img src="docs/images/iphone-protected.webp" alt="Am I Protected?" width="195">
  &nbsp;
  <img src="docs/images/iphone-auto.webp" alt="Connect Automatically" width="195">
  <br>
  <sub>A better cover site for Reality, sample servers to look around with before you have one, what the internet sees of this iPhone, and a VPN that turns itself on</sub>
</p>

</details>

### Android, Windows and Linux

<p align="center">
  <img src="docs/images/android-servers.webp" alt="The servers on Android" width="195">
  &nbsp;
  <img src="docs/images/android-server.webp" alt="A server on Android" width="195">
  &nbsp;
  <img src="docs/images/android-devices.webp" alt="Devices on Android" width="195">
  &nbsp;
  <img src="docs/images/android-traffic.webp" alt="Traffic on Android" width="195">
</p>

<p align="center">
  <img src="docs/images/android-connect.webp" alt="Connect with on Android: the six types to choose from" width="195">
  <br>
  <sub><b>Connect with</b>: the phone connects itself, no other app needed, with WireGuard, AmneziaWG, Reality, Hysteria2, Shadowsocks or OpenVPN</sub>
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/images/desktop.webp" alt="The app on Windows and Linux"></td>
    <td width="50%"><img src="docs/images/desktop-device.webp" alt="A device, in dark mode"></td>
  </tr>
  <tr>
    <td align="center"><b>Windows and Linux</b>: the servers beside the one you look at</td>
    <td align="center"><b>A device</b>: its connection, data, profiles and QR codes</td>
  </tr>
</table>

### Android TV and Google TV

<table>
  <tr>
    <td width="50%"><img src="docs/images/tv.webp" alt="VPN Sync on a TV"></td>
    <td width="50%"><img src="docs/images/tv-server.webp" alt="A server on the TV"></td>
  </tr>
  <tr>
    <td align="center"><b>On the TV</b>: one button connects it, and your servers are beside it</td>
    <td align="center"><b>A server on the TV</b>: its load, VPNs, updates and devices, with the remote</td>
  </tr>
</table>

### The website

<p align="center">
  <a href="https://vpnsync.bionicloud.net"><img src="docs/images/site-home.webp" alt="The website's home page" width="820"></a><br>
  <sub><a href="https://vpnsync.bionicloud.net">vpnsync.bionicloud.net</a>, in English and Chinese: downloads, the guide, and which app connects each kind of device</sub>
</p>

<table>
  <tr>
    <td width="50%"><img src="docs/images/site-try.webp" alt="A toy copy of the Mac app on the website"></td>
    <td width="50%"><img src="docs/images/site-providers.webp" alt="Where your server can run, on the website"></td>
  </tr>
  <tr>
    <td align="center"><b>Try it</b>: a toy copy of the Mac app that runs in the page</td>
    <td align="center"><b>Where your server can run</b>: what works at each cloud provider</td>
  </tr>
</table>

<details>
<summary><b>More of the website</b>: what it does, feature by feature</summary>
<br>

<p align="center">
  <img src="docs/images/site-features.webp" alt="What it does, on the website" width="820"><br>
  <sub><b>What it does</b>: each feature in a line or a picture</sub>
</p>

</details>

### The command line

The `vpn-sync` command does what the Mac app does: typed, in scripts, from menus, or on a small page in your browser.

<p align="center">
  <img src="docs/images/cli-online.webp" alt="vpn-sync live" width="820"><br>
  <sub><b><code>vpn-sync live</code></b>: a server's load and who is connected, again every few seconds</sub>
</p>

<details>
<summary><b>More of the command</b>: usage, the setup check, the menus and the page in your browser</summary>
<br>

<p align="center">
  <img src="docs/images/cli-usage.webp" alt="vpn-sync usage" width="820"><br>
  <sub><b><code>vpn-sync usage</code></b>: today and this month for each device, by person, with limits</sub>
</p>

<p align="center">
  <img src="docs/images/cli-doctor.webp" alt="vpn-sync doctor" width="820"><br>
  <sub><b><code>vpn-sync doctor</code></b>: this Mac and every server checked; each line marked <code>!!</code> comes with the command that puts it right</sub>
</p>

<p align="center">
  <img src="docs/images/cli-menu.webp" alt="vpn-sync tui" width="820"><br>
  <sub><b><code>vpn-sync tui</code></b>: the same from menus, in English or Chinese. The command an entry runs is shown before it runs</sub>
</p>

<p align="center">
  <img src="docs/images/cli-web.webp" alt="vpn-sync web" width="820"><br>
  <sub><b><code>vpn-sync web</code></b>: a small page in your browser, on this computer only</sub>
</p>

</details>

### The icon

<p align="center">
  <img src="docs/images/icon-styles.webp" alt="The icon in the Default, Dark, Clear and Tinted styles" width="620"><br>
  <sub><b>The icon</b> in the Default, Dark, Clear and Tinted styles of the iPhone and Mac. With Android's themed icons on, the launcher draws it in its own colour.</sub>
</p>

## Connecting devices

VPN Sync runs the servers; each device connects with a free app made for that kind of VPN. An Android phone or a Windows or Linux
computer with VPN Sync on it needs no other app for WireGuard, and an Android phone needs none for AmneziaWG, Reality,
Hysteria2, Shadowsocks or OpenVPN either:
[**Use the VPN on This Phone**](docs/guide.md#the-vpn-on-your-android-phone),
and **Use the VPN on This Computer** ([Windows](docs/guide.md#the-vpn-on-your-windows-computer),
[Linux](docs/guide.md#the-vpn-on-your-linux-computer)). The Mac and iPhone apps
[can't connect their own device yet](docs/guide.md#the-vpn-on-your-mac-and-iphone). Send any device a
**one-time setup link** (the device's menu, or a Guest Pass): the page shows the app to install and the profile
for the system it's opened on.

| | iPhone, iPad | Android | Mac | Windows, Linux |
|---|---|---|---|---|
| **WireGuard** | [WireGuard](https://www.wireguard.com/install/) | VPN Sync itself, or WireGuard | WireGuard | VPN Sync itself, or WireGuard |
| **Subscription** (Reality, Hysteria2, Shadowsocks, TUIC) | Streisand, V2Box, Shadowrocket | VPN Sync itself (not TUIC), [Hiddify](https://hiddify.com) or V2Box | Hiddify, Streisand, V2Box | Hiddify |
| **AmneziaWG** | [AmneziaWG](https://amnezia.org) | VPN Sync itself, or AmneziaWG | AmneziaWG | AmneziaVPN |
| **OpenVPN** | [OpenVPN Connect](https://openvpn.net/client/) | VPN Sync itself, or OpenVPN Connect | OpenVPN Connect | OpenVPN Connect, `openvpn` on Linux |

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

## In this repository

| Folder | What's in it |
|---|---|
| [`app/`](app), [`shared/`](shared) | The Mac app, and the Swift code it shares with the iPhone app |
| [`ios/`](ios) | The iPhone and iPad app |
| [`multiplatform/`](multiplatform) | The Android, Android TV, Windows and Linux apps (Kotlin, Compose Multiplatform) |
| [`vpn-sync`](vpn-sync) | The command: one bash file |
| [`server/`](server) | The tools the apps install on a server, and the add-ons |
| [`homegate/`](homegate) | The small program behind Reach Home (Go) |
| [`tests/`](tests) | Tests of the command, the apps' shared code and the server tools (in containers) |
| [`docs/`](docs) | The guide, how it works, notes on each app, and these pictures |
| [`demo/`](demo), [`examples/`](examples) | Made-up servers, for looking around and for the pictures, and a sample server entry |
| [`install-mac.sh`](install-mac.sh), [`install-linux.sh`](install-linux.sh) | Build and install from a clone |
| [`packaging/`](packaging), [`.github/`](.github) | Releases: signing, Homebrew, and what GitHub builds and tests |

## Learn more

|  |  |
|---|---|
| [Guide](docs/guide.md) | Every feature, settings, the cloud providers' keys, the command line |
| [How it works](docs/architecture.md) | From the apps to the servers to a release |
| [iPhone app](docs/ios-app.md) | Design and security notes |
| [Android, Windows and Linux app](docs/multiplatform-app.md) | How it's built and what it shares |
| [TV app](docs/tv-app.md) | The app for Android TV and Google TV |
| [Updates](docs/updates.md) | How the apps update themselves |
| [Apple's store and notarizing](docs/apple-release.md) | What a paid Apple developer account would add |
| [Release notes](CHANGELOG.md) | What changed in each version |
| [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) | Building, testing, and reporting a vulnerability |
| [Website](https://vpnsync.bionicloud.net) | Downloads, and a toy copy to try in your browser |

Built on [Nyr](https://github.com/Nyr)'s installers, [Xray](https://github.com/XTLS/Xray-core),
[sing-box](https://github.com/SagerNet/sing-box), [swift-nio-ssh](https://github.com/apple/swift-nio-ssh),
[Lucide](https://lucide.dev) and [ip-location-db](https://github.com/sapics/ip-location-db). What connects a Windows computer is
built on [WireGuard for Windows](https://git.zx2c4.com/wireguard-windows/about/) and [wf](https://github.com/tailscale/wf), and
carries WireGuard's signed driver library `wireguard.dll`, unchanged, under
[its own licence](wintunnel/wireguard-dll-LICENSE.txt), whose text ships beside it, as do
[the licences of what is built into that part](wintunnel/vpn-sync-tunnel-LICENSES.txt).
What would connect a Mac or iPhone, switched off and never run, is built on
[WireGuardKit](https://github.com/WireGuard/wireguard-apple) (MIT; [the licences](apple/WireGuardKit/VPNSyncTunnel-LICENSES.txt)).
The Android apps' VPN connection contains the parts listed in [`androidtunnel/LICENSES.txt`](androidtunnel/LICENSES.txt)
and [`androidopenvpn/LICENSES.txt`](androidopenvpn/LICENSES.txt), shown in the app under Settings → Licences. Most are under
MIT, BSD, Apache and Boost licences, and one header has a Unicode notice. Under the Mozilla Public License 2.0 are
[Xray-core](https://github.com/XTLS/Xray-core), its REALITY code and gopher-luar, used unchanged, and
[openvpn3](https://github.com/OpenVPN/openvpn3), with [one small change](androidopenvpn/patches/openvpn3-nonblocking.patch).
Nothing under the GPL or the LGPL is in them.
VPN Sync itself is under the [MIT licence](LICENSE); the software it installs keeps its own.
