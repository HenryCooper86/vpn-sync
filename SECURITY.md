# Security

VPN Sync holds the keys to your servers: SSH keys that can become root, every device's VPN keys, and, if you
add one, a cloud provider's key or token. A flaw here matters, so please tell me before you tell everyone.

## Reporting a flaw

On GitHub, open the repository's **Security** tab and press **Report a vulnerability**. Only you and I see it.
Please don't open a public issue for it.

Say what you found, which version (`vpn-sync version`), and how to see it happen. If you have a fix in mind,
say that too.

I'll answer as soon as I can. When it's fixed, the release notes say what it was and, if you like, who found it.

## Which versions get fixes

The newest release. Older ones don't: updating is the app's **Update** button (or `git pull` and `./install-mac.sh`), then **Update** for each
server's tools.

## What counts

- A way to read or change what's on a server, a Mac, an iPhone, an Android device, a TV or a PC without the key that should be needed: through
  the command, any of the apps, the server tools, a setup link, a subscription address, a device's own page or a
  backup file.
- Something the server tools download and run that isn't checked against a checksum.
- A secret that ends up where it shouldn't: in a process list, a log, a notification, a file others can read.
- A profile, link or page that sends a device somewhere other than your server.

## What doesn't

- The software VPN Sync installs for you (OpenVPN, WireGuard, Xray, sing-box, AdGuard Home and the rest): report
  those to their makers. If VPN Sync sets one of them up in an unsafe way, that is mine.
- What someone can do who already has your SSH key, your unlocked Mac or your unlocked iPhone.
- Hysteria2 and TUIC links say to skip the certificate check, for apps that can't be held to one certificate.
  The guide says which apps can.

[How it keeps things private, and what it contacts](docs/guide.md#privacy-and-security)
