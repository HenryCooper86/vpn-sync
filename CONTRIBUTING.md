# Changing VPN Sync

Fixes and ideas are welcome. For anything bigger than a fix, open an issue first, so we agree on what it should
do before you write it.

## How it's put together

| Where | What |
|---|---|
| `vpn-sync` | The command, in bash, on a Mac and on Linux. The apps and the menus run it |
| `app/` | The Mac app (SwiftUI) |
| `ios/` | The iPhone app (SwiftUI), with its own SSH client |
| `shared/` | Swift the Mac and iPhone apps use |
| `apple/` | What would connect the Mac and the iPhone by WireGuard: built only with `VPNSYNC_TUNNEL`, compiled but never run ([why](docs/apple-release.md#the-day-you-have-the-account-the-vpn-on-this-mac-and-iphone)) |
| `multiplatform/` | The Android, Windows and Linux app and the Android TV app (Kotlin, Compose Multiplatform), with its own SSH client |
| `androidtunnel/` | The library that connects the Android phone's and TV's apps (Go and a little C): WireGuard's code, AmneziaWG's and parts of Xray ([more](androidtunnel/README.md)) |
| `androidopenvpn/` | The second library of those apps (C++): OpenVPN's client core, openvpn3, with OpenSSL ([more](androidopenvpn/README.md)) |
| `homegate/` | The Go program that lets a Mac be the one at home for Reach Home |
| `wintunnel/` | The Go program that connects the Windows app's computer: a service that runs as SYSTEM, and its commands |
| `server/` | What's installed on a server: `install.sh`, the tools in `bin/`, one script per add-on |
| `packaging/` | The Homebrew formula and cask, and the script that signs a release |
| `tests/` | Tests for all of it |

[More in the guide](docs/guide.md#how-it-works)

## Three ways in stay level

The Mac app, the menus of `vpn-sync tui` and the command line do the same things, and tests keep it so. A new
command or option needs:

- its lines in the help at the top of `vpn-sync`, and in the zsh completion
- an entry in the menus, with its Chinese text
- a place in the Mac app, or a line in `tests/test_cli.py` that says why it has none
- for a new button, menu or sheet in the app: its line in `tests/app-buttons.txt`
- a Chinese translation for every text the apps show (`shared/Localizable.xcstrings`)
- its place in `docs/guide.md` and `docs/guide.zh-CN.md`

## Linux stays level too

The command runs on Linux as well as on a Mac (`install-linux.sh`). What differs between them is in one part near the top of
`vpn-sync` (`IS_MAC`, `IS_LINUX` and the helpers after them: `kc_*` for secrets, `pref_*` for settings, `clip_copy`, `open_path`,
`desktop_notify`, `file_mode`, `sha256_of`, `json_get`…). A command calls a helper and never asks which system it is on. A new
program that only a Mac has needs a helper with a Linux side, or a line that says "that needs the Mac app". The `linux` job
of `.github/workflows/tests.yml` runs `tests/test_cli.py` and `tests/test_install_linux.sh` on Linux.

## Running the tests

```bash
python3 tests/test_cli.py          # the command, with stand-ins for ssh, aws and the Keychain (about 5 minutes); on Linux too
tests/test_install_linux.sh        # install-linux.sh, into a temporary home
tests/test_shared.sh               # what the Mac and iPhone apps share
tests/test_ios.sh                  # the iPhone app's own logic
tests/test_mac_sources.sh          # the Mac app's sources
tests/test_tunnel.sh               # what connects the Mac and iPhone (VPNSYNC_TUNNEL), against a made-up system
tests/test_sign_release.sh         # packaging/sign-release.sh, with stand-ins for gh and apksigner and a throwaway key
tests/server/test_tools.sh         # the server tools, in a container (needs Docker)
tests/server/test_link.sh          # what connects the Linux app's computer, with NetworkManager and without, in containers too (6 minutes)
tests/test_vpn_usage.sh; tests/test_vpn_status.sh    # counting and the live list, in a container too
for t in version docs vpn_report vpn_notify subserve sbcount webpanel; do python3 tests/test_$t.py; done
(cd multiplatform && ./gradlew :shared:desktopTest)  # the Android, TV, Windows and Linux apps' logic and screens
(cd homegate && go vet . && go test ./...)           # the Go helper for Reach Home
(cd wintunnel && go test ./...)                      # what connects the Windows computer: what needs no Windows
(cd androidtunnel && go vet ./... && go test ./...)  # what connects the Android apps (with a JDK in JAVA_HOME also from Java)
androidopenvpn/check/tun.sh                          # which routes and name servers their OpenVPN library makes (a C++ compiler)
```

The Android apps need two libraries built before they are packaged (compiling and testing the Kotlin needs neither):
`androidtunnel/build.sh` (Go and Android's NDK 29.0.14206865) and `androidopenvpn/build.sh` (the same NDK, Android's
CMake 3.31.5, and curl, perl, make and patch; it downloads openvpn3, OpenSSL and Asio, each checked against its
SHA-256). After a build, `androidopenvpn/check/library.sh` looks at what was made and `check/notices.py` compares the
licences with what was compiled in.
Their licences are in `androidtunnel/LICENSES.txt` and `androidopenvpn/LICENSES.txt`; for the first, a test fails when
what is compiled in and that file differ.

Each file says at its top what it covers and how it runs. The ones that download real software
(`tests/server/test_reality.sh` and others) take longer and need the network. `tests/test_app_buttons.py`
presses the Mac app's own controls on your desktop: leave it to GitHub unless you're working on it.

A pull request runs all of them on GitHub. `main` takes pull requests only, and only with the `server`, `mac` and
`mac-controls` checks passing; keep the others green too.

## Style

- Plain words, in the code's comments and in what people read. Say what a thing does and why.
- Bash with tabs. Swift that the oldest Xcode 26 still builds (`tests/OlderXcode.swift` says what that rules out).
- No new dependencies without a reason: the server tools run on bash, python3 and what the system has.
- What runs as root on someone's server fails before it changes anything, or puts things back.
- Nothing is downloaded and run without a checksum.

## Apple's store and notarizing

`ios/store/` (the App Store upload, its texts and pictures) and `app/notarize.sh` (the Mac app, notarized) are for when there
is a paid Apple Developer account, and change nothing without one. What to do, in order: [docs/apple-release.md](docs/apple-release.md).
Nothing of the account (team ID, keys) goes in the repository; `ios/Local.xcconfig` stays your own.

## Security

Not in an issue, please: see [SECURITY.md](SECURITY.md).
