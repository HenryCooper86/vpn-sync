# Changing VPN Sync

Fixes and ideas are welcome. For anything bigger than a fix, open an issue first, so we agree on what it should
do before you write it.

## How it's put together

| Where | What |
|---|---|
| `vpn-sync` | The Mac command, in bash. The apps and the menus run it |
| `app/` | The Mac app (SwiftUI) |
| `ios/` | The iPhone app (SwiftUI), with its own SSH client |
| `shared/` | Swift both apps use |
| `server/` | What's installed on a server: `install.sh`, the tools in `bin/`, one script per add-on |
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

## Running the tests

```bash
python3 tests/test_cli.py          # the command, with stand-ins for ssh, aws and the Keychain (about 5 minutes)
tests/test_shared.sh               # what both apps share
tests/test_ios.sh                  # the iPhone app's own logic
tests/test_mac_sources.sh          # the Mac app's sources
tests/server/test_tools.sh         # the server tools, in a container (needs Docker)
for t in version docs vpn_report vpn_notify subserve sbcount; do python3 tests/test_$t.py; done
```

Each file says at its top what it covers and how it runs. The ones that download real software
(`tests/server/test_reality.sh` and others) take longer and need the network. `tests/test_app_buttons.py`
presses the Mac app's own controls on your desktop: leave it to GitHub unless you're working on it.

A pull request runs all of them on GitHub. `main` takes pull requests only, and only with the tests passing.

## Style

- Plain words, in the code's comments and in what people read. Say what a thing does and why.
- Bash with tabs. Swift that the oldest Xcode 26 still builds (`tests/OlderXcode.swift` says what that rules out).
- No new dependencies without a reason: the server tools run on bash, python3 and what the system has.
- What runs as root on someone's server fails before it changes anything, or puts things back.
- Nothing is downloaded and run without a checksum.

## Security

Not in an issue, please: see [SECURITY.md](SECURITY.md).
