English | [简体中文](guide.zh-CN.md)

# VPN Sync guide

[See](#see) · [Control](#control) · [Profiles](#profiles-and-ip-changes) ·
[Blocked networks](#blocked-networks) · [Add-ons](#add-ons) · [Subscriptions](#subscriptions) ·
[Backup](#backup-and-migration) · [Lightsail](#aws-lightsail) · [Hetzner, DigitalOcean, Vultr and others](#hetzner-digitalocean-and-vultr) ·
[The VPN on your Android phone](#the-vpn-on-your-android-phone) · [The VPN on your Linux computer](#the-vpn-on-your-linux-computer) · [The VPN on your Windows computer](#the-vpn-on-your-windows-computer) · [The VPN on your Mac and iPhone](#the-vpn-on-your-mac-and-iphone) · [iPhone and iPad](#iphone-and-ipad) · [Settings](#settings) ·
[Command line](#command-line) · [Three ways in](#three-ways-in) · [How it works](#how-it-works) · [Privacy](#privacy-and-security) ·
[Limits](#limits-worth-knowing)

## See

- **All servers:** switch between them (on the Mac they are in the window's title bar: a pill each, or one menu
  when the window is narrow), or see all of them in the menu bar. A server behind a
  firewall is reached through another one over a private network. The menu bar panel wraps its port chips onto
  more lines when a server has many, and lists this Mac's own VPNs from System Settings with a button to connect
  them. To see every server side by side, see [Every server at once](#every-server-at-once).
- **Live view:** who's connected, on which VPN, from which country and port, since when and how
  fast, with a log and a notification for each connect (and each disconnect, if you turn those on in
  [Settings](#settings)). It shows OpenVPN and WireGuard. Devices on Reality and the add-ons aren't in it: their data is
  in **Usage**, and those on Reality are in the 24-hour report. In a wide Mac window the log is a column at the right of the devices; in a narrower
  one it is the **Activity** tab.
- **Traffic:** speed over time, data per device and protocol, and the server's traffic per day.
  - The data circle shows **Today**, **Month** or **Live**. A slice named **Other** appears when the server's
    network card moved clearly more than the VPNs counted: the server's own updates, other services, add-ons
    that aren't counted.
  - Click a device under **By device** to see only its speed. **Usage** can be shown per person.
  - **Link quality:** how many packets the server had to send again in the last 15 minutes, how long it takes to
    answer from here, and which VPNs are blocked on this network, with **Change Ports…** next to it.
  - **Traffic by hour** for today, with the busiest hour named.
  - The daily chart splits data in and out, and draws the pace the month is on against the data allowance. CPU
    and memory have small charts of the last minutes.
  - **Trends:** this month against the same days of last month, what it comes to at the pace of the last days, every
    day of the last half year as a calendar, how much each weekday usually takes, and each month with who used the
    most. For all devices, one person or one device; with a monthly limit it says around which day that is used up.
    It comes from the days the server has kept (about a year), so a new server has little to say at first.
  - **Export CSV…** and **Export JSON…** on the Mac, **Share CSV** on the iPhone and iPad: each device's data
    today and this month, today's hours and the server's last 30 days.
- **Server health:** CPU, memory, disk and load. An alert when memory or disk passes 90%.
- **Upkeep** (Traffic tab): whether the server wants a restart, its pending security updates, and newer
  versions of Xray and sing-box. **Update** downloads the new one, checks it against its checksum, tests your
  settings with it, and goes back to the old one if a VPN doesn't come up. Nothing updates by itself. It also says
  when the server's own tools are older than the app; **Update** there replaces them and leaves the VPNs as they are.
  **Install Now…** next to the security updates (**Install…** on the iPhone, `vpn-sync update <server> security`)
  has the server fetch and install them right away, instead of waiting for the Security updates add-on's daily
  run: nothing else is upgraded and the server isn't rebooted, though a service that gets an update may restart.
- **Networks** (24-hour report): what worked on each network in the last 7 days. A VPN that connects and
  goes silent within 5 minutes, most times, is named as probably blocked there, with what works instead.
  Only networks are kept (203.0.113.0). Reality is said to work once a connection lasted 5 minutes, and never to be
  cut: it doesn't show why it went quiet. Of the add-ons only AmneziaWG is recorded.
- **A device that moved off a VPN** (24-hour report, and an alert when alerts are on): it connected over one VPN on
  at least 3 of the 6 days before the last 24 hours, not at all in the last 24, and did over another. That VPN may be
  blocked where the device is now; if other devices move off it too, give them another one. Told once a week per
  device and VPN.
- **Speed test:** latency, download and upload over your network, and through the VPN you're on.
- **24-hour report** (Activity → **24-Hour Report…**, or **Last 24 Hours…** in a device's menu): when
  each device was connected, how often it dropped and why, refused certificates, VPN and server
  faults, and VPN ports that didn't answer from your Mac's network. Each device gets a verdict:
  good, unstable, problem, paused or not connected.
  - The server records it every minute, also while the apps are closed, and keeps 7 days.
  - A device stuck reconnecting is named as a problem, with whether others near it stayed connected.
  - A dropped OpenVPN connection often says why. WireGuard never does: a device counts as gone 3
    minutes after its last handshake; nor does AmneziaWG. Reality only shows while it's in use, so a phone doing
    nothing isn't a drop. The other add-ons only show whether they were running.
  - A device that a network blocks never reaches the server, so the server can't see that. "Probably
    blocked" comes from the app's own checks (Mac, iPhone, iPad, Android, Windows or Linux), on the network it was on.

### Every server at once

**All Servers Overview…** (**Tools**, ⇧⌘A, or the button in **Manage servers**) shows each server's
devices online, speed, CPU and memory, data allowance, and which ports answer from here.

- **Best Server Now** tries them all and offers to switch to the fastest one that isn't blocked. On the iPhone and
  iPad the server list shows the total speed, how long each server takes to answer, and a "Best right now" line.
- The command line has both: `vpn-sync overview` lists every server (devices online, CPU and memory, today's traffic,
  the month's data allowance and the handshakes of `vpn-sync reach`) and marks the best one; `vpn-sync best` prints
  only that one, by the same rule as **Best Server Now**: it answers from this network, a VPN port answers, the
  fewest ports are blocked (a VPN you stopped on purpose isn't blocked), the quickest, then the name. Both take
  `--json`; `best` ends with exit status 1 when no server answers. They need the Mac app's handshakes, as `reach`
  does; `vpn-sync overview --no-reach` doesn't, and has no best server. The list shows today's traffic where the app
  shows the speed it sees live.
- **Multi-Server Links…** (**Tools**) puts one device's Reality, Hysteria2, Shadowsocks and TUIC links from every
  server in one list to paste, each named after its server, or into one server's subscription.
- **Idle auto-stop** is off unless you choose 2, 4, 8 or 24 hours in the overview. After that long with no device
  on any VPN and no traffic, it stops a cloud server other than the one you have chosen. The VPN ports stay open, so
  a start brings everything back. It saves no money: see [Limits](#limits-worth-knowing). `vpn-sync idle` does the
  same from a terminal or a timer: see [Idle auto-stop on the command line](#idle-auto-stop-on-the-command-line).

### Am I protected?

**Tools → Am I Protected?** on the Mac, the shield at the top of the iPhone's list of servers, and **Am I Protected?**
above the servers in the other apps look at the device you hold and give one answer:

- **Your address:** public services (1.1.1.1 and checkip.amazonaws.com; for IPv6, Cloudflare and api6.ipify.org) say which
  address they see. It should be one of your servers'.
- **Site names:** the DNS servers this device asks should be reached through the VPN. If one is your router, the network
  you are on can see which sites you open.
- **Around the VPN:** sites that the VPN's profile sends directly (China Direct does), IPv6 that leaves by another way, or a VPN app that only sets a proxy, which some programs don't use.

With no VPN on, a device on the server's own network, or behind a router that uses the VPN, shows the server's address too:
the answer says so. For a leak, **Fix** lists what to do. The services get a plain request, with nothing in it about you or your servers. The
check looks at how the device is set up now; it can't tell what a browser with a DNS setting of its own does.

## Control

- **Devices:** add or remove one or many, on every VPN at once. Names are checked first.
- **Usage limits:** a daily or monthly limit per device that alerts at 80% and 100%, or also pauses
  it. Pause by hand too: the device stays connected, and nothing is revoked. A pause can end by itself when the
  next month begins (`vpn-sync pause <server> <device> --until-next-month`). On the Mac a wide window has
  **Pause** and **Limit** on each device's row; both are in the device's ⋯ menu at any width.
- **Overage guard** (in the data allowance card, or `vpn-sync guard <server> on`; off by default): at 95% of the
  provider's monthly allowance it pauses every device you haven't pinned, until the next month starts. The server does
  this by itself, also while the Mac is off: it counts what goes through its own network interface, and the Mac passes
  on the provider's number when it reads it. No key of the provider's is on the server. A device you resume stays
  resumed that month. The provider's month goes by UTC and yours by your own clock, so the pause ends when both have
  begun. Pin your own devices first. It needs the server tools of 1.12.0; on older ones the Mac app does it while it runs.
- **Last day:** the last day a device has internet, for a guest or a trial. After it the device is
  paused on every VPN until you change the day; nothing is revoked, and its profiles stay the same.
- **People:** give devices to a person. They count together for one limit and one last day, and pause with
  one button. A device keeps its own limits too.
- **Labels:** a name of your own for a device. Its real name and its profiles stay.
- **Speed cap:** the most a device gets, down and up, on WireGuard and OpenVPN.
- **Internet hours:** when a device has internet, up to 7 times a week. Outside them it's paused, and back by
  itself. **Resume** gives it internet until its next hours begin.
- **Places at once** and **Devices at once:** how many places may use a device's VPN at the same time, or how many of a
  person's devices may be in use, against a shared link. See [below](#places-at-once).
- **Replace Keys:** for a lost phone. The old profile stops working on every VPN at once, as do its
  subscription address and setup link; the limit, person, label and the rest stay.
- **Lost Device — Revoke & Re-issue…** (right-click a device on the Mac; the device's menu on the iPhone and
  iPad): the same, in one step, with a new subscription address and a new setup link for the replacement device.
  The lost one is cut off at once, for good.
- **Services:** start, stop or restart each VPN, or reboot the server. Each asks first.
- **Ports:** move OpenVPN, WireGuard or Reality to another port. The server, its firewall, every profile and
  the cloud's firewall (Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud or Huawei Cloud) change together.
- **A second OpenVPN port:** for example UDP 1194 next to TCP 443. New profiles list both, so a
  client can try the second when the first doesn't answer. Older profiles keep working.
- **Alerts from the server** (Settings → Alerts): each server can message you by itself through ntfy,
  Telegram or a webhook, also while your Mac, iPhone and iPad are off: a VPN that failed or works again, a
  restart, a new IP, a dynamic DNS name that couldn't be moved to a new IP, or a name of your own that no longer
  leads to the server, memory or disk over 90%, devices at 80% and 100% of a limit, or at their last day, a device
  that moved from one VPN to another (the first may be blocked where it is), and subscriptions that
  stopped or whose certificate isn't renewed, and a device in use from more places than its limit or a person with more
  devices in use than theirs: "pixel-8 is in use from 3 places at once. Its limit is 2." or "Alex has 3 devices in use at
  once. The limit is 2.", with "It's paused for at least an hour." or "It's paused until midnight at the earliest."
  ("They're paused…" for a person) when it was paused. Each is sent once a day for each device or person, and once more
  when a second pause lasts until midnight; a pause that goes on the next day isn't told again. The Mac app, with limit alerts on, also notifies once a day: for a device over its
  limit or paused for it, and for a person when their devices are paused. Off until you set it up.
  A server that hangs or loses its network can't say so itself, so a server can **watch** another (a checkbox
  per server, "Also tell me when … stops answering", or `vpn-sync alerts <server> watch <other>`): every minute
  it knocks on the other's SSH port, and tells you through its own alerts when there was no answer 3 times in a
  row, and when there is one again. A server on a private network is watched by the one it's reached through.
  A **heartbeat** (`vpn-sync alerts <server> heartbeat <https address>`) has the server fetch an address every
  5 minutes, for a service like healthchecks.io or an Uptime Kuma push monitor that tells you when the pings
  stop; it works without alerts being set up. `vpn-sync doctor` notices a watch at an address that is out of
  date, and when servers with alerts don't watch each other.

### Places at once

A profile or a link that was passed on works for anyone who has it. **Places at once** limits how many places may use a
device's VPN at the same time, from 1 to 20. For a person, **Devices at once** limits how many of their devices may be
in use at the same time; a device in use from two places counts as two. One that is connected counts, even when nobody is
using it: many WireGuard profiles keep the connection alive by themselves. So a person can stay paused until the VPN is
turned off on one of their devices.

A **place** is a network, not an address: IPv4 addresses that begin with the same two numbers are one place, and IPv6
addresses with the same first two groups. A device that has both IPv4 and IPv6 counts once: the larger of the two is used.
So people behind one router are one place, and a phone that moves from Wi-Fi to mobile data isn't two. One that keeps
switching back and forth can look like two, which is why the number starts at 2. The server watches what is really sent
and takes 10 to 40 minutes to be sure. A device in use from two places or more says so on its row and its page, with
their networks, also when it has no limit, and the 24-hour report says from up to how many places at once it was in
use.

Where to set it:

| | For a device | For a person |
|---|---|---|
| Mac | the device's **…** menu → **Places at Once…** | **People…** → the person's **…** menu → **Devices at Once…** |
| iPhone and iPad | the device's page → **Name and rules** → **Places at once** | the person's page → **Devices at Once…** |
| Android, Windows, Linux | the device's page → **Name and rules** → **Places at once** | the person's page → **Devices at Once…** |
| Android TV | the device's page → **Manage This Device…** → **Places at once** | **Manage This Server…** → **People** → the person → **Devices at Once…** |
| Command | `vpn-sync places <server> <device> [N \| none] [--action alert\|pause]` | `vpn-sync person <server> places <person> N \| none [--action alert\|pause]` |

`vpn-sync places <server> <device>` without a number says what is set and how many places it's in use from now. Without
`--action`, another number leaves what happens as it was; a new limit only tells you.

When there are more, it either only tells you (**Only tell me**, the default) or pauses (**Pause it**, or for a person
**Pause their devices**, which pauses all of them):

- A pause lasts at least an hour. A second one the same day lasts until midnight at the earliest.
- It ends by itself. On WireGuard and OpenVPN, where a paused device stays connected, the server still sees it, so the
  pause stays on while it's connected from too many places, or while too many of a person's devices are still switched
  on: turn the VPN off where you don't need it. A paused device is taken out of AmneziaWG, Reality and the other add-on
  VPNs, and can't be seen there, so for those only the time counts.
- A device that is paused for another reason (by hand, a data limit, its last day, its internet hours) keeps that
  reason, and doesn't count towards its person's number.
- Raising the limit to what was seen, removing it or changing it to **Only tell me** lifts the pause at once.
  Changing the limit starts the day's count of pauses again.
- **Resume** gives the device (or the person's devices) internet, and this rule leaves them alone until midnight.

The device's own page says why it's paused. The server does all this by itself, also while every app is closed; it
needs the server tools of 1.23.0.

### Guest passes

**Guest Pass** makes a device for a visitor in one go. On the Mac it is in the devices' **…** menu, on the iPhone
and iPad in the server's **…** menu, and Siri and Shortcuts have **Create Guest Pass** (it asks first).

- It asks for a last day (today, 3, 7 or 30 days) and, if you want one, a monthly data cap (5 to 50 GB; the device
  pauses there). The device is named `guest-1`, `guest-2` and so on.
- It gives a one-time setup link with its QR code, which works for 24 hours. Without subscriptions it shows the
  WireGuard QR code instead.
- **Remove guests by themselves** (**Tools → Privacy & Protection… → Security**, or `vpn-sync guest-cleanup <server>
  status|off|DAYS`): a guest is removed some days after its last day (3, 7 or 30 in the app). It is off by
  default. Only devices made as a Guest Pass are ever removed, never one you named `guest-…` yourself. To mark a
  device you made by hand, run `vpn-sync guest <server> <device>`; `--clear` takes the mark off.
- **On the command line,** `vpn-sync guest-pass <server> [device] [--days N] [--limit SIZE] [--cap MBIT] [--label TEXT]`
  does it in one step: it makes the device (`guest-1`, `guest-2`… unless you name it), marks it as a guest pass,
  sets its last day (7 days from today unless `--days` says; `--days 0` is today), and, if asked, a monthly data limit
  that pauses it (`--limit 5GB`), a top speed (`--cap 20`, in Mbit/s) and a label. It then says where the profiles
  and QR codes are, and gives the setup link when subscriptions are on. If a step fails it says what was done and the
  commands to finish by hand; nothing is undone. `--json` prints it as one document.

### Privacy

**Privacy & Protection…** (**Tools** on the Mac; **Privacy** under **Server care** on the iPhone; **Privacy &
Protection** under **Server care** in the other apps; or `vpn-sync privacy <server>`) has four switches for a server.
Each works on its own, takes a few seconds, and leaves devices connected with the profiles they have.

- **Keep devices apart:** without it, devices on the VPN can reach each other, also from one VPN to another. With it a
  guest's phone can't open your computer's shared folders. **Allow it between one person's devices** (on by default)
  leaves out devices that have the same [person](#control). `vpn-sync privacy <server> apart on|off
  [--same-person on|off]`.
- **Encrypted DNS:** the server looks names up for its devices, over TLS, at Quad9, Cloudflare, Mullvad or AliDNS (the
  one that works inside China), whatever DNS server a profile names. The server's own network and its provider then
  don't see which sites are asked for. The DNS provider you choose does. While AdGuard Home runs on the server, it
  does the looking up, for every VPN, and its panel sets where it asks (its own limit of 20 questions a second is lifted once; with a limit
  you set yourself, Reality and the add-ons don't go through it); the app says so when that isn't encrypted.
  Turning this on or off restarts Hysteria2, Shadowsocks and TUIC once, for a second or two. `vpn-sync privacy <server> dns quad9|cloudflare|mullvad|alidns|off`.
- **Keep fewer logs:** the system's journal on the server, which says when devices connected and from where, is deleted
  after 1 to 30 days; what is older goes at once and can't be brought back. The VPNs' lines also leave the text files
  in `/var/log`. Your own SSH logins stay in the system's login log. What VPN Sync keeps itself, the data used and
  the connection report, stays as it is. `vpn-sync privacy <server> logs DAYS|off`.
- **Hide the server's internals:** cloud providers answer questions about a server at an address that only the server
  can reach, sometimes with keys in the answer. Devices on the VPN could ask there too; with this they can't.
  `vpn-sync privacy <server> internals on|off`.

A server that is set up with these tools has the first and the last from the start. One that was there before changes only
when you turn a switch on. `vpn-sync privacy <server> off` turns all four off. A backup has them in it.

### Reach Home

**Reach Home…** (**Tools** on the Mac; **Reach Home** under **Server care** in the other apps; or `vpn-sync at-home
<server>`) lets your devices open what is at your home while you're away: shared folders, a printer, a camera, a media
player. Something at home that is always on calls the server, so nothing has to be opened on the home router, and it works
where the internet provider gives you no address of your own.

- **Set it up** with one of three things that stay at home: a Raspberry Pi or another Linux computer (you get one command
  to paste there), the Mac you're using (VPN Sync does it, without a password, while you're logged in), or a router that takes WireGuard settings.
- **Choose what is shared.** The app looks around at home and lists what it finds, each with a switch. Nothing is shared
  until you turn it on. What is shared gets a name, such as `nas.home`, and an **Open** button where the app knows how.
- **Choose who gets in:** devices, or all of a person's. Nobody can until you name them. Home can't call the server or
  your devices.
- It works over WireGuard, OpenVPN and AmneziaWG. Reality and the add-ons that are programs can't tell the server whose
  connection it is, so home stays closed to them.
- The server needs one more UDP port (51822, or the next free one). VPN Sync opens it in the provider's firewall where it
  can; elsewhere the app says which one.
- **When a name isn't found:** Android's **Private DNS** and a browser's own "secure DNS" ask somebody else, who doesn't
  know your `.home` names. Turn them off for that, or use the address the app shows.
- A [China-direct](#profiles-and-ip-changes) WireGuard profile made before Reach Home was set up doesn't lead home; VPN Sync on the Mac makes
  it again when it learns of the home, and the device needs the new one.
- **Turn Off Reach Home…** removes home's keys from the server. What was set up at home then has nothing to call.

### Two servers in a row

**Two Servers in a Row…**, in a device's menu (or `vpn-sync two-servers <server> on DEVICE OTHER_SERVER`), sends a device in
through one of your servers and out through another. The first server knows the device's address and can't see which sites
it opens; the second sees the sites and only the first server's address. Sites see the second one.

- It goes over WireGuard. The device needs its new profile or QR code once.
- The first server passes sealed packets on and has no key to open them. It uses one more UDP port for each second server
  (51841 and up), which VPN Sync opens in the provider's firewall where it can.
- Choose a second server in another country: with both in the same one, sites still see that country. The Mac app says so.
- It costs some speed, as everything travels further, and the data counts on both servers.
- Pausing a device or giving it a limit works on each server by itself: do it on the second one to stop this connection.
- The device on the second server is made for this, and removed when you turn it off. One that was there already stays.
- Removing the device from the first server, or replacing its keys there, does the same on the second one. If that one can't be
  reached, you're told: its keys there still work until you do it. After a guest pass that ended by itself,
  `vpn-sync two-servers <server>` shows what's left on the second one, and `off <device>` clears it.

### Send to TV

VPN Sync for Android TV and Google TV ([how to install it](../README.md#install)) connects the TV itself, with
WireGuard, AmneziaWG, Reality, Hysteria2, Shadowsocks or OpenVPN. A device's profile gets there without typing a key
with the remote:

1. On the TV, open VPN Sync and choose **Add from Phone or Computer**. It shows an address, a code and a QR code.
2. On an iPhone or an Android phone that has VPN Sync, scan the QR code with the camera, choose the device and press
   **Send**. Or choose **Send to TV…** for the device (in its **…** menu on the Mac, Windows and Linux; with its profiles
   on a phone) and type the address and the code. In a terminal: `vpn-sync to-tv <server> <device>`.
3. On the TV, press **Connect**. The first time, Android asks there whether VPN Sync may set up a VPN.

- Give the TV a device of its own: two can't use one profile at the same time.
- Both must be on the same network, and any other VPN app on the TV must be off while you send: Android keeps the profile
  from arriving otherwise. An iPhone asks once whether VPN Sync may use the local network.
- The profile goes straight to the TV, encrypted with the code. A code works once, for 10 minutes.
- **Other types:** the Android, Windows and Linux app can also send AmneziaWG (with the standard or the stronger
  disguise), Reality, Hysteria2, Shadowsocks and OpenVPN ([which to choose](#the-vpn-on-your-android-phone)). When the
  device has more than one type, choose under **Connect with** before you send. The Mac app, the command and the iPhone
  send WireGuard for now. A TV with an older VPN Sync answers that it is too old: update it there first. TUIC still
  needs its own app.
- A TV that was sent more than one type for a server has a **Connect with** row to choose between them, and shows the
  server "as" the device, "with AmneziaWG" for example, when the type isn't WireGuard.
- The TV connects with the type of the first profile it gets for a server. After that you switch it on the TV: sending a
  profile again, from the Mac for example, refreshes that type and leaves the TV on the one it uses. A WireGuard
  profile with new keys (after **Replace Keys…**, say) also removes the old ones of the other types, if the TV also has
  a WireGuard one for it. If one of those was the type in use, the TV disconnects and says to choose another.
- While the TV is set to another type than WireGuard for a server, a profile for another device of that server is added
  to the list but isn't switched to: choose it under **Connect through**.
- The TV takes only profiles written the way the servers write them. One you edited by hand to add settings is
  refused. So is a Reality, Hysteria2 or Shadowsocks link, or an OpenVPN profile, whose server has an address on a
  home network. One with a name that leads to such an address is taken, but doesn't connect: the TV says that the
  server's name wasn't found. WireGuard and AmneziaWG work for a server at home, with an address or a name.
- **Licences**, the open-source code inside the app's VPN, is on the TV's first screen, or in **Settings** under
  **Manage Servers** once it has servers.
- For a TV that is sold or lost: **Replace Keys…** or **Remove Device…**, as for any device.

#### Your servers on the TV

The TV can also show how your servers are, and do the everyday things: pause and resume a device, restart a VPN, reboot a
server, install its updates (its security updates, newer VPN programs and VPN Sync's own tools on it). **Manage This
Server…** opens everything else the other apps do: adding devices and guests, limits, people, privacy, networks, ports,
server care.

1. On the TV, choose **Add from Phone or Computer**.
2. Send the servers: on the Mac **Settings → Other Devices → Send Servers to TV…**; on a phone, Windows and Linux
   **Settings → Send Servers to TV…**, or scan the TV's QR code and choose **Servers to manage**. In a terminal:
   `vpn-sync to-tv --servers`.
3. On the TV, choose a PIN of 6 digits. From then on **Manage Servers** is on its first screen.

- Anyone with the remote can look: at the servers, the names of the devices and their addresses. Changes and **Manage This
  Server…** ask for the PIN; then it's good until you leave your servers, or for 5 minutes without pressing anything.
  Connect and Disconnect never ask.
- What the other apps copy, share or save is a QR code on the TV: scan it with the device that needs it. An OpenVPN
  profile is a file and has no code; the device's setup link brings it along. Whoever sees the screen can scan the code, too.
- In a text field, **OK** opens the keyboard and **Back** closes it.
- Only on the phone and the computer: adding a server, import and export, backups, and stopping or starting a server at
  its provider.
- After 5 wrong tries the TV waits a minute, and longer after each further one.
- Forgot the PIN? Send the servers again and choose a new one. What you send always takes the place of the servers that are on the TV.
- The TV has the servers' SSH keys then. **Manage Servers → Remove…** takes them off, and needs no PIN. If a TV with servers on it is lost
  or stolen, give those servers new SSH keys.

### Security audit

**Security** (the second tab of **Tools → Privacy & Protection…**, or `vpn-sync audit <server>`) checks SSH password and root logins, fail2ban,
automatic updates, who can read the VPN keys and secrets, how old the keys are, and which TCP ports are open to the
internet. It changes nothing by itself.

It also says when Reality isn't on TCP 443 or looks like one of Apple's sites, and when the kernel has MPTCP on, which
no VPN here needs: through it a flaw of December 2026 (CVE-2026-98432) could give a stranger root on a server with an
older Xray.

**Apply Safe Hardening** (it asks first; `--harden` on the command line) does three things: it makes the files that
hold secrets readable by root alone, it turns MPTCP off in the kernel (what still listened
with it restarts for a moment), and it turns off SSH password logins, but only
when a key login is set up, and then it checks that sshd took the change. It leaves folders, the sing-box add-ons' files (which their group reads),
firewalls, ports and every VPN setting alone. `vpn-sync server uninstall` takes the SSH and the MPTCP setting away again.

## Profiles and IP changes

- **Files:** `.ovpn` and WireGuard `.conf` with a QR code. Reality and add-on VPNs give a link and a
  QR code. They land in `~/Desktop/<server>-<ip>/`.
- **Sync and Check:** the window's title bar has one status button. It says **Up to date**, **Sync needed** or the
  like, and syncs when you click it (⌘R). **Check** compares the server's profiles with your copies and lists what
  a sync would change; it is in the button's right-click menu and in **Tools → Check** (⇧⌘R).
- **A new IP:** the server rewrites its own profiles at boot and every 15 minutes. The Mac pulls
  fresh copies and fixes OpenVPN Connect. With a Lightsail key, it finds the new IP by itself.
- **Dynamic DNS** (**Edit Server…** on the Mac, or `vpn-sync ddns`): profiles and links get a name instead of the
  IP, from [DuckDNS](https://www.duckdns.org), a domain of your own on Cloudflare, or a name of your own at any DNS
  provider (below). With DuckDNS or Cloudflare the server moves the name to its new IP at boot and every 15
  minutes, so after an IP change devices keep working with the profiles they have and nothing needs rewriting.
  Turning either of these on, the server first points the name at itself and waits until a public resolver and
  this server's own both say so; only then does every profile, link, setup page and subscription address get the
  name, all of them or none. (The server's own resolver is asked second. When it says nothing at all, as one does
  that still remembers that the name didn't exist, and the public ones give the server's IP and no other address,
  the server goes by the public ones and says so.) Devices keep working with the profiles they have until the IP changes, and each needs its
  new profile once. **Off** puts the IP back everywhere (each device again needs its profile once) and leaves the
  name where it points. The token stays on the server, readable by root only. If moving the name fails, the server
  tries again every 15 minutes and alerts you once. On some networks in China duckdns.org names don't always
  resolve; a domain of your own is more reliable there.
  - **A name of your own** (**Your own name** in the apps; `vpn-sync ddns <server> own vpn.example.com`): a name
    you keep pointed at the server yourself, at any DNS provider (Lightsail's DNS, Route 53, your registrar,
    anything). There is no token, and the server asks nothing of any DNS provider. First give the name an A record
    for the server's IP: turning it on works only once the name leads to the server, for a public resolver and for
    the server's own (as above). It waits up to 3 minutes; else nothing changes, and it says which record to add.
    Add the record before you turn it on: a resolver that was asked about a name before its record existed can
    remember "no such name" for up to half an hour. After
    that everything gets the name as above, subscriptions get a Let's Encrypt certificate for it, and each device
    needs its new profile once. The difference is that the server never moves the name. At boot and every 15
    minutes it only looks it up. When the name stops leading to the server (the IP changed, or the record was
    changed), the server's alerts say so once, and once more when it leads there again; `vpn-sync doctor`,
    `vpn-sync ddns <server> status` and the apps say so too. You then change the record where you keep your DNS;
    profiles keep the name meanwhile. So it works best with a static IP (on Lightsail, a static IP attached to the
    instance is free and never changes). It has been turned on once with a real name, kept at Cloudflare; a
    changed IP, IPv6 and a restore have only been tried in test containers, with a stand-in for DNS.
- **IPv6** (**Edit Server…** → IPv6 on the Mac, *server* → IPv6 in the menus, or `vpn-sync ipv6`): off by default.
  Turned on, the server finds its public IPv6 address and checks that it is its own and global, every VPN it has
  listens on IPv6 as well (OpenVPN listens on both; WireGuard, AmneziaWG and the sing-box add-ons already did;
  Xray/Reality is changed to listen on all addresses), and its firewall opens the VPN ports for IPv6. On Lightsail,
  VPN Sync opens the same ports in Lightsail's separate IPv6 firewall too, and closes them again with **Off**.
  **Without dynamic DNS**, OpenVPN profiles get the IPv6 address as a second `remote` line, tried after the IPv4
  one, and each device needs its new OpenVPN profile once. WireGuard profiles and the VLESS, Hysteria2, TUIC,
  Shadowsocks and AmneziaWG links hold one address only, so they stay on IPv4. **With dynamic DNS** the name gets
  an IPv6 (AAAA) record next to its IPv4 one, kept up to date, and no profile changes: the name leads to both, so
  every profile and link can use either. With a name of your own the server can't add or remove that record:
  turning IPv6 on says which AAAA record to add (until then devices reach the server over IPv4), and before turning
  IPv6 off, take the record away, or a device that tries IPv6 first can't connect. Turning IPv6 on restarts OpenVPN
  and Xray once, so connected devices reconnect. All or none: if a step fails, everything is put back. **Off**
  undoes all of it: the AAAA record it made is removed, OpenVPN listens as before and the profiles are IPv4 only
  again. A server without a public IPv6 address can't turn it on and keeps working as before. If the server's IPv6
  address changes, it rewrites its profiles (or the AAAA record) by itself every 15 minutes, like it does for IPv4
  (the record of a name of your own you change yourself), and `vpn-sync doctor` says when IPv6 is on but the
  address no longer matches. The provider's firewall must allow IPv6 for the VPN ports; VPN Sync does it on
  Lightsail, elsewhere it's yours to open.
- **China direct** (**Make China-Direct Profiles…** in a device's menu, or `vpn-sync split`): a WireGuard and
  an OpenVPN profile that send most Chinese addresses (about 90%) past the VPN, from the Mac's country table.
  They're files, too big for a QR code, and a sync keeps them current. With the WireGuard one, other private
  networks aren't reached through the VPN, except what you share with [Reach Home](#reach-home).
- **One address per device:** see [Subscriptions](#subscriptions).

## Blocked networks

- **Blocking alerts:** every few minutes, and when your network changes, the Mac sends a real
  handshake to each VPN port over Wi-Fi or Ethernet, not through the VPN. If a port is silent while
  others on that server answer, it tells you which is probably blocked and which works. The iPhone, Android,
  Windows and Linux apps check when you open a server. Hysteria2 and TUIC can't be checked this way.
- **VLESS + Reality:** looks like a visit to an ordinary HTTPS site, which makes it hard to block. Xray is
  downloaded from its release and checked against its checksum. Use it with V2Box, Streisand,
  FoXray or Shadowrocket, and keep that app up to date: since version 26.9.8 Xray takes only the newer key exchange
  (X25519MLKEM768), so an app with sing-box older than 1.14.5 inside gets no answer. **Change Ports…** also has the site it looks like, and XHTTP: a second link for every device,
  over HTTP requests instead of one long connection, for networks that cut the first (TCP 8448). Not every app knows
  XHTTP; a Clash profile leaves it out. **Find a Better Site…** (next to the site) tries about twenty big sites from
  the server and lists them, quickest first: a good one answers with TLS 1.3, HTTP/2, a valid certificate and an X25519
  key exchange, and one near the server's datacenter is quickest. Choosing one restarts Reality and every device's link
  changes (subscriptions follow by themselves). Apple's sites are no longer offered: Xray's makers warn that servers
  looking like them are blocked much more easily. On the iPhone, iPad and Android, Windows and Linux app it is in the
  server's **Ports** card, under **Reality's Cover Site**.
- **Reality belongs on TCP 443**, where ordinary HTTPS sites are; on another port a server is blocked much more easily.
  New servers get it there, with OpenVPN on UDP 1194. A server set up before 1.12.0 keeps what it has (often OpenVPN on
  TCP 443 and Reality on 8443), as changing it needs new profiles on every device. To change it: **Change Ports…**, OpenVPN
  to UDP 1194 first, then Reality to 443, or `vpn-sync ports set <server> openvpn 1194 udp` and `vpn-sync ports set
  <server> reality 443`. Keep OpenVPN on TCP 443 if a network you use lets nothing else through.
- **A second SSH port** (**Edit Server…** on the Mac, the server's page on the iPhone): when a network cuts SSH,
  the apps try this port next, and remember which one worked. Off until you turn it on, as it opens another port
  (TCP 8447) to the internet. It takes keys only and runs apart from the server's own SSH, which isn't touched.

- **Stronger Disguise** (**Tools → Stronger Disguise…** on the Mac; **Server care** in the other apps; or `vpn-sync
  disguise <server>`): for networks that recognise AmneziaWG too. It uses AmneziaWG 3.1, which encrypts the
  packets' headers and varies their length, and it runs beside the standard one, so you move devices one at a time. A
  device needs its new profile, and AmneziaVPN 5.0.1.5 or AmneziaWG 3.1 or later; the profile it has works until it
  connects with the new one. The app shows which devices have connected with it. It needs the AmneziaWG add-on.
  VPN Sync on an Android phone or TV can [connect with it itself](#the-vpn-on-your-android-phone).
  Networks learn: by the makers of AmneziaWG, some block its versions 1.5 and 2 since 2026. A server that still uses
  version 2 says so, and **Renew the Disguise** (`vpn-sync disguise <server> renew`) gives it 3.1; its devices then need
  a new profile once more, and their standard one works meanwhile.

## Add-ons

The **+** next to the services installs more on a server:

| VPNs | Services |
|---|---|
| Hysteria2 | AdGuard Home, as the VPNs' ad-blocking DNS |
| Shadowsocks 2022 | fail2ban for SSH |
| TUIC v5 | Automatic security updates |
| AmneziaWG | TCP BBR |
| | Netdata |
| | Swap file, for a server with 512 MB or 1 GB of memory |
| | Pocket ID, to sign in to your own apps with a passkey |

- Hysteria2, Shadowsocks and TUIC run on sing-box. Each device gets a link and a QR code. Hysteria2 and TUIC
  use a certificate of the server's own, which no authority knows, so their links say to skip that check. The
  links also name the certificate itself (`pinSHA256`): an app that can hold a server to it takes no other
  server for yours. Hysteria's own apps do, and so do apps built on Clash Meta with a subscription's profile;
  an app that can't goes on as before. Apps built on Xray (such as v2rayNG) no longer skip the check at all:
  they hold the server to the certificate named in the link, so the link works there as it is. So does VPN Sync on
  an Android phone or TV, which can [connect with Reality, Hysteria2 and Shadowsocks itself](#the-vpn-on-your-android-phone). TUIC needs an app
  built on sing-box or Clash Meta, as Xray has no TUIC. Hysteria2's obfuscation password keeps strangers out either way.
- **Port hopping** (Hysteria2's entry in the **+**): a range of UDP ports, 20000-20199 unless you choose, leads to
  Hysteria2's own and is named in its links, for networks that slow one port down. Off until you turn it on. On
  Lightsail, Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud the range is opened in their
  firewall for you; elsewhere, open it there.
- **Each device's data** on Hysteria2, Shadowsocks and TUIC (**Count Data** in the **+**, or
  `vpn-sync addon <server> count on`): counted like on the other VPNs, in usage, limits, pauses, alerts and both apps.
  Off until you turn it on, because it costs memory: a small program on the server (about 20 MB, never more than 64
  MB) stays connected to sing-box, which tells it about every connection, and adds that up per device. It runs only
  while one of the three is installed. Turning it on or off starts them again for a moment; off takes all of it away
  again. It keeps counting through restarts of either side, a reboot, a sing-box update and add-ons coming and
  going, and counts nothing twice. What it can miss: the last second of each connection that's open when sing-box
  stops (it restarts when a device is added, removed or paused, and for an update); connections that end while the
  counter itself isn't running (when it fails it's started again within seconds) and that sing-box has forgotten
  by then, which it does whenever it tidies its memory: of those, up to the last 12 seconds or so; on a server so
  busy that the counter can't keep up with thousands of connections a second, what sing-box can't wait with; and now
  and then the last bytes of a connection that closes the moment it has sent them, since sing-box sometimes reports
  the end before it has added them (in tests, a request of 82 bytes on about one very short connection in a hundred).
  `vpn-sync addon <server> count status` says how much of that there was, as far as sing-box's own total shows it.
- **Swap file:** for a server with 512 MB or 1 GB of memory and no swap. 1 GB of its disk stands in for memory, so
  an update of the server itself can't use all of it up and leave the server not answering. Upkeep says when a
  server would do well with one. Swap that a server has already is never touched. **Set Up…** and an update of the
  server tools add it by themselves on a server with less than about 1.2 GB of memory and no swap, before anything else
  is installed, so the smallest plan with 512 MB is enough for OpenVPN, WireGuard and Reality. It needs 2 GB of free
  disk; without that, setup says so and goes on. Remove it under the add-ons and it isn't added again.
- **AmneziaWG** is WireGuard that's harder to recognise. Each device gets a profile and QR code for the AmneziaWG
  app; VPN Sync on an Android phone or TV can also [connect with it itself](#the-vpn-on-your-android-phone). It
  needs Ubuntu 22.04 or newer, 900 MB of memory with swap, and no Secure Boot. Installing builds a kernel module:
  about 5 minutes, during which other changes to that server wait or ask you to try again.
- **Pocket ID** ([pocket-id.org](https://pocket-id.org)) is a sign-in service of your own: apps you run yourself
  (Nextcloud, Immich, Jellyfin, anything that knows OpenID Connect) let you in with a passkey instead of a password.
  VPN Sync doesn't sign in with it, and a VPN connection can't.
  - **It needs dynamic DNS** on that server: a passkey belongs to a name, and an IP address can't have one. A name
    of your own counts, and is the better choice here: passkeys belong to the name, and a domain of your own
    doesn't depend on duckdns.org resolving. It also needs TCP 80, for a Let's Encrypt certificate: the one
    subscriptions have when they're on, else one of its own, and you accept Let's Encrypt's terms as for
    subscriptions. It answers on TCP 8449, which is open to the internet, as the apps that sign in with it must
    reach it; they need TLS 1.3.
  - **Where it is:** like every add-on, it's installed and removed on the Mac or with the command.
  - **Getting in:** once it's installed there's a **one-time sign-in link**: on the Mac in Pocket ID's entry in the
    **+** (**Open Sign-In Link**, or copy it); in the iPhone and iPad app and the Android, Windows and Linux app on the
    server's page, **Show…** next to Pocket ID, and these apps can update it too; in a terminal,
    `vpn-sync addon <server> info pocketid`. The TV shows only the address. Open the link and add a passkey within
    10 minutes. The link signs you in as the admin, works once, and for an hour at most; until there is a passkey, a
    new one is made each time you look, and it ends the one before; once you have a passkey, those that are left end
    too. Nobody else can become the admin: the admin is made before Pocket ID can be reached, and Pocket ID is never
    started without a user in its database, whatever happened to its data. People, groups and the apps that sign in
    are set up on Pocket ID's own pages.
  - **What it does by itself:** it runs as a user of its own with about 70 MB of memory, and contacts nothing: its
    usage statistics, its check for new versions and its look-ups of passkey makers and icons are switched off. What
    you set up there yourself (a logo by its address, LDAP, SCIM) it fetches as you told it. People can't sign
    themselves up, and need no e-mail address; those two can't be changed on its pages.
  - **Updates** are listed with the server's others. Its data is copied first and put back, with the version before,
    if the new one doesn't start. A Pocket ID you had stopped is started to try the new version, and stopped again.
    **Backups** hold its people, passkeys and apps. When a broken Pocket ID can't hand over its data, the backup is
    made all the same: with its files as they lie if it isn't running and its database isn't damaged, else without it,
    and the backup says which. Restoring a backup never replaces a Pocket ID that couldn't be copied first and may still
    be good: it stays as it is, and the restore says so. A damaged one is replaced, and kept in a folder on the server
    that the restore names; it stays there until you delete it or remove Pocket ID. An update or a restore that is cut
    off, by a power cut for one, is finished or taken back at the next start, and loses nothing.
  - **The name is what counts.** A passkey made for one name doesn't work for another. When the dynamic DNS name
    changes, Pocket ID moves to the new name once it has a certificate for it, and everyone needs a new passkey (you
    with a new one-time link). With dynamic DNS turned off it stays on the old name for as long as that leads to the
    server; after that it can't be reached and its certificate runs out. A backup restored onto a server with another
    name brings back the people and the apps, and their passkeys don't work there.
  - It has been tried with the real program in test containers, with a stand-in for Let's Encrypt and without a
    browser, and installed once on a real server with a real name and a real certificate: not yet with a real
    passkey or a real app signing in.
- **Your own script:** you see it before it runs, as root. VPN Sync then manages the services and ports it added.
- Removing an add-on takes out what it installed and restores the settings it changed. Packages it
  pulled in may stay. A custom script's files stay too.

## Subscriptions

One https address per device, with its Reality, Hysteria2, Shadowsocks and TUIC servers. Shadowrocket,
Stash, Hiddify, Streisand or V2Box reads it again by itself, so new servers and changed links arrive
without sending anything. Apps that read Clash profiles also get Chinese sites going direct.

- **Turn on** per server: the **+** next to its services, **Subscriptions** → **Turn On…**. The server makes a
  Let's Encrypt account and gets a certificate for its IP. It needs TCP 80 and 8446, opened for you on Lightsail, Hetzner,
  DigitalOcean, Vultr, Tencent Cloud, Alibaba Cloud and Huawei Cloud.
- **A device's address:** **Subscription Address…** in its menu on the Mac, or its page on the iPhone: QR code,
  copy, and **New Address…**, which makes the old one useless.
- The address has the server's IP in it. With a static IP it stays; otherwise a new IP means a new address.
  With dynamic DNS on it has the name instead, with a certificate for the name, and stays. Turning dynamic DNS
  on or off changes every address once (the old ones stop working when the new certificate is there).
- **One-time setup link** (on the Mac with the address, on the iPhone on the device's page): a page with the
  device's profiles, QR codes and which app to install, in English or Chinese. It can be opened within 1 hour
  to 7 days, and works for 15 minutes after that, for anyone who has the link: send it to one person, not to a group. Opening it takes a press, so a chat app's preview doesn't use it
  up. **Take Back** ends it. The page finds out what it was opened on and puts the guide for that system first. It
  says so when it was opened inside WeChat, QQ, DingTalk, Line, Facebook, Instagram or Telegram, whose browsers
  can't hand a profile to the VPN app. **Add it to Hiddify** puts the subscription into Hiddify in one press,
  when it's on that device. Which app each system uses: [the apps page](https://vpnsync.bionicloud.net/apps/).
- **Connect Automatically…** (in a device's **…** menu on the Mac; with the setup link in the other apps) makes such a
  page for a device whose VPN is to turn itself on: **Away from home** (on mobile data and every Wi-Fi but the ones
  you name), **Always**, or **Mobile data only**. It takes three steps: get the free WireGuard app, download the
  profile, allow it in Settings (then open WireGuard once). For iPhone, iPad and Mac; on a Mac, Ethernet counts as away.
  On Android the page shows how to turn on Always-on VPN, which has no list of trusted Wi-Fi. A Wi-Fi is known by its
  name alone, so anyone can give theirs the same one: don't trust a common name like "Free WiFi". To change
  something, send a new link: its profile takes the earlier one's place. `vpn-sync sub <server> invite DEVICE --auto
  away|always|mobile [--trust WIFI]...`.
- **Routing preset** (in the subscription's settings, or `vpn-sync sub <server> routing
  china-direct|global|streaming|status`): **China Direct** (as before), **Global VPN** or **Streaming & AI**.
  Domains that should always go direct are kept with `vpn-sync sub <server> bypass list|add DOMAIN|remove
  DOMAIN|clear`.
- **Choose Sites…** (in a device's menu, or `vpn-sync sub <server> sites <device>`): which sites use the VPN on that one
  device: **Everything**, **All but some** (those you choose go direct) or **Only some** (the rest goes direct). Choose
  groups (sites in China, streaming, AI apps, social media) or type a site; everything under it counts too. It is for
  the Clash apps that follow the device's subscription, such as Clash Verge, FlClash or Mihomo Party, and takes hold when
  the app refreshes it. WireGuard and OpenVPN profiles know addresses and not sites: for them there is China direct.
- **What's left:** a device with a monthly or daily limit, or a last day, tells its app how much data and how
  many days it has left (the `subscription-userinfo` header, which Hiddify, Clash and mihomo apps, v2rayN and
  sing-box based apps show), and its setup page says it too, for example "3.2 GB of 10 GB left this month, last
  day 31 December". The device's own limit counts, not its person's, and the numbers are at most a minute old.
- **The device's own page:** a page for whoever uses the device, in English or Chinese, that stays: whether it's
  in use and over which VPN (or when it last was), why it's paused and when it has internet again, what it has
  left, what it used today and this month, a chart of each of the last 30 days and of today's hours, and its
  internet hours. Only that device's own use of that server is on it, and it updates every minute; old numbers
  say so. The setup page links to it, the subscription names it to its app (the `profile-web-page-url` header,
  which Hiddify shows), and `vpn-sync sub <server> page DEVICE` prints its address. Its secret is its own: it
  opens the page, not the VPN. A new address for the device (**A new address…**) gives the page a new one too.
  **Subscription Address…** has **Open** and **Copy Link** for it.
- **A message for everyone:** **Message…** next to the routing preset on the Mac, in the server's **…** menu in the
  other apps (or `vpn-sync sub <server> notice set "We move to
  a new address on Sunday" --days 7`) puts a message of up to 500 characters at the top of every device's page and
  the setup pages, until you remove it or for some days. **Where they can ask you** (`vpn-sync sub <server>
  contact ADDRESS`) puts a link to you, a web or mail address, at the foot of each. A web
  address is also told to the VPN apps that show one (the `support-url` header). Whoever has a page's address can read both.
- Subscriptions are served over IPv6 too when the server's IPv6 is on.
- **Several servers in one address** is for the terminal, as it gives the holder those servers too:
  `vpn-sync sub <server> push <device> <other server>`.

## Backup and migration

In the Mac app, **Settings → Backups**: a folder, a passphrase (kept in this Mac's Keychain), every day or week,
and how many to keep. It runs while the app is open, and a missed one runs the next time. **Restore…** is there
too. Or from the terminal:

```
vpn-sync backup tokyo ~/tokyo.vpnbackup
vpn-sync restore osaka ~/tokyo.vpnbackup
```

- **In it:** OpenVPN's certificates, WireGuard's peers, the devices' profiles, Reality, Hysteria2, Shadowsocks
  2022, TUIC and AmneziaWG with their users, AdGuard Home's settings, Pocket ID's people, passkeys and apps, the
  server alerts with the servers watched and the heartbeat, dynamic DNS with its token (a name of your own has
  none: the backup holds the name), whether IPv6 is on, whether each device's data on Hysteria2, Shadowsocks and
  TUIC is counted, and the limits (of places and devices at once too), last days, pauses and usage. Security
  updates, fail2ban, BBR and Netdata are installed again.
- **Not in it:** subscription addresses (they have the server's address in them), your own scripts, the
  24-hour report, and AdGuard Home's statistics and query log. It says what you had, so you can set it up again.
- **The passphrase** isn't kept on the server or in the file (the Mac's Keychain has it if you use Settings).
  Without it, the file can't be opened. A changed file or a wrong passphrase is refused before anything is
  decrypted.
- **Restore** needs a server you've added to VPN Sync. It installs the same VPNs on the same ports, puts the
  keys and devices in, and writes the new IP into every profile. If a VPN doesn't start, the server is put
  back as it was.
- **Devices just reconnect** if the new server gets the old static IP (as on Lightsail or EC2), or their
  profiles have a host name that you point at it (within a week). Otherwise they need their new profiles.
  If the IP is set on the server's own network interface, move it before you restore.
- **With dynamic DNS** in the backup (DuckDNS or Cloudflare), the new server takes the name over as the last step
  of the restore (a few minutes), and devices reconnect with the profiles they have. Turn dynamic DNS off on the
  old server, or shut it down: while it has the name on, it takes it back within 15 minutes. If the name can't be
  moved, the profiles get the new IP and the restore says so; turned on again with the same name, the devices'
  profiles work as they are.
- **With a name of your own** in the backup, the restore only checks whether the name leads to the new server. When
  it doesn't yet, dynamic DNS is left off there and the restore says so: point the name at the new server, then
  turn it on again.
- **With IPv6** in the backup, it is turned on again before dynamic DNS, which then gives the name the new
  server's IPv6 address (for a name of your own, that record is yours to change). A server without a public IPv6 address says so and the restore goes on without it.
- **AmneziaWG** is installed first (about 5 minutes where its module has to be built). On a server that can't
  take it, the rest is restored and it says why; installed later, it gives its devices new profiles.
  **AdGuard Home** gets the backup's settings if it answers with them; else it keeps its own and says so. A backup
  holds its settings and its login, not the lists it downloaded or its statistics: after a restore the lists have to be
  downloaded again, and **Check for updates** on the panel's blocklists page does that at once.
  **Pocket ID** is restored last, once the server has its name: with the same name the passkeys work as before; with
  another, or without dynamic DNS, the restore says what is missing. Its certificate isn't in the backup and is got
  anew. Restoring it needs VPN Sync 1.23.0 or later.
  **Alerts** come from the new server under its own name.
- A backup with AmneziaWG, AdGuard Home, Netdata, alerts, a heartbeat, dynamic DNS or IPv6 needs VPN Sync 1.6.0
  or later to restore; older versions refuse it before they change anything. VPN Sync 1.6.0 restores one with
  IPv6 and leaves IPv6 off.
- **A server that has VPNs** is left alone unless you add `--replace`. Its devices then are those in the
  backup: ones added since stop working, and ones removed since work again. Reality and add-ons that
  aren't in the backup keep the users they have. What was there is kept in
  `/root/vpn-sync-backups/before-restore-….tar.gz` (not encrypted, readable by root; `vpn-backup restore`
  on the server takes it).
- Turn the old server off once the new one works. While both run, the same keys open both.

## AWS Lightsail

With a Lightsail key (**Settings → Cloud → Lightsail** shows the policy it needs):

- **Start and stop** servers from the Mac, menu bar or iPhone. The Lightsail firewall stays as it is.
- **Make IP Static:** one click. The address changes once, then stays.
- **Data allowance:** this month's data against the plan, and where the month is heading. The **Overage guard**
  is in this card (see [Control](#control)).
- **Snapshots:** one before an install or a port change; only the newest finished one is kept.
  Going back is done by hand in the Lightsail console. Lightsail charges for snapshots.
- **Firewall:** ports are opened and closed as you install, move or remove VPNs.

The key can read instances and their data use, start and stop them, change their firewall ports,
attach a static IP, and take and delete snapshots. It can't create or delete instances.

**Add Server…** and **Edit Server…** take a Lightsail instance name (`--instance` on the command line).

## Hetzner, DigitalOcean and Vultr

A server on Hetzner Cloud, DigitalOcean or Vultr gets the same help as one on Lightsail, in the Mac app, on the
iPhone and from the command line. Tell VPN Sync where the server is, and give it an API token of that provider.

In the Mac app: **Settings → Cloud**, choose the provider at the top, paste the token and click **Save Token**
(**Remove Token** takes it out of the Keychain again; the page also says what the token needs). Then in **Manage
servers**, **Add Server…** or **Edit…**, choose the provider under **Cloud** and the server from its list: VPN Sync
asks the provider for the servers the token reaches, so there is no id to type. From then on the server's **Power**
menu has Stop, Start and Restart Server and Open the Hetzner Console (or DigitalOcean's, Vultr's), its **Ports** menu
has Allow Them in the Hetzner Firewall, and the Traffic tab shows this month's data on Hetzner and Vultr.

From the command line:

```
vpn-sync cloud token set hetzner                 asks for the token (or reads it from stdin)
vpn-sync cloud list hetzner                      the servers the token reaches, with their ids
vpn-sync server edit tokyo --provider hetzner --provider-id 42
```

`vpn-sync cloud policy hetzner` (or `digitalocean`, `vultr`) says what the token needs and where to make it.
Each provider has one token, kept in the Keychain like the Lightsail key. It is never written to a file, never
shown, and never put on a command line where other programs could see it. When you save one, VPN Sync asks the
provider whether it takes it first, and doesn't keep one it refuses: the token saved before stays. (Vultr refuses a
right key from an address its Access Control doesn't list; it says so then.)

Then `vpn-sync cloud` does for that server what `vpn-sync aws` does on Lightsail. The words are the same, and
for a server on Lightsail `vpn-sync cloud` simply runs `vpn-sync aws`:

- **Start and stop:** `cloud stop`, `cloud start`, `cloud restart`, `cloud state`. The provider's firewall stays as it
  is. A restart cuts the power of a server that
  hasn't shut down after 2 minutes. On Vultr a stop is always a hard stop: its API has no other.
- **The address stays** across a stop and start on all three, so there is no static IP to set up.
  `cloud static-ip` says so, and the IP that VPN Sync looks up is only used when the old one doesn't answer.
- **Snapshots:** one before an install or a port change, as on Lightsail; only the newest finished one is kept.
  Going back is done by hand in the provider's console. The providers charge for snapshots.
- **Data allowance:** this month's data out against the plan, on Hetzner and Vultr. Only data out counts there.
  On Hetzner the month is its billing month, which VPN Sync takes to be the calendar month. DigitalOcean pools the
  allowance for the whole account and its API has none for a droplet, so `cloud allowance` says that instead.
- **Firewall:** ports are opened and closed as you install, move or remove VPNs, in the firewall the provider puts
  in front of the server (a Hetzner firewall, a DigitalOcean cloud firewall, a Vultr firewall group).
  `cloud firewall` shows those firewalls, their rules, and which other servers they guard.
- **Deleting a server:** `cloud delete <server>` deletes the server itself at its provider, for good, with its disk
  and everything on it, and then removes it from this Mac. It works for a server on Lightsail too. In the Mac app it is
  **Manage servers**, the ⋯ menu, **Delete at Lightsail…** (or Hetzner, DigitalOcean, Vultr). What goes and what stays
  is shown first (`--dry-run` shows only that), and nothing is deleted until you type the server's name
  (`--confirm NAME` in a script; `--yes` is not enough). The server is deleted before anything else of it, so a key or
  token that may not delete changes nothing. A Lightsail static IP is released with it, because one attached to
  nothing is billed. The snapshots VPN Sync took of it are kept, and billed by the provider, unless you tick **Also
  delete the snapshots** (`--snapshots`). Anything else of it there stays: more disks, snapshots made by hand, a
  reserved address. A server that another one connects through is refused, and so is one that this Mac has a second
  entry for. If the answer to the delete never comes, VPN Sync asks the provider whether the server is still there
  and says what it found, or that it couldn't find out. The usual Lightsail key policy doesn't allow deleting, on
  purpose: `vpn-sync aws policy --delete` prints the one with `lightsail:DeleteInstance`,
  `lightsail:ReleaseStaticIp` and `lightsail:GetStaticIps` added; a DigitalOcean token with custom scopes needs
  `droplet:delete`. Without them VPN Sync says so, and you can delete the server in the provider's console instead.

What VPN Sync does in a provider's firewall is kept narrow:

- It only ever removes a rule that VPN Sync itself added. On Hetzner and Vultr those say so in their description;
  DigitalOcean's rules have no room for that, so this Mac notes the ones it added in `~/.config/vpn-sync/cloud-rules`,
  and one of them counts as VPN Sync's only while it is exactly as it was added (from everywhere, and nothing else).
- A port counts as allowed when a rule lets all of IPv4 in (and all of IPv6 too, once the server has IPv6 on: a port
  open for IPv4 only then gets its IPv6 side). A rule for exactly that port that lets only some addresses in is your
  choice: VPN Sync leaves it as it is, adds nothing, and says so (as Lightsail's firewall does). `report` shows such a
  port as restricted.
- It never touches the rule SSH gets in by, nor the second SSH port's.
- A server without a firewall at its provider is left as it is: VPN Sync doesn't make one.
- When the firewall also guards other servers (a Vultr firewall group, a DigitalOcean firewall given to a tag, a
  Hetzner firewall on several servers or given to a label, which counts even while only this server has it), it names them and asks before it changes anything. Add `--yes` to say yes
  ahead to every such firewall, for a script; `VPNSYNC_FW_OK="ID ID"` says yes to those firewalls only (their ids, as
  `vpn-sync cloud firewall` lists them), and any other is left as without a yes. Without a yes nothing in that firewall changes: a port change stops before it starts (and
  before its snapshot, so none is paid for), and says so. A port that another of your servers behind it uses stays open.
  The Mac app asks the same about each such firewall, in a window of its own that names the other servers, and changes nothing there until
  you click **Change It for Them Too**; Cancel leaves the firewall as it is. After an install, a restore or an add-on, whose ports a
  shared firewall left closed, a yes opens all of the server's VPN ports in it (as `vpn-sync ports open`). The iPhone never changes such a
  firewall: it says which one, and leaves it to the Mac.

What the tokens can reach: a Hetzner token reaches every server of its project, and a Vultr key the whole account.
A DigitalOcean token can have only the scopes VPN Sync needs (`vpn-sync cloud policy digitalocean` lists them).
Vultr's key only works from the addresses in its access control, so add this Mac's.

### Tencent Cloud, Alibaba Cloud and Huawei Cloud

Their lightweight servers work the same way: Tencent Cloud's **Lighthouse**, Alibaba Cloud's **Simple Application
Server** and Huawei Cloud's **Flexus L** (and its other cloud servers). Three things differ from the providers above.

- **An access key, not a token.** Each has a key made of an id and a secret (Tencent calls them SecretId and
  SecretKey, Alibaba AccessKey ID and AccessKey Secret, Huawei AK and SK). In the Mac app: **Settings → Cloud**,
  choose Tencent, Alibaba or Huawei, fill in both and click **Save Key**. On the command line,
  `vpn-sync cloud token set tencent` (or `alibaba`, `huawei`) asks for the two. The provider is asked whether it
  takes the key before it is saved, and the page (or `vpn-sync cloud policy tencent`) says what the key needs. Make
  a sub-user's key with only those permissions, not your main account's.
- **A server is its region and its id.** These providers keep each region apart, so VPN Sync writes a server's id as
  the region, a colon and the id there, like `ap-singapore:lhins-abc12345`. The Mac app's **Add Server…** and
  **Edit…** list your servers for you to choose; `vpn-sync cloud list tencent` prints the ids for
  `--provider tencent --provider-id …`.
- **A server is bought by the month.** **Create Cloud Server…** and `vpn-sync cloud create tencent` (or `alibaba`)
  read the regions, the plans and their prices from the provider, show you the plan and what it costs, and buy
  nothing until you say yes. Then a month is paid at once from your account there. The new SSH key is an RSA one
  (these providers take no other), bound once the server runs, which restarts it once; the whole thing takes a few
  minutes, and the server is added to VPN Sync at the end.

What each one has:

| | Tencent Cloud | Alibaba Cloud | Huawei Cloud |
|---|---|---|---|
| Stop, start, restart, state and address | yes | yes | yes |
| Firewall ports | the server's own firewall | the server's own firewall | its security group, which other servers may share |
| Snapshots | yes | yes | no |
| Data allowance (data out) | yes | yes | no |
| Buy a server | yes | yes | no: buy it in the console, then add it |
| Delete at the provider | yes: it is returned for a refund by Tencent's rules, then terminated | no: the API has none, unsubscribe in the console | yes, for a Flexus L instance: it is unsubscribed from |

On Huawei Cloud every Flexus L instance of a region is put in the same security group, so opening a port there
opens it for the others too: VPN Sync names them and asks first, as for any shared firewall. The iPhone, Android,
Windows and Linux apps stop and start these servers, show the allowance and open ports once the Mac's export
includes the key (**Include the Tencent Cloud key** and so on); they don't buy or delete servers.

This was built from the providers' published API descriptions and tested against stand-ins, not against real
accounts. Check each provider's terms for what you may run on its servers before you set a VPN up there: some
don't allow it, above all in mainland China regions.

### Create Cloud Server

**Create Cloud Server…** (**Tools**) makes a new Ubuntu 24.04 server at Lightsail, Hetzner, DigitalOcean, Vultr,
Tencent Cloud or Alibaba Cloud, with a new SSH key. It shows you the region, the plan and its price first, and creates nothing until you say yes.
A plan with 512 MB of memory is enough for the VPNs: Lightsail and DigitalOcean have one in every region listed,
Vultr only in New Jersey.
The server is bare: then use **Add Server…** and **Set Up…** as usual. It won't make a second server of the same
name. If the provider doesn't answer after the request went out, it keeps the key and tells you to look in the
provider's console.

On the command line, `vpn-sync cloud create <provider> <name> --region REGION --size SIZE` does the same, for
`lightsail`, `hetzner`, `digitalocean`, `vultr`, `tencent` and `alibaba`:

```
vpn-sync cloud regions hetzner                 the regions, with the word --region takes
vpn-sync cloud sizes hetzner --region fsn1     the sizes with their monthly prices, as the provider gives them
vpn-sync cloud create hetzner tokyo2 --region fsn1 --size cx22 --dry-run     only show the plan and the price
vpn-sync cloud create hetzner tokyo2 --region fsn1 --size cx22 --install     make it, then install the VPNs on it
```

- The region and size are checked with the provider, and the plan is shown with its monthly price (Hetzner's is
  gross, for that region). It asks before it makes anything; `--yes` says yes beforehand, for a script, and without
  a terminal and without `--yes` nothing is made. `--dry-run` stops after the plan.
- The request that makes the server is sent once and never repeated. If its answer is lost, the provider is asked
  for a server of that name: if there is one it is used, if not, you are told it may still be being made.
- A new ed25519 key is made in `~/.config/vpn-sync/keys/`. The token goes to curl on its standard input, as for
  the other `cloud` commands, never on a command line.
- When the server is up, it is added to VPN Sync's servers with the host key it showed, whose fingerprint is
  printed (nothing else could have checked it yet). `--install` then runs `vpn-sync server install`; otherwise it
  offers to, or says to.
- When a step fails it says what exists at the provider now and where to remove it. VPN Sync never deletes
  anything by itself. `--json` prints one document of what was made and what is left.

### Idle auto-stop on the command line

`vpn-sync idle` is the app's **Idle auto-stop** for a terminal or a timer, with the same setting:
what `vpn-sync idle set 4` saves is what the app's overview shows, and the other way round.

```
vpn-sync idle                          the setting, the timer, and each server's clock
vpn-sync idle set 4                    stop a cloud server after 4 hours with no use (off, 2, 4, 8 or 24)
vpn-sync idle check --dry-run          look once and say what it would stop, saving and stopping nothing
vpn-sync idle check                    look once: stop what has been idle long enough
vpn-sync idle watch --interval 300     look again and again, until Ctrl-C
vpn-sync idle auto on                  a timer that looks every 5 minutes, also when the Mac app is closed
vpn-sync idle keep tokyo on            never stop this one (the app never stops the server that is chosen)
```

- A server is stopped with `cloud stop --keep-ports` (`aws stop --keep-ports` on Lightsail): the VPN ports stay
  open, so a start brings everything back. It still saves no money, as in the app.
- Each `idle check` is one look at each server. Only looks that follow one another within 10 minutes count, so a
  night of sleep, a lost connection, or a timer that didn't run starts the clock again. The first look of a server
  only starts its clock.
- A server is in use when a device is online over OpenVPN or WireGuard, when the usage it counts grew, or when more
  than 300,000 bytes went through it since the last look. A traffic counter that went back counts as use too. Over
  Reality or an add-on whose usage isn't counted, a device that is connected but moves next to nothing can't be told
  from nobody: keep such a server (`idle keep`), or turn counting on.
- It never stops: a server on the keep list; one that other servers are reached through; one with no cloud token or
  key saved here; one it can't read over SSH; one with no traffic counter, or one that stands still (without
  `vnstat` there is no way to see use); and the only server you have. A server that another one watches with `alerts` will say that it stopped
  answering.
- `--json` prints what happened to each server. `--hours N` looks with another limit than the saved one, and
  without any hours set `idle check` does nothing. A stop that fails is said, ends with exit status 1, and is tried
  at the next look.
- `auto on` is a LaunchAgent on a Mac and a systemd user timer on Linux; without a user manager it prints the one
  crontab line that does it. What it said is in `~/.config/vpn-sync/idle.log`.

## The VPN on your Android phone

The Android app connects the phone it is on, with WireGuard, AmneziaWG, Reality, Hysteria2, Shadowsocks or OpenVPN, so
it needs no other app for those. (The
Linux app [does the same](#the-vpn-on-your-linux-computer) for its computer, and so does the
[Windows app](#the-vpn-on-your-windows-computer). On the iPhone and iPad and the Mac, devices still connect with
[the apps made for it](https://vpnsync.bionicloud.net/apps/); [why](#the-vpn-on-your-mac-and-iphone).)

- **Set it up:** on the first screen, **Use the VPN on This Phone → Set Up…**. Choose which of the server's devices
  this phone is, or make a **New Device…**. Its profiles, one for each type the server has for it, are fetched over SSH
  and kept on the phone. With more than one server, the card's sheet, **This Phone**, chooses which to connect through,
  or **Best Server Now**.
- **Connect with:** in **This Phone**, for each server, choose among the types this device has there. **WireGuard** is
  what you get unless you choose another. The card and the notification name the type when it isn't WireGuard.

  | Type | When to choose it | What the server needs |
  |---|---|---|
  | **WireGuard** | The usual one. Fast, and easy on the battery. | WireGuard |
  | **AmneziaWG** | WireGuard in disguise, for networks that block WireGuard. Standard or stronger disguise, whichever the device has. | The [AmneziaWG add-on](#add-ons) |
  | **Reality** | Looks like a visit to an ordinary website. For strict networks. | VLESS + Reality |
  | **Hysteria2** | Fast on poor connections. Uses UDP, which some networks slow down. | The [Hysteria2 add-on](#add-ons) |
  | **Shadowsocks** | Simple and light. Encrypted, but not disguised. | The [Shadowsocks add-on](#add-ons) |
  | **OpenVPN** | The oldest one. Slower, but works in many places. | OpenVPN |

  - The server has a type the phone doesn't show yet, because you added an add-on since, or the phone was set up by
    an older version of the app? The app looks once each time it is started, when you open **This Phone**, and
    **Look for Other Types** under **Connect with** looks again. Nothing is disconnected for it. That row is also how
    a chosen type that was gone is found once it is back.
  - If the server no longer has the type you chose, the app doesn't switch to WireGuard by itself: on a network that
    blocks WireGuard, plain WireGuard could give you away. It says so, and **Choose Type…** picks another.
  - Change or renew the disguise in this app, and the phone gets its new AmneziaWG profile. Turning on the stronger
    disguise leaves the phone connected until that profile is there; going back to the standard one, or renewing,
    disconnects it for the change. Changed somewhere else,
    and it says **No Answer**? Press **Get Its Profile Again**.
  - With any type but WireGuard the phone goes straight to the server, also when the device normally goes through
    [another server first](#two-servers-in-a-row). The list says so.
  - Speed caps and AdGuard Home's filter don't cover AmneziaWG, Reality, Hysteria2 or Shadowsocks. Hysteria2 and
    Shadowsocks data is counted only with counting switched on ([limits](#limits-worth-knowing)).
  - With **Reality**, **Hysteria2** and **Shadowsocks**:
    - IPv6 is blocked rather than carried, and names are looked up at 1.1.1.1 and 8.8.8.8 through the tunnel.
    - When the phone changes networks, open connections are cut and apps make new ones.
    - Reality doesn't carry UDP to port 443, so a browser goes over TCP instead of QUIC.
    - A ping is answered on the phone itself, and a connection seems to open at once, whether the server is there or
      not. To know whether the server answers, look at the app: it says **Connected** only once a real answer has come
      back, **No Answer** about 15 seconds after a wrong key, and within 3 minutes of a server that stopped.
    - With Reality and a server on a private address (one at home), the app itself can't reach the server while
      connected: the server's Reality doesn't pass traffic to private addresses. A TV doesn't take a link whose
      server is on a private address at all.
    - Reality over XHTTP can't be used here.
  - With **OpenVPN**:
    - The phone uses its own OpenVPN profile from the server, the `.ovpn`. Nothing else needs installing.
    - A server with a UDP and a TCP port is tried over UDP first, and the phone goes over to TCP by itself.
    - At first the app waits 15 seconds for an answer, or 27 or 39 when the profile has two or three addresses. Then it
      says **No Answer** and goes on trying until you press **Disconnect**. Nothing gets out past the VPN meanwhile.
    - From Wi-Fi to mobile data and back, it follows within a few seconds.
    - A server that had a public IPv6 address when OpenVPN was set up carries IPv6 too. With any other, apps are told at
      once that IPv6 isn't there and go on over IPv4. Either way it isn't let out past the VPN.
    - When the connection ends for good, the app says why: the server's certificate isn't the profile's, the server no
      longer takes this phone's profile, the server's OpenVPN is set up in a way VPN Sync can't use, or the server
      ended the connection. If the phone was connected before, still nothing gets out: the card says **No Answer** with the
      reason, and the phone has no internet. If it never got as far as connected, the VPN is off.
    - What ends that: a connection that works; another type, once its tunnel is up; **Disconnect**, at once; **Get Its Profile Again** or **Replace Keys…**, after
      the app has asked; **Stop Using the VPN on This Phone…**, or removing the server or this phone's device from it; a
      Wi-Fi you trust, when **Connect away from Wi-Fi you trust** is on and Android's **Always-on VPN** isn't; and another
      VPN app that you connect with.
    - From there **Connect** or another OpenVPN server opens nothing on the way, also when it doesn't work: the card
      then says what went wrong this time, such as that the server's name wasn't found, which takes up to about a
      minute when nothing answers. Once you have connected with another VPN app, VPN Sync stops trying and says so, until
      you press **Connect**. With **Connect away from Wi-Fi you trust** on, it also connects on the next network that isn't
      trusted, if no other VPN is up then.
    - Another type opens nothing on the way to it either, also when its server's name isn't found. Once its tunnel is up,
      it's that type's connection, answered or not: nothing gets out past it while it's up, but what you choose after
      that is an ordinary change, which can let things out for a few seconds, and **Get Its Profile Again** doesn't ask
      first there.
    - Where nothing gets out, **Get Its Profile Again** can only fetch the new profile outside the VPN. The app
      says so and asks first; then everything on the phone uses the internet outside the VPN until it's connected
      again, about a second with a server that answers quickly. A profile fetched again counts as a new connection:
      if it never connects, the VPN ends up off, and everything stays outside.
    - When the phone goes over from UDP to TCP while connected, or is connected again after a connection ended for good,
      Android puts one tunnel in the place of another, and for a few thousandths of a second something can get out. With
      another choice of apps it's about a tenth of a second. **Block the internet without the VPN** (below) closes these.
    - Only a profile as VPN Sync's server writes it is taken: the server's addresses and ports, a few fixed settings,
      and the certificates and keys. One with anything else in it, such as a line added by hand, a script, a proxy or
      a route, can't be used, and neither can one that another server wrote differently. Use OpenVPN Connect for those.
  - **Hysteria2 isn't in the list though the server has it?** Its link may be from older server tools, without the
    server's certificate. Choose **Set Up This Server…** in the server's menu, which writes the links again, then
    **Look for Other Types**. When the device has nothing else to connect with, the app says so: "This Hysteria2 link has
    no certificate pin, so VPN Sync can't tell your server from another. Choose Set Up This Server… in the server's
    menu, then try again."
- **Connect** and **Disconnect** are on the card. Android asks once whether VPN Sync may be the VPN. While it's
  connected a notification says how the connection is and has **Disconnect**, and you can put the tile **VPN Sync**
  among Android's quick settings. Connected, the notification also counts the time and shows what has been received
  and sent; pulled down, it adds the speed now, which device this phone is and since when. It stays connected when
  the app is closed. **No Answer** means the server has gone quiet: what goes into the VPN stays there, so those
  apps have no internet until it answers or you disconnect. **Get Its Profile Again** helps when its keys were
  replaced.
- **If Android ends the app itself** while it's connected, everything is outside until Android has started
  it again, between half a second and two seconds when tried. With OpenVPN nothing gets out from then on until it's
  connected again or you disconnect, also when the server's name isn't found. With the other types it depends on how
  the profile gives the server: with an address, nothing gets out once the tunnel is up, which is at once; with a name,
  everything is outside until the name is found.
- **Connect when this phone starts:** it comes back after a restart, if it was connected. What the phone sends before the
  app has started is outside; from then on it's as after Android ended the app (above). Only when the phone's
  clock is behind after the restart, it first gets the time, outside the VPN and for up to two minutes, as no server lets
  it in with a wrong one.
- **Connect away from Wi-Fi you trust:** on mobile data and on every Wi-Fi you haven't trusted it connects, and on a
  trusted one it disconnects. Add the Wi-Fi you're on with **Trust “…”**. It acts once each time the network changes,
  so a press of yours holds until then. It also disconnects there when a connection has ended for good and nothing
  gets out; away from there again it begins anew, and if that connection ends for good before it was up, the VPN is
  off. Android calls a Wi-Fi's name a location: the app asks for the precise location when you turn this on, uses it
  only to recognise your networks, and doesn't ask for it in the background. So a Wi-Fi whose name it can't see
  counts as untrusted: that includes every network after a restart, until you open VPN Sync once, and any time the
  phone's location switch is off. It leaves another VPN app's connection alone. A Wi-Fi is known by its name alone,
  so don't trust a common one like "Free WiFi".
- **Apps That Use the VPN:** **All apps**, **Only these apps** or **All except these**, from the apps on your home
  screen. VPN Sync itself always uses the VPN. With nothing ticked under **Only these apps**, all apps use it. A change
  applies when you close the list, by connecting again.
- **Block the internet without the VPN:** this is Android's own switch. **Open VPN Settings**, tap the gear beside VPN
  Sync, and turn on **Always-on VPN** and **Block connections without VPN**. Android then connects by itself, also
  after a restart, and lets nothing out past the VPN: with the server down, the phone has no internet. Apps you left
  out of the VPN have none either. The app says "Android keeps this on" instead of offering **Disconnect**; turn it off
  in the same place. **Get Its Profile Again** works with the block on too: the app takes the connection down to fetch
  it, and Android lets the VPN app itself reach the server.

What it can't do:

- **No TUIC.** It stays with its own apps, as does Reality over XHTTP.
- **One device, one place.** A profile used on two devices at once makes both drop. Give the phone a device of its
  own.
- Android runs one VPN at a time: connecting here takes over from another VPN app.
- Some phone makers stop apps in the background to save battery. If the connection doesn't last, allow VPN Sync to run
  in the background in the phone's battery settings.

## The VPN on your Linux computer

The Linux app connects the computer it is on, with the WireGuard that is in Linux's kernel, so it needs no other app for that. It
works with NetworkManager, which most desktops have (GNOME, KDE and others), and without it with `wg-quick`, from the package
`wireguard-tools`. Blocking the internet needs `nft`, from the package `nftables`. The `.deb` and `.rpm` bring `nftables` with them, so
that the block can always be lifted, and recommend `wireguard-tools`, which usually comes along.

- **Set it up:** on the first screen, **Use the VPN on This Computer → Set Up…**. Choose which of the server's devices this
  computer is, or make a **New Device…**. Its WireGuard profile is fetched over SSH and kept in the desktop's keyring or, without one,
  in a file only you can read. With more than one server, the card's sheet, **This Computer**, chooses which to connect through, or **Best Server Now**.
- **Connect** and **Disconnect** are on the card. The connection stays when the app is closed. **No Answer** means the server has
  gone quiet: what goes into the VPN stays there, so there's no internet until it answers or you disconnect.
  **Get Its Profile Again** helps when its keys were replaced.
  After networking was switched off and on it can say **No Answer** for a moment, or longer; **Disconnect** is there the whole time.
- **When your password is asked:** connecting changes the computer's network, so a small part of VPN Sync runs with administrator
  rights: `/usr/lib/vpn-sync-link/vpn-sync-link`. The `.deb` and `.rpm` bring it. From the `.tar.gz` the app installs it the
  first time you connect, and asks for your password once; an update of the app that brings a new one asks once more. After that,
  an administrator (in the group `sudo` or `wheel`) who sits at the computer connects and disconnects without a password. Anyone
  else is asked for an administrator's password: what the part does holds for everyone who uses the computer. At the screen it's
  asked once in a few minutes; over SSH, or in a session that isn't the one on the screen, each time.
- **Connect when this computer starts:** if it was connected when it was turned off, it connects before anyone signs in.
- **Connect away from Wi-Fi you trust** (only with NetworkManager, which says when the network is another; without it the switch
  isn't there): on every Wi-Fi you haven't trusted it connects, and on a trusted one it disconnects, also while the app is closed. Add
  the Wi-Fi you're on with **Trust “…”**. A cable or mobile data isn't a Wi-Fi you trust, so it connects there too, also at home: a
  cable has no name to know it by. With several networks at once, the one your traffic goes out by counts. It acts
  once on each network, so a press of yours holds until the network is another: after **Disconnect** in a cafe it stays off there,
  and connects again on the next network. It leaves another VPN's connection alone. A Wi-Fi is known by its name alone, so don't
  trust a common one like "Free WiFi".
- **Block the internet without the VPN:** while you're connected, nothing leaves the computer outside the VPN, also when the
  connection drops or the app is closed; only **Disconnect** (or **Stop Using**) ends it. With **Connect when this computer starts** it's there before any
  network is; without it, restarting the computer ends the block. Printers and other devices at home can't be reached either. With it on, the computer stays connected on a Wi-Fi you
  trust too. It doesn't cover containers and virtual machines: what they send past the VPN isn't blocked.
  Until you disconnect, it also stops this computer reaching its own containers, its replies to someone connected to it over SSH
  from the home network, and a hotel's sign-in page. A server whose address changed isn't found again while it's blocked, because
  names can't be looked up: press **Disconnect**, then **Connect**.
- **Changing things on the server while the block is on:** **Get Its Profile Again**, **Replace Keys** and **Lost Device** for this
  computer's own device tell you first that the block is lifted for a moment while the new profile is fetched, and it's put back
  afterwards; **Cancel** changes nothing. If the profile doesn't get here, the old one stays, with the block. Removing this
  computer's device, or its server from the app, leaves the block on: there's no internet until you disconnect. If the card then has
  no profile to show, it says that VPN Sync is still on and has a **Disconnect**.
- **The check for blocked ports** waits while you're connected: it would go through the VPN.
- When networking is switched off and on, or NetworkManager starts again, the connection comes back by itself, unless you had
  disconnected. Use **Disconnect** in VPN Sync for that: a connection you turn off in the desktop's own network menu may come back
  after sleep, and the block stays.

**Removing it:** **Stop Using the VPN on This Computer…** disconnects, ends the block and deletes the profile from the computer;
if the connection can't be taken down, nothing is deleted and the card says why. Removing the `.deb` or
`.rpm` ends the connection and takes away everything it installed; what the app itself keeps (your servers, keys and the profile in the
keyring) stays, so press **Stop Using the VPN on This Computer…** first when the profile is to go too. With the `.tar.gz`, press **Stop Using the VPN on This
Computer…** before you delete the folder: that also removes the part with administrator rights. If the folder is gone already:

```
sudo /usr/lib/vpn-sync-link/vpn-sync-link remove
```

What it can't do:

- **Only WireGuard** (the [Android app](#the-vpn-on-your-android-phone) has other types too), and a device of its
  own for this computer: a profile used on two devices at once makes both drop. It can't choose which apps use the
  VPN.
- **What was never tried:** the part that runs as root is tested in containers with Ubuntu 24.04 (NetworkManager) and Debian 12
  (`wg-quick`). The app is tested against a stand-in for that part, and was tried once by hand with the real one and `wg-quick`.
  Nothing has been tried on a real desktop or another distribution: the password window, a computer that sleeps and wakes, and a
  real Wi-Fi's name. If it doesn't come back after sleep, press **Disconnect**, then **Connect**.

## The VPN on your Windows computer

The Windows app connects the computer it is on, with WireGuard, so it needs no other app for that. Two things that come with the app
do the connecting: a small Windows service, **VPN Sync Tunnel** (a service is a program that Windows runs by itself, also with nobody
signed in), and `wireguard.dll`, WireGuard's own signed driver. The driver is passed on unchanged, under
[its own licence](../wintunnel/wireguard-dll-LICENSE.txt), whose text comes with it; VPN Sync itself is under the MIT licence.

- **Set it up:** on the first screen, **Use the VPN on This Computer → Set Up…**. Choose which of the server's devices this
  computer is, or make a **New Device…**. Its WireGuard profile is fetched over SSH and kept in Windows' Credential Manager. With
  more than one server, the card's sheet, **This Computer**, chooses which to connect through, or **Best Server Now**.
- **Connect** and **Disconnect** are on the card, with the time, and what was received and sent. The connection stays when the app
  is closed. **No Answer** means the server has gone quiet: what goes into the VPN stays there, so there's no internet until it
  answers or you disconnect. **Get Its Profile Again** helps when its keys were replaced.
- **When Windows asks for permission:** connecting changes the computer's network, so the service has to be installed by an
  administrator. The card says first: "Windows asks once for permission to install the part that connects." At your first
  **Connect** Windows shows its permission question (Windows calls this User Account Control). Say yes, and it installs and
  connects. If your account isn't an administrator's, an administrator types their password there; the service is still installed
  for you. Say no, and nothing changes. After that, connecting and disconnecting ask nothing. Windows asks once more when an update
  of the app brings a changed part, and once when you remove it.
- **"Unknown publisher":** the part that connects isn't signed, so Windows' question says its publisher is unknown, and an
  antivirus program may warn about it or stop it. Then the card says: "Windows didn't let the part that connects run. An antivirus
  program may have stopped it."
- **Who can use it:** only the person who installed it. Another person on the same PC can't connect with it; their card says:
  "Another person on this computer installed the part that connects, so only they can connect here." The connection is the whole
  computer's, though: while it's up, what others signed in to the PC send goes through it too. For
  someone else to use it, the first person removes it first, with **Stop Using the VPN on This Computer…**.
- **Connect when this computer starts:** if it was connected when it was turned off, it connects before anyone signs in. On some
  work computers your Windows account's folder isn't on the computer when it starts. There it doesn't connect at start-up, and
  nothing is blocked then: press **Connect** after you sign in.
- **Block the internet without the VPN:** while you're connected, nothing leaves the computer outside the VPN, for everyone on it,
  also when the connection drops or the app is closed. **Disconnect** (or **Stop Using**) ends it. Printers and other devices at home
  can't be reached either, nobody on your home network can reach this computer, and a hotel's sign-in page won't open.
  - **It ends if Windows stops the VPN service**, for example when someone stops it in Services, or when it fails and can't be
    started again.
  - **It isn't there between Windows starting and the service starting.** It's also gone for about a second if the service is ended
    by force, until Windows has started it again.
  - With **Connect when this computer starts** off, restarting the computer ends it. With it on, the block comes back with the
    connection; if the connection can't be brought up at all, nothing is blocked.
  - A profile that doesn't send everything through the VPN can't use it: "This profile doesn't send everything through the VPN, so
    nothing outside it can be blocked. Switch the block off."
  - If connecting again fails while it blocks, the card says why, then: "The block is off now: until you connect, this computer can
    use the internet outside the VPN."
  - A server whose address changed may not be found while it blocks: press **Disconnect**, then **Connect**.
  - Virtual machines, WSL (Linux inside Windows) and containers may not be covered.
- **Changing the server while the block is on:** **Get Its Profile Again**, **Replace Keys** or **Lost Device** for this computer's own
  device say so first: the block is lifted for a moment while the new profile is fetched, then put back. **Cancel** leaves
  everything as it was. If the new profile doesn't get here, the old one stays, and so does the block. Removing this computer's
  device, or its server from the app, leaves the block on: the computer has no internet until you disconnect. If the card then has no
  profile to show, it says VPN Sync's block is still there and offers **Disconnect**.
- **The check for blocked ports** waits while you're connected: it would go through the VPN.

**Removing it:** **Stop Using the VPN on This Computer…** disconnects, ends the block and deletes the profile from the computer. Then
Windows asks for permission to remove the part that connects. Say no, and it stays installed, with no profile. Removing the last server
or device that this computer was set up with leaves the part installed too.

Press **Stop Using the VPN on This Computer…** before you uninstall VPN Sync. Uninstalling the app alone doesn't end the
connection: it stays, with its block, until Windows restarts. At that restart the service sees that the app is gone. It doesn't
connect, also with **Connect when this computer starts** on, so nothing is blocked. It removes itself, and WireGuard's driver with
it unless another WireGuard is connected. Its program file is deleted at the restart after that. Choose **Restart**: with Windows'
fast startup, **Shut down** and switching on again may not count.

In one rare case the service can't tell whether the app is gone: your Windows account's folder isn't on the computer when it
starts, as on some work computers. Then it doesn't connect at start-up, removes nothing, and may stay on the computer after you
uninstall VPN Sync, connecting nothing. To remove it then, open **Command Prompt** as an administrator and run:

```
"C:\Program Files\VPN Sync Tunnel\vpn-sync-tunnel.exe" remove
```

What it can't do:

- **Only WireGuard** (the [Android app](#the-vpn-on-your-android-phone) has other types too), and a device of its
  own for this computer: a profile used on two devices at once makes both drop.
- **Not on Windows:** connecting away from Wi-Fi you trust, and choosing which apps use the VPN.
- **What was tried, and what wasn't:** this was tried only on GitHub's Windows Server machine (windows-2025), with a test server on
  the same machine: installing, connecting, the block, a second account, removing, and deleting the app. A restart was only
  imitated there. It was never tried on a real PC. Not tried:
  Windows' permission question, a real restart, a work computer that keeps your account's folder elsewhere, sleep, Windows 10 and 11, ARM computers (the part is built for them, never run),
  antivirus programs, a real server far away, another VPN beside it, and Windows' fast startup, which may bring a connection back
  after **Shut down** even with **Connect when this computer starts** off.

## The VPN on your Mac and iPhone

**The Mac and iPhone apps can't connect the device they are on yet.** To connect one, use the free WireGuard app with the
device's profile, or a **Connect Automatically…** link ([Subscriptions](#subscriptions)), as before.

What is prepared: **Use the VPN on This Computer** on the Mac and **This Phone** on the iPhone and iPad, like the other
platforms' (WireGuard, Set Up, the block, connect when the device starts and away from Wi-Fi you trust, the last two as the
system's own on-demand rules). It is switched off in every build and download. It has been compiled and tested against
made-up parts, and **never run**: not one connection on any Mac or iPhone.

What is needed: a paid Apple Developer account, because a free Apple ID can't sign the part of an app that connects (a
Network Extension). Then the steps in [Apple's store and notarizing](apple-release.md#the-day-you-have-the-account-the-vpn-on-this-mac-and-iphone).
The App Store takes VPN apps only from organisations, so with a personal account this would be the Mac download and your
own iPhone.

## iPhone and iPad

The same app runs on both. The same servers over SSH, without the Mac: live view, the 24-hour report, ports, data allowance, server health, speed
test, limits, devices and profiles, services, start and stop. **Check Profiles** says whether the
profiles use the current IP and what changed since last time.

- **Try It With Sample Servers**, on the first screen when there are no servers yet, opens made-up servers to look
  around; **Leave the Sample** at the top goes back. Your own servers, keys and settings aren't touched. The Android,
  Windows and Linux app has the same.
- **Set a new server up without a Mac** (Android, Windows and Linux app): add the server by hand, then **Set Up This
  Server…** looks at what it has, offers OpenVPN, WireGuard and VLESS + Reality with the same defaults as the Mac, uploads
  the server tools and runs the installer, showing its output. It says which ports must be open, and opens them in the
  provider's firewall where the app holds the key or token. **Update Tools…** in the upkeep card does the same for
  tools that are older than the app.
- **Settings** links to the website, how VPN Sync works, and the privacy page (what the apps keep, and whom they
  talk to).
- **Guest Pass** is in the server's **…** menu, and **Lost Device — Revoke & Re-issue…** in the device's menu.
- **Server care** (a card on the server's page; servers whose tools are older than 1.12.0 say so and need Set Up on
  the Mac): the **security audit** (`vpn-audit`: each check as ok, warning or problem, and **Apply Safe
  Hardening**, which tightens the secret files' permissions, turns SSH passwords off when a key login exists, and
  turns MPTCP off); **server alerts** (ntfy, Telegram or a webhook, in English or Chinese, a test, off, and the
  heartbeat address); **dynamic DNS** (DuckDNS, Cloudflare or your own name, or off); and **Backup**, an encrypted
  file made with a passphrase typed twice (without the passphrase it is of no use), handed to the share sheet or
  Files. It is the file `vpn-sync backup` makes. Restoring stays on the computer. The tokens and addresses go to
  the server over SSH, are never shown again and are not kept on the phone.
- The **Overage guard** switch is in the data allowance card: turning it on asks which devices to keep (the phone has no
  pins), and each reading of the allowance tells the server what the provider says is used.
- The server list shows the total speed, how long each server takes to answer, and a "Best right now" line.
- Speeds can be MB/s or Mbit/s (**Settings → Display**). Reports cover 24 hours, 3 days or 7 days. **Update All…**
  updates the server's programs. The iPhone also works in landscape.
- Connecting tries the server's addresses and SSH ports side by side, 2.5 seconds apart, and uses the first that
  logs in. Port 8447 is tried too when no second SSH port is known, and kept when it works. When the provider says
  the server's address changed, it connects again at once. While the next connection comes up, the app shows the
  devices and ports from the last one.

**On the iPad** the servers are a sidebar and the chosen server's page is beside it; the app opens on the server you looked at last. In a narrow window (Slide Over, a narrow Split View) it works like the iPhone: the list, then the server. All four orientations work, and the sheets open as panels in the middle of the screen.

**Shortcuts and Siri:** **Who's Online**, **Best VPN Server**, **Create Guest Pass**, **Start or Stop Server**
(for cloud servers), **Pause Device**, **Resume Device** and **Open Server**. With the app's lock on they ask for
Face ID, and pausing, stopping a server and making a guest pass ask first. There are no widgets: they need a paid
Apple account.

Set it up with **Settings → Other Devices → Export to Other Devices…** on the Mac. Tick **Include the Lightsail
key** for the Lightsail features, and **Include the Hetzner token** (or DigitalOcean's, Vultr's) for a server
there; each is asked for on its own, and goes only into the encrypted file. The same file sets up the Android, Windows and Linux apps:
**Copy to Android Phone** puts it in the Downloads of a phone on the cable. That needs USB debugging on in the phone's
developer options and Google's `adb` on the Mac (`brew install android-platform-tools`); or send the file any other way. More in [the iPhone and iPad notes](ios-app.md).

The iPhone app can only use Ed25519 keys. A server that you added with another kind, such as the RSA key Lightsail
gives by default, can't be ticked, and has **Make a New Key…** under it. That makes a new key, adds it to the server's
`authorized_keys` beside the present one, checks that it logs in, and then uses it on this Mac. The present key still
opens the server and is kept on the Mac as `~/.config/vpn-sync/keys/NAME.pem.old`. Devices you shared the server with
earlier get the new key when you share it again. In a terminal: `vpn-sync server newkey <server>`. A key with a
passphrase or a PuTTY `.ppk` key gets no such button; add the server with a key that ssh can use by itself.

The apps' icon is VPN Sync's picture, `app/logo.png`. To give a copy you build yourself a picture of your own, put it
at `app/logo.local.png` (kept out of git): the Mac app takes it by itself. For the iPhone, run `swift make-local-icon.swift`
in `ios/` and add `VPNSYNC_APP_ICON = AppIconLocal` to `ios/Local.xcconfig`; for Android, run
`multiplatform/scripts/android-icon.sh --mine` and add `vpnsync.icon=mine` to `multiplatform/local.properties`.

## Settings

Open with the gear or ⌘, for notifications, limit alerts, appearance, the iPhone export, and in **Cloud** the
Lightsail key, the Hetzner, DigitalOcean and Vultr tokens, and the Tencent Cloud, Alibaba Cloud and Huawei Cloud keys.

**Notifications** (**Settings → General**): **Device activity** is **Server alerts only**, **Connects only** or
**Connects & disconnects**. Disconnects are off by default. **Repeat cooldown** (off, 5 minutes, 15 minutes or
1 hour) keeps the same thing from showing again. A banner says whose the device is, where it connected from (and
from where before), how many are online and today's data. There is no banner for a reconnect within 15 seconds,
in the first 45 seconds after the Mac wakes, or for the same thing again within the cooldown.

**General** also has two switches for what a change
does on the way: updating the profiles saved in OpenVPN Connect on this Mac, and taking a snapshot at the provider
before an install or a port change. A field
there says which country an address is in. Both apps are in English and Simplified Chinese. To choose one: on the Mac,
**Settings → Appearance → Language**; on the iPhone, **Settings → Language**.

**Appearance** is Automatic, Light or Dark. Dark is a dusk backdrop from indigo to violet, Light a pale version of
it; purple is the accent in both, and every app has the same look: the Mac, the iPhone and iPad, Android, Windows
and Linux. Automatic follows the system.

**Lock VPN Sync** (**Settings → General**, off until you turn it on): VPN Sync then asks for Touch ID, an Apple Watch
or the Mac's password when it opens, after the Mac was locked, asleep or switched to another user, after a time
without use (1, 5 or 15 minutes or an hour; 15 minutes at first), and after **VPN Sync → Lock VPN Sync Now**. Until
then its windows are put away, with any sheet or question that was open on them, and a lock stands where the main
window was (a minimised one stays in the Dock, with a lock for its picture); the menu bar panel shows only the lock,
the number in the menu bar goes, and the menus' commands are greyed out. What it does by itself goes on: watching, notifications, limit alerts and scheduled backups.
Notifications still name devices as before; set **Device activity** to **Server alerts only** if that's too much.
Turning the lock off asks too. A Mac account without a password can't have it, and Settings says why.
The Windows app has the same lock with Windows Hello (your face, a fingerprint or the PIN; a PIN is enough), in its
**Settings**. The Linux app has none: there is no dependable way for it to ask for your password without a helper
installed as root, so its Settings says so rather than offer a lock that doesn't hold.
What the lock is: a cover over the app. It encrypts nothing, and the `vpn-sync` command and the files in
`~/.config/vpn-sync` aren't behind it, so anyone who can use your account can still read those, or turn the lock off
in the app's saved settings.

## Command line

```
vpn-sync [server...]                       sync profiles to the Desktop
vpn-sync --check [server]                  what a sync would change (changes nothing)
vpn-sync --add a,b,c <server>              add devices
vpn-sync --remove a,b <server>             remove devices
vpn-sync status | watch <server>           who's connected, once or live
vpn-sync usage | limits [server...]        data per device; only those with a limit
vpn-sync limit <server> <device> --daily 2GB --monthly 50GB --action alert|pause
vpn-sync expire <server> <device> <yyyy-mm-dd | 30d | never>    its last day with internet
vpn-sync pause <server> <device> [--until-next-month]    with the option, it has internet again next month
vpn-sync resume <server> <device>
vpn-sync guard <server> status | off | used [SIZE]      the overage guard, on the server itself
vpn-sync guard <server> on [--allowance SIZE] [--counts both|out] [--used SIZE] [--keep a,b]
vpn-sync guest <server> <device> [--clear]   mark a device as a guest pass, or not any more
vpn-sync guest-cleanup <server> status | off | DAYS    remove guest passes DAYS after their last day
vpn-sync guest-pass <server> [device] [--days N] [--limit SIZE] [--cap MBIT] [--label TEXT] [--json]    a visitor in one step
vpn-sync audit <server> [--harden]         security audit; --harden: apply safe hardening
vpn-sync web [--port N]                    a page in the browser, on this computer only (default port 8765)
vpn-sync alerts <server> set ntfy|telegram|webhook | status | test | off
vpn-sync alerts <server> watch <other server> | unwatch <other server>   tells when the other stops answering
vpn-sync alerts <server> heartbeat [<https address>] | heartbeat off      fetched every 5 minutes
vpn-sync label <server> <device> <text> | --clear         the name shown for it
vpn-sync person <server> list | set | limit | expire | pause | resume …
vpn-sync person <server> places <person> N | none [--action alert|pause]    how many of a person's devices at once
vpn-sync cap <server> <device> --down 20 --up 5 | --clear    Mbit/s
vpn-sync hours <server> <device> "1-5 07:00-22:00" | always  when it has internet
vpn-sync places <server> <device> [N | none] [--action alert|pause]    from how many places at the same time it may be in use
vpn-sync rekey <server> <device>           new keys on every VPN, settings kept
vpn-sync networks <server>                 what worked on each network, 7 days
vpn-sync split <server> <device>           profiles with Chinese addresses direct
vpn-sync to-tv <server> <device> [ADDRESS] its WireGuard profile, to the VPN Sync app on a TV
vpn-sync to-tv --servers [SERVER...]      your servers (or these), to manage them from that TV
vpn-sync update <server> status | check [--now] | apply xray|sing-box|all | security | tools
vpn-sync reality <server> status | site HOST | xhttp on [port] | off
vpn-sync reality <server> sites [HOST...] [--json]    which sites Reality could look like, tried from the server, quickest first
vpn-sync ssh-port <server> status | on [port] | off
vpn-sync ddns <server> status | duckdns <name> | cloudflare <host name> | own <host name> | off    a name instead of the IP
vpn-sync ipv6 <server> status | on | off     also reachable over the server's IPv6 address
vpn-sync sub <server> invite <device> [--hours N] | uninvite <device> | invites
vpn-sync sub <server> sites <device> [everything | but ITEM... | only ITEM... | server]    which sites use the VPN on it
vpn-sync sub <server> routing china-direct | global | streaming | status
vpn-sync sub <server> bypass list | add DOMAIN | remove DOMAIN | clear    domains that always go direct
vpn-sync at-home <server> [status] | setup linux|mac|router [--lan NETWORK] | code | scan | off    things at home, through the VPN
vpn-sync at-home <server> share NAME|ADDRESS on|off [NEW NAME] | who DEVICE|@PERSON...|none
vpn-sync disguise <server> [status] | stronger DEVICE... | standard DEVICE...    AmneziaWG's stronger disguise
vpn-sync two-servers <server> [status] | on DEVICE OTHER_SERVER | off DEVICE...    in through one server, out through another
vpn-sync ports [server...]                 ports, and each device's port
vpn-sync ports set <server> openvpn <port> [tcp|udp] | wireguard <port> | reality <port>
vpn-sync ports fallback <server> on | off  OpenVPN's second port
vpn-sync speed <server>                    latency, download, upload
vpn-sync report <server> [device] [--hours N]    the last 24 hours (up to 7 days): connects, drops and why, faults
vpn-sync backup <server> <file>            an encrypted backup: keys, devices, limits
vpn-sync backup --show <file>              when it was made, and what's in it
vpn-sync restore <server> <file> [--replace]    set up a server from it
vpn-sync addon <server> catalog | install <id> | uninstall <id>
vpn-sync addon <server> info <id>            a service's address; Pocket ID's one-time sign-in link
vpn-sync addon <server> hop hysteria2 on [from-to] | off
vpn-sync addon <server> count on | off | status    each device's data on Hysteria2, Shadowsocks and TUIC
vpn-sync sub <server> on --accept-tos | off | link <device> | rotate <device> | push <device> <other-server>
vpn-sync sub <server> page <device>     the device's own page: what it used and has left
vpn-sync sub <server> notice [set TEXT [--days N] | clear]    a message on every device's page
vpn-sync sub <server> contact [ADDRESS | clear]    where to ask you, on every device's page
vpn-sync service <server> <openvpn|wireguard|reality|all> <start|stop|restart|status>
vpn-sync server add | edit | install | list | remove | rename    add and edit take --instance for Lightsail
vpn-sync server newkey <server>            a new Ed25519 key, which an iPhone can use; the one before still works
vpn-sync server edit <server> --provider hetzner|digitalocean|vultr|none --provider-id <id>    where it is
vpn-sync server uninstall <server> [--dry-run] [--with-addons]    take VPN Sync off a server; its VPNs stay
vpn-sync server install <server> --reality also install VLESS + Reality
vpn-sync aws state | stop | start | allowance | static-ip | snapshot <server>
vpn-sync aws restart | console <server>    stop it and start it again; its page at Lightsail
vpn-sync aws policy [--delete]             the permissions the Lightsail key needs (--delete: with those for cloud delete)
vpn-sync cloud token set | remove <provider> | status    a provider's token (or its access key), in the Keychain
vpn-sync cloud list | policy <provider>    the servers a token reaches; what it needs
vpn-sync cloud delete <server> [--snapshots] [--dry-run] [--confirm NAME]    delete it at its provider, for good (Lightsail too)
vpn-sync cloud regions <provider> [--json]    the regions to make a server in
vpn-sync cloud sizes <provider> [--region R] [--json]    the sizes with their monthly prices
vpn-sync cloud create <provider> <name> --region R --size S [--dry-run] [--install] [--yes] [--json]    make a billed server
vpn-sync overview [server...] [--no-reach] [--no-allowance] [--json]    all servers in one list
vpn-sync idle [status] | set off|2|4|8|24 | keep [server on|off] | check | watch | auto on|off|status    idle auto-stop
vpn-sync best [server...] [--json]         the server to use right now
vpn-sync cloud state | stop | start | restart | allowance | snapshot | snapshots | firewall <server>
vpn-sync reboot <server>
vpn-sync tui                               every command here from menus, in the terminal
vpn-sync live <server> [--once]            who's connected and how fast, as a table that updates
vpn-sync traffic <server> [--days N]       data a day
vpn-sync trends <server> [device...] [--json]    this month against the last, the usual week, each month, who used the most
vpn-sync show <server> <device> [--open | --qr | --copy | --import]    its profiles, QR codes and links on this Mac
vpn-sync history [N] [--all]               the commands that were run from this Mac, and when
vpn-sync events <server> [--notify]        a line when a device connects or leaves, a VPN stops, memory runs low
vpn-sync online [server...]                how many devices are connected, in one line
vpn-sync reach [server...] [--interval SECONDS] [--notify]    which VPN ports answer from the network you're on
vpn-sync backups | backups now [server...] every server into the backups folder
vpn-sync backups set [--folder DIR] [--every day|week|off] [--keep N]    the plan
vpn-sync backups passphrase | backups auto on|off    their passphrase; by themselves every hour
vpn-sync iphone [server...] [--to FILE] [--airdrop] [--android] [--show]    the servers in a file for the iPhone, Android, Windows or Linux app
vpn-sync iphone --send FILE                copy that file to the Android phone on the cable
vpn-sync app [open|quit]                   is the Mac app running; open it; have it quit
vpn-sync prefs [language|appearance|units|group|warn|notify|limit-notify|menubar|live|pin|kind ...]    the app's choices, here and in the app
vpn-sync doctor [server...]                this Mac's setup and each server, checked
vpn-sync completion bash | zsh | install   tab completion; install adds the zsh lines to ~/.zshrc
vpn-sync version [--latest]                this version; --latest: whether GitHub has a newer one
vpn-sync server list | usage | limits | online | ports | doctor | version | update <server> status --json    one JSON document, for scripts
```

`vpn-sync help` lists everything. `install-mac.sh` puts it in `~/.local/bin`; add that to your `PATH`.

- **`vpn-sync doctor`** is where to start when something doesn't work. It checks this Mac (the command, the app,
  the AWS key) and each server: its SSH key and pinned host key, whether it answers, the version of its tools,
  services that have stopped, a full disk, a clock that's off, little memory without swap, and updates that wait.
  A line marked `!!` is something to fix, and ends with the command that does it; `--` is advice. It changes
  nothing. It also says, as advice, when a newer VPN Sync is out (see **What else it contacts**).
- **`vpn-sync version --latest`** says whether this is the newest VPN Sync: it asks GitHub's public list of releases
  for the newest one, with a 6 second limit, and says which version is out, its release page and how to update
  (the app from that page, `brew upgrade vpn-sync`, or `git pull` in VPN Sync's folder and then `./install-mac.sh`,
  as you installed it). Offline it prints the version, says it couldn't ask,
  and exits with 1. With `--json`: `{version, latest, newer, url, error}`; `newer` and `url` are `null` when it
  is the newest, and `latest`, `newer` and `url` are `null` with an `error` when GitHub couldn't be asked.
- **`vpn-sync cloud`** prints what the apps can read: `STATE=`, `IP=`, `STATIC_IP=`, `REQUESTED=`, `PORTS_CLOSED=` and
  the rest as `vpn-sync aws` does, `SERVER`, `SNAPSHOT`, `FIREWALL`, `RULE` and `TOKEN` lines with a tab between the
  fields (a `RULE` line ends with whom it lets in: `open` for all of IPv4 and IPv6, `open4`, `open6`, or `restricted`
  for only some addresses), and `UNSUPPORTED=static-ip` (or `allowance`, `list`) where a provider doesn't have something. A firewall
  that guards other servers too, with no yes given, prints `FIREWALL_SHARED=` with its id, its name and the others,
  and a port change then ends with exit code 3.
- **`vpn-sync server uninstall <server>`** takes VPN Sync off a server, and nothing a device is connected
  through stops. OpenVPN and WireGuard stay exactly as they are, with their profiles. So do VLESS + Reality and the
  add-ons VPN Sync installed: they keep running, but nothing manages them any more. What goes is what VPN Sync added
  around them: its tools and timers, its firewall block and speed caps (paused and capped devices are free again),
  its counters (with the counter of the sing-box add-ons' data; those it keeps start again for a moment without
  sing-box's API), limits and report data, the second SSH port, the alert settings, WireGuard's peer for the port
  checks, and its settings. **Subscriptions go too: every subscription address stops working.** `--dry-run` lists
  what would go and what stays and changes nothing; in a terminal it shows that list and asks before it goes on
  (`--yes` doesn't ask; a provider's firewall that guards other servers too still keeps the ports VPN Sync opened in it, unless its own question gets a yes). `--with-addons` also removes Reality and the add-ons VPN Sync installed, each with its own
  uninstall (never OpenVPN or WireGuard), and closes their ports in the provider's firewall, as removing one does. Backups in `/root/vpn-sync-backups` stay. This Mac keeps the server's
  entry and profiles: `vpn-sync server remove` forgets it, and **Set Up…** or `vpn-sync server install` puts the
  tools back. It can be run again; if something couldn't be taken out it says so and the tool stays for another try.
- **`--json`** with `server list`, `usage`, `limits`, `online`, `ports`, `doctor`, `version` and `update <server> status`
  prints one JSON document on stdout, for scripts: names in snake_case, sizes in bytes, times in epoch seconds,
  `null` for what isn't known. Messages and progress go to stderr, and the exit code is the plain command's: with
  several servers, one that doesn't answer is `{"name", "error"}` in its place, and the exit code is 1.
  - `server list`: `{"servers": [{name, host, last_ip, user, jump, provider, provider_id}]}`: `provider` is
    `lightsail`, `hetzner`, `digitalocean`, `vultr` or `null`
  - `usage`: `{"servers": [{name, at, day, devices, people, uncounted}]}`, `at` the report's time and `day` the
    server's date. A device is `{name, label, person, today_down_bytes, today_up_bytes, month_down_bytes,
    month_up_bytes, limit, paused, expires, expires_of_person, hours, cap, places}`: `limit` is `{daily_bytes,
    monthly_bytes, action}` (0: none), `paused` is `{reason, since, person}`, `cap` is `{down_kbit, up_kbit}`,
    and `expires` is its last day or its person's, whichever is first (then `expires_of_person` says who).
    `places` is `{now, networks, limit, action}`: from how many places it's in use when that's two or more (else `null`
    and `[]`), and its limit (`null`: none); the whole of `places` is `null` when there's neither.
    A person is `{name, limit, expires, places}`, `places` being `{limit, action}` or `null`; `uncounted` lists the VPNs whose data isn't in the numbers.
    `limits` is the same for the devices with a limit, a pause, a last day, hours, a cap or a limit of places.
  - `online`: `{online, paused, servers: [{name, online, paused}]}`
  - `ports`: `{"servers": [{name, listens, devices}]}`: `listens` is `{vpn, proto, from, to}` (one port: both the
    same), `devices` is `{name, vpn, from_ip, from_port}` for those connected now.
  - `doctor`: `{ok, problems, sections: [{name, checks: [{status, text}]}]}`: `status` is `ok`, `problem` (the lines
    marked `!!`) or `note` (`--`); the first section is This Mac, the others are servers.
  - `version`: `{version}`, `null` when the server tools it carries aren't there
  - `update <server> status`: `{name, reboot, security_updates, uptime_seconds, tools_version, tools_this_mac,
    memory_bytes, swap_bytes, updates: [{id, name, installed, newest, newer, urgent}]}`
  - `guard <server> status`: `{name, on, allowance_bytes, counts, used_bytes, month, provider_read_at, paused, kept}`
- **Completion:** `vpn-sync completion install` (in the app: **Tools → Set Up Tab Completion for zsh**) adds the
  lines to `~/.zshrc`, once. After that a tab completes commands, your servers, and a server's devices (those of
  its last sync). For bash, put `source <(vpn-sync completion bash)` in `~/.bashrc`. Homebrew's formula installs the
  completions too.
- **`vpn-sync web`** opens a small page for this computer's browser, with every server, sync, usage, the security
  audit and doctor. `--port N` chooses the port. The address it prints carries a key that is new at every start,
  and the page answers nothing without it. See [Privacy and security](#privacy-and-security).
- **`vpn-sync audit <server>`** prints the security audit: each check is ok, a warning or a failure. `--harden`
  applies the safe hardening first, then prints the audit again. It needs the server tools of 1.8.0; on older ones it
  says to run `vpn-sync server install <server>`.
- **`vpn-sync guest <server> <device>`** marks a device as a guest pass, for `vpn-sync guest-cleanup <server>
  status|off|DAYS`, which removes guests (DAYS is 1 to 365) after their last day. It removes only devices marked
  so. **Guest Pass** in the apps marks the device for you.
- **`vpn-sync guard <server> on`** turns the overage guard on. Lightsail, Hetzner and Vultr say what the allowance is and
  what is used; for another provider add `--allowance 1TB`, and `--counts out` where only data out counts. `--keep`
  names the devices it never pauses (the pinned ones when it's left out). `guard <server> used` passes on the provider's
  number again, for a server no Mac app looks after.
- **`vpn-sync pause <server> <device> --until-next-month`** pauses a device until the next month begins in the
  server's time zone, or until you resume it.
- **`vpn-sync live`** is the Live view for a terminal: each device with its VPN, where it connects from, since
  when, and how fast it's going now, with the server's health above. `--once` prints it and stops.
- **`vpn-sync show`** lists what a device has in the Desktop folder. With one link it copies it; `--qr` opens the
  QR codes, `--open` the folder, `--copy wireguard` puts a profile on the clipboard, `--import wireguard` (or `openvpn`) opens
  the profile in that app on this Mac.
- **`vpn-sync history`** is what was run from this Mac, by the app or in a terminal, newest last. `--all` adds
  what the app checks by itself.
- **`vpn-sync backups now`** backs up every server into the folder chosen in **Settings → Backups**, with the
  passphrase from this Mac's Keychain (macOS asks before it hands it over), and removes each server's oldest
  past the number to keep. Without the app: `--folder DIR`, and it asks for a passphrase.
- **Backups without the app:** `vpn-sync backups set --folder DIR --every day --keep 5` is the plan that
  **Settings → Backups** shows, `backups passphrase` puts the passphrase in the Keychain, and `backups auto on`
  has this Mac make the backups that are due every hour, also while the app is closed (**Also while VPN Sync is
  closed** in the app). The app and the command share one plan, so a backup is never made twice.
- **`vpn-sync events <server>`** prints a line when a device connects or leaves, a VPN stops or starts, memory or
  disk passes 90%, or the server can't be reached, until Ctrl-C. `--notify` also posts a notification, as the app
  does. **`vpn-sync online`** is the number from the app's menu bar: `4 devices online (tokyo 2, usa 2), 1 paused`.
- **`vpn-sync reach`** sends a real handshake to each VPN port from the network you're on, and says which answer
  and which are blocked on the way. `--interval 300 --notify` keeps checking, as the app does every 5 minutes, and
  says what changed. **`vpn-sync iphone`** writes the file for the iPhone, Android, Windows or Linux app; with `--airdrop` AirDrop's window opens for it, as the
  app's AirDrop… button does, with `--android` it goes to the Downloads of the Android phone on the cable, and with `--show` the Finder shows it. Both borrow the Mac app's program,
  so the app has to be installed.
- **`vpn-sync prefs`** are the app's own saved choices: language, appearance, MB/s or Mbit/s, devices under their
  person, pinned devices, what a device is, how full a limit is when it warns (`prefs warn 70`; `vpn-sync usage`
  then says "near its limit"), its notifications, the limits in its menu bar item, and live monitoring. Set here
  they change in the app, and the other way round.
  Light and dark also color the menus of `vpn-sync tui`. `vpn-sync prefs kind <server> <device>` without a
  kind says what the device is shown as, and whether you said so or it was worked out from its name and its
  OpenVPN app, as the app does.
  `vpn-sync live`, `vpn-sync usage` and the menus follow them.

## On Linux

`vpn-sync` runs on a Linux computer too, for what doesn't need a Mac app. It needs bash 3.2 or later, python3 (at
`/usr/bin/python3`), OpenSSH and curl, and openssl for backups. Debian, Ubuntu, Fedora and Arch do.

```bash
git clone https://github.com/HenryCooper86/vpn-sync.git
cd vpn-sync
./install-linux.sh
```

It puts `vpn-sync` in `~/.local/bin`, the server tools it uploads in `~/.local/share/vpn-sync/server`, and zsh's
completion in `~/.local/share/zsh/site-functions`. As root, or with `--system`, it uses `/usr/local` instead. It never calls
sudo. If a program is missing it says which, with the package for apt and for dnf, and installs nothing. It also says
whether `~/.local/bin` is in your PATH. `./install-linux.sh --uninstall` takes away those files and leaves
`~/.config/vpn-sync` alone. `vpn-sync doctor` checks this computer, as it does a Mac.

- **What works:** everything the command does that isn't about the Mac's apps: servers, sync, devices, usage and limits,
  ports, add-ons, backups and restores, alerts, cloud providers, the menus (`vpn-sync tui`), `doctor`, `--json` and
  completion. Profiles go to `~/Desktop/<server>-<ip>/`, as on a Mac. The folder is made if it isn't there.
- **What doesn't:** the menu bar app, `vpn-sync app`, `vpn-sync iphone` and `vpn-sync reach` use the Mac app's own
  program, so on Linux they say "that needs the Mac app", and the menus leave them out. `vpn-sync show <server> <device> --import` has no OpenVPN
  Connect or WireGuard app to open the profile in: it says where the file is, and you import it by hand. After an IP
  change nothing rewrites profiles that other programs saved, and there is no Mac to AirDrop from.
- **Clipboard, folders, notifications:** `show --copy` uses `wl-copy`, `xclip` or `xsel`, `show --open` and `--qr` use
  `xdg-open`, and `events --notify` uses `notify-send`. Without one of them that command says so, and the rest goes on.
- **Secrets:** the AWS key, the providers' tokens and the backups' passphrase go to the desktop's keyring, through
  `secret-tool`, when it is installed and answers (a desktop session, a keyring that is unlocked). Otherwise each
  goes into a file in `~/.config/vpn-sync/secrets/`: the folder only you can open, the files only you can read.
  A file there is as protected as an SSH key or `~/.aws/credentials`, and no more: whoever can read your home folder can
  read it. A secret is never printed, and never in a command line that `ps` can show. `vpn-sync doctor` says which of
  the two is in use, and so does `vpn-sync aws status`. `VPNSYNC_SECRET_STORE=file` in the environment asks for the files.
  The first secret saved records which of the two holds them, in `~/.config/vpn-sync/secret-store`, and from then on
  that one is used: when the keyring is recorded and doesn't answer (locked, or no desktop session), a command that
  needs a secret stops with one line that says so, rather than looking in the files. Unlock it, or run the command
  once with `VPNSYNC_SECRET_STORE=file` (or `secret-tool`), which records that one from then on.
- **Settings:** what the Mac keeps with the app (`vpn-sync prefs`: language, units, pinned devices…) is one file,
  `~/.config/vpn-sync/prefs`, of `key=value` lines. There is no Mac app to share it with.
- **Backups by themselves:** `vpn-sync backups auto on` adds a systemd user timer and its service to
  `~/.config/systemd/user/`, which makes the backups that are due every hour while you are logged in
  (`loginctl enable-linger` lets it run when you aren't). `auto off` takes away exactly those two files. If `systemctl --user`
  doesn't answer (a container, a server without a user session), it installs nothing and prints the one crontab
  line that does the same.

## Three ways in

Everything is done by one program, `vpn-sync`. The Mac app runs it for you, the menus in the terminal build its
commands from your answers, and you can type them yourself. So the three can do the same things, and a test
keeps them in step: every command and option in `vpn-sync help` has to be in the menus, and has to be run by the
Mac app or have a named place there.

**Menus in the terminal:** `vpn-sync tui`, or **Tools → Open Menus in Terminal** in the app. Arrows or `j` `k`
move, Return opens, `←` or Esc goes back, `/` finds an entry by name, `q` quits. The last line shows the command
an entry runs, and after it has run, the command as it was typed for you, so the menus also teach the commands.
Ctrl-C stops a command and returns to the menu. The menus are in English or Chinese, whichever the app is in
(`vpn-sync prefs language`); `/` finds an entry by its name in either. What commands print is English.

**Tools menu in the app:** **Check Setup…** (`vpn-sync doctor`, with a mark on each line), **Am I Protected?**,
**Privacy & Protection…**,
**Check** (⇧⌘R), **All Servers Overview…** (⇧⌘A), **Create Cloud Server…**, **Multi-Server Links…**,
**Sync All Servers**, **Check All Servers**, **Command History…**, **Move or Restore Server…**,
**Open Menus in Terminal**, **Command Reference…** (what `vpn-sync help` says, with a field to find a word) and
**Set Up Tab Completion for zsh**.

**Help menu in the app:** **How VPN Sync Works** opens the website's page on how it all fits together (its
technical twin is [architecture.md](architecture.md)), and **VPN Sync Website** its home page, in the app's
language. On the iPhone both are in **Settings**; on Windows and Linux in **Help**.

| To do | Mac app | Menus (`vpn-sync tui`) | Command |
|---|---|---|---|
| Sync profiles, or see what would change | the title bar's status button (⌘R), and Check in its right-click menu; **Tools → Check**, **Sync All Servers**, **Check All Servers** | *server* → Sync, Check | `vpn-sync`, `vpn-sync --check` |
| Who's connected, how fast | Devices and Traffic tabs | *server* → Live | `vpn-sync live`, `watch`, `status` |
| Data a day | Traffic tab | *server* → Traffic | `vpn-sync traffic` |
| This month against the last, the usual week, each month | Traffic tab → **Trends** | *server* → Trends; *device* → Its trends | `vpn-sync trends` |
| Add, remove, rekey a device | **+**, the device's menu | *server* → Devices, *device* | `--add`, `--remove`, `rekey` |
| A device's QR codes, links, files | the device's card | *device* → Its profiles, links and QR codes | `vpn-sync show` |
| Limits, last day, hours, speed cap, pause | the device's settings | *device* | `limit`, `expire`, `hours`, `cap`, `pause` |
| People | **People…** | *server* → People | `vpn-sync person` |
| Places at once, and a person's devices at once | the device's **…** menu → **Places at Once…**; **People…** → a person's **…** menu → **Devices at Once…** | *device* → Places at once…; *server* → Devices at once for a person… | `vpn-sync places`, `vpn-sync person … places` |
| The connection report, up to 7 days | **24-Hour Report…**, with 24 hours, 3 days or 7 | *server* → Reports | `vpn-sync report --hours N` |
| Ports, and the cloud's firewall | **Ports** → Change Ports…, Allow Them in the Lightsail (Hetzner, DigitalOcean, Vultr) Firewall | *server* → Ports | `vpn-sync ports` |
| Dynamic DNS: a name that follows the IP | **Manage servers** (the button beside the server's name) → Edit… → Dynamic DNS | *server* → Dynamic DNS | `vpn-sync ddns` |
| Also reach the server over IPv6 | **Manage servers** → Edit… → IPv6 | *server* → IPv6 | `vpn-sync ipv6` |
| Start, stop, restart a VPN or an add-on's service | the VPN's menu; **Power** | *server* → Services | `vpn-sync service` |
| Add-ons | **+** next to the VPNs | *server* → Add-ons | `vpn-sync addon` |
| Subscription address, setup link, one address for several servers | **Subscription Address…** | *device* → Its address, Add it to an address on another server… | `vpn-sync sub` |
| A device's VPN that turns itself on | the device's **…** menu → **Connect Automatically…** | *device* → Connect automatically… | `sub invite --auto` |
| Whether this Mac is protected | **Tools → Am I Protected?** | | |
| Routing preset for a subscription | the subscription's settings | *server* → Subscription routing… | `sub routing`, `sub bypass` |
| A device's own page; a message and a contact on all of them | **Subscription Address…** → Open, Copy Link, **Message…** | *device* → Its own page; *server* → Subscriptions | `sub page`, `sub notice`, `sub contact` |
| A device for a visitor; removing guests by themselves | **Guest Pass…** in the devices' **…** menu; **Tools → Privacy & Protection… → Security** | *device* → A guest pass; *server* → New guest pass…, Guest pass auto-cleanup… | `guest-pass`, `guest`, `guest-cleanup` |
| The overage guard | **Traffic** → the data allowance card | *server* → Overage guard, Turn the overage guard on… | `vpn-sync guard` |
| Devices apart, encrypted DNS, fewer logs, the provider's address hidden | **Tools → Privacy & Protection…** | *server* → Privacy | `vpn-sync privacy` |
| Things at home, through the VPN | **Tools → Reach Home…** | *server* → Reach Home | `vpn-sync at-home` |
| In through one server, out through another | the device's **…** menu → **Two Servers in a Row…** | *server* → Two Servers | `vpn-sync two-servers` |
| Its profile to a TV | the device's **…** menu → **Send to TV…** | *device* → Send to TV… | `vpn-sync to-tv` |
| This Android phone itself on the VPN | Not on the Mac: the Android app, **Use the VPN on This Phone** | | |
| This Linux computer itself on the VPN | Not on the Mac: the Linux app, **Use the VPN on This Computer** | | |
| This Windows computer itself on the VPN | Not on the Mac: the Windows app, **Use the VPN on This Computer** | | |
| This Mac or iPhone itself on the VPN | Not yet ([why](#the-vpn-on-your-mac-and-iphone)): use WireGuard's app | | |
| AmneziaWG's stronger disguise | **Tools → Stronger Disguise…** | *server* → Disguise | `vpn-sync disguise` |
| Which sites use the VPN on a device | the device's **…** menu → **Choose Sites…** | *server* → Subscriptions | `sub sites` |
| Security audit, safe hardening | **Tools → Privacy & Protection… → Security** | *server* → Security audit… | `vpn-sync audit`, `audit --harden` |
| Updates: tools, Xray, sing-box, all at once | Traffic tab → **Upkeep** | *server* → Updates | `vpn-sync update` |
| Backups, restore | **Settings → Backups** | Backups; *server* → Backup | `backup`, `backups`, `restore` |
| Backups by themselves | **Settings → Backups**: Back up, Also while VPN Sync is closed | Backups → By itself | `backups set --every`, `backups auto on` |
| Alerts the server sends by itself, servers watching each other, a heartbeat | **Settings → Alerts** | *server* → Alerts | `vpn-sync alerts` |
| What happens, as a notification | **Settings → General** → Notifications | *server* → What happens, as it happens | `vpn-sync events --notify` |
| How many are online, at a glance | the menu bar | How many are online | `vpn-sync online` |
| Which ports answer from this network | **Ports**, checked every 5 minutes | Do the VPN ports answer from here?, Keep checking the ports… | `vpn-sync reach`, `--interval 300` |
| Open the Mac app, quit it | the menu bar item → Open VPN Sync, Quit | The Mac app… | `vpn-sync app open`, `app quit` |
| The servers for your other devices (iPhone, Android, Windows, Linux) | **Settings → Other Devices** → Export to Other Devices…, then AirDrop…, Copy to Android Phone or Show in Finder | Export to other devices… | `vpn-sync iphone`, `--airdrop`, `--android`, `--show` |
| Language, appearance, units, devices under their person | **Settings → Appearance**; the chart's Units; Group by Person | How things look | `vpn-sync prefs` |
| Pin a device, say what it is | the device's menu | *device* → Pin it, What it is… | `prefs pin`, `prefs kind` |
| When a limit warns, notifications, limits in the menu bar, live monitoring | **Settings → Limits** and **General** | How things look | `prefs warn`, `prefs notify`, `prefs limit-notify`, `prefs menubar`, `prefs live` |
| A profile into OpenVPN Connect or WireGuard on this Mac | the device's menu → Import … Profile on This Mac | *device* → Open a profile in its app… | `show <server> <device> --import` |
| What a stop or a static IP would do | said in the question of **Stop Server…** and **Make IP Static…** | *server* → Lightsail, with `--dry-run` ticked | `aws stop --dry-run` |
| Tab completion | **Tools → Set Up Tab Completion for zsh** | Set up completion for zsh | `vpn-sync completion install` |
| The commands themselves | **Tools → Command Reference…** | Every command | `vpn-sync help` |
| Stop, start, restart the server; static IP; console | **Power** | *server* → Lightsail | `vpn-sync aws`, `reboot` |
| The same on Hetzner, DigitalOcean or Vultr; its firewall | **Power** and **Ports** | *server* → Cloud | `vpn-sync cloud` |
| A provider's token, the servers it reaches | **Settings → Cloud**; the list in **Manage servers** → Edit… | Cloud tokens | `vpn-sync cloud token`, `cloud list` |
| Stop a cloud server that nothing uses | **All Servers Overview…** → Idle auto-stop | Idle auto-stop | `vpn-sync idle set`, `idle check`, `idle auto on` |
| All servers in one list; the best one right now | **Tools → All Servers Overview…** (⇧⌘A), **Best Server Now** | Overview of all servers, Best server right now | `vpn-sync overview`, `vpn-sync best` |
| Make a server at a provider, with its price first | **Tools → Create Cloud Server…** | Make a server | `vpn-sync cloud regions`, `cloud sizes`, `cloud create` |
| Check the whole setup | **Tools → Check Setup…** | Doctor | `vpn-sync doctor` |
| Whether a newer VPN Sync is out, and install it | **Settings → General** and a server's **Upkeep** card, with **Update** and **Release Page**; **Check for new versions** turns it off | Is there a newer version? (**Update** on Android, Windows and Linux) | `vpn-sync version --latest` |
| What was run | **Tools → Command History…** | History | `vpn-sync history` |
| Add, edit, set up, rename, remove a server; take VPN Sync off one | **Manage servers** (the ⋯ menu: Take VPN Sync Off…) | Add a server…; *server* → Its entry on this Mac | `vpn-sync server` |
| Delete a server at its provider, for good | **Manage servers** (the ⋯ menu: Delete at Lightsail…) | *server* → Lightsail, or Cloud → Delete the server… | `vpn-sync cloud delete` |

Where they differ is in how a thing is shown, not in what can be done:

- A chart in the app is drawn with characters in the terminal: `vpn-sync traffic` draws a bar a day, and
  `vpn-sync live` a small chart of each device's last speeds next to its speed now.
- Light or dark (`vpn-sync prefs appearance`) is the app's windows and the menus alike. On automatic the app
  follows the Mac, and the menus the terminal they are in.
- `--raw`, `status`, `watch` and `probe-info` print what the apps read. In the app they are the views themselves.
- The iPhone and iPad app, and the Android, Windows and Linux app, watch and control, and look after the server (audit, alerts, dynamic DNS, backups, the overage guard); neither installs anything on a Mac. [What the iPhone app does](ios-app.md), [the Android, Windows and Linux app](multiplatform-app.md)

## How it works

| Where | What |
|---|---|
| `vpn-sync` | The Mac command. Finds each server and connects over SSH with a pinned host key, sharing one connection so most actions take about a second |
| `app/` | The Mac app (SwiftUI). Runs `vpn-sync`; logs commands to `~/.config/vpn-sync/history.log` |
| `ios/` | The iPhone and iPad app (SwiftUI), with its own SSH client on swift-nio-ssh |
| `shared/` | Code both apps share: live data, probes, Lightsail, the encrypted export |
| `server/install.sh` | Installs the tools, and the VPNs that are missing |
| `server/bin/` | Small tools on the server: status, usage, devices, profiles, ports, add-ons |
| `server/addons/` | One script per add-on |

The VPN installs stay as their scripts left them; VPN Sync adds its tools beside them, and `vpn-sync server uninstall` takes those away again. Removed
profile files are kept on the server in `/root/vpn-sync-backups/`.

## Privacy and security

- **Your servers only:** SSH with pinned host keys. VPN Sync has no account, no server of its own and
  no telemetry.
- **What else it contacts:** Lightsail, if you add a key, and Hetzner, DigitalOcean, Vultr, Tencent Cloud, Alibaba
  Cloud or Huawei Cloud, if you add a token or a key for one. Nothing is sent to a provider you haven't given one. Servers ask a public service for their own
  IP (checkip.amazonaws.com, then ipify.org or no-ip.com), and download software you install from its makers
  and GitHub. Subscriptions and Pocket ID use Let's Encrypt. The Mac refreshes the country table from GitHub about once a month.
  A server you set up to watch another connects to that server's SSH port every minute (nothing is sent), and one
  with a heartbeat fetches the address you gave it every 5 minutes.
  With dynamic DNS on, the server talks to its provider (DuckDNS or Cloudflare's API) when its IP changes and once
  a day, and when you turn it on it asks public DNS resolvers (Cloudflare's and Google's, over HTTPS) whether the
  name leads to it; later it asks them only when its own resolver gives no answer for the name. With a name of
  your own, no DNS provider is contacted: the server looks the name up with its own resolver, and asks the public
  ones only when you turn it on and when its own resolver gives no answer. With IPv6 on, the server also asks a public address service over IPv6 (api6.ipify.org, then
  ipv6.icanhazip.com) for its IPv6 address. With Encrypted DNS on, the server sends the site names its devices look
  up to the service you chose (Quad9, Cloudflare, Mullvad or AliDNS). **Am I Protected?** asks public services
  which address they see, only when you open it: 1.1.1.1 and checkip.amazonaws.com, and for IPv6 Cloudflare and
  api6.ipify.org.
- **A newer VPN Sync:** once a day while the Mac app is open, it asks GitHub's public list of releases
  (api.github.com) for the number of the newest one, so that it can say when one is out. Nothing is sent but that
  request: no account, no token, nothing about you or your servers. **Settings → General → Check for new versions**
  turns it off: the app doesn't ask, and the commands it runs for you don't either. In a terminal,
  `vpn-sync version --latest` and `vpn-sync doctor` ask when you run them; `doctor` gives up after 3 seconds, and
  says nothing when it can't ask. The Android, Windows and Linux app asks the same way, once a day while it is
  open, and has the same switch in **Settings → Check for new versions**; its sample never asks. The TV app asks when
  you open it, once a day at most; it has no switch. The iPhone and iPad app never asks.
- **Update:** nothing is downloaded until you press **Update** beside a newer version. Then the app downloads from
  github.com the release's list of files and its signature, and then its own file. It installs that file only when the
  list is signed with VPN Sync's key and the file is the one listed; otherwise it deletes it and says why. On a Mac the
  app replaces itself and opens again. On Android, Android asks first (the first time also to let VPN Sync install
  apps), and you open the app again yourself; on a TV its VPN is off for a moment and comes back by itself. On Windows the app closes, installs the update and opens again. On Linux
  the `.deb` or `.rpm` asks for your password; a `.tar.gz` folder is replaced. A copy that can't replace itself (a Mac
  app in Downloads or on the disk image, a Linux app installed another way) has only **Release Page**. The iPhone and
  iPad app has no Update button.
- **Country flags** come from that offline table; no device address is looked up online.
- **A trail on the device:** when something goes wrong (a command that failed, a connection that was refused,
  a backup that wasn't made), the apps write a line to the system log of that Mac or iPhone. Server names are
  marked private there, and no key, passphrase or address is written. Nothing leaves the device. On the Mac:
  `log show --last 1h --info --predicate 'subsystem == "local.vpn-sync"'`, or Console.app. For the iPhone:
  Console.app on a Mac it's connected to by cable, with `subsystem:local.vpnsync.phone` in the search field.
- **Keys:** on the Mac in `~/.config/vpn-sync/`, readable by you; the Lightsail key and the providers' tokens are
  in the Keychain, and a token reaches curl on its input, never on its command line. On Linux they are in the desktop's keyring or, without one, in
  files only you can read ([On Linux](#on-linux)). The Mac app's export to other devices carries the Lightsail key or
  a provider's token only when you tick it (**Include the Lightsail key**, **Include the Hetzner token** and so on);
  `vpn-sync iphone` includes the saved ones unless you add `--no-key`.
  On the iPhone or iPad in its Keychain, on that device only; Face ID locks the app, not the Keychain items.
- **The app lock** (Mac, iPhone, iPad, Android, Windows) covers the app, not your data: nothing is encrypted by it.
  On a computer the `vpn-sync` command and the files in `~/.config/vpn-sync` (and the Windows app's own folder) aren't
  behind it, and notifications go on naming devices while the Mac app is locked. The Linux app has no lock
  ([Settings](#settings)).
- **Phone export:** encrypted (AES-GCM) with a passphrase shown once.
- **Backups** are encrypted on the Mac (AES-256, with HMAC-SHA256 and PBKDF2) and hold every key of the server.
- **Labels and people's names** stay on your servers and in your apps.
- **A setup link** holds a device's VPN keys: whoever opens it first gets them. The server keeps only a hash of
  the link, and the page loads nothing from anywhere else.
- **Updates** of Xray, sing-box and Pocket ID come from their GitHub releases. A server asks for the newest versions once a day.
- **Blocking alerts** use a WireGuard peer made only for them on each server. It isn't a device and
  carries no traffic.
- **The 24-hour report** keeps 7 days on the server, readable by root. Of a device's address it keeps
  only the network (203.0.113.0); the full one only while an OpenVPN connection is open, and for 15 minutes
  after. Removing a device removes its record.
- **Alerts from the server** go through the service you choose, which can read them: they name the
  server and the device, never where it connects from. The address is kept on the server, readable by
  root, and not on the Mac. A heartbeat address is kept the same way; it is a secret too, and only its host is
  ever shown. Alerts about a watched server name it by its VPN Sync name, not its address.
- **The web page** (`vpn-sync web`) listens on 127.0.0.1 only, so nothing on your network or the internet can reach
  it. Every request must also name 127.0.0.1 or localhost as its Host, which stops a web page you open from
  driving it through a name that points back to your computer, and must carry the key that is in the page's own
  address. The key is new at every start. It can run a sync, the usage list, the security audit and doctor, and
  nothing else.
- **Safe hardening** (**Apply Safe Hardening**, `vpn-sync audit <server> --harden`) makes the files that hold keys
  and secrets readable by root alone, turns MPTCP off in the kernel, and turns off SSH password logins when a key login is set up. It doesn't touch
  firewalls, ports, folders or VPN settings, and it doesn't check anything beyond SSH, fail2ban, updates,
  permissions, key age, MPTCP and open TCP ports. Servers still download software as before; the downloads of 1.8.0 are
  checked against their SHA-256 as they arrive.
- **Create Cloud Server…** talks to the provider you choose with the token or key you saved, and keeps the new SSH
  key in the same place as your other keys.
- **Subscription addresses** hold a device's VPN secrets. Treat them like passwords;
  **New Address…**, or `vpn-sync sub <server> rotate <device>`, replaces one.

## Limits worth knowing

- **Usage and limits** count OpenVPN, WireGuard, Reality and AmneziaWG data. Hysteria2, Shadowsocks and TUIC are
  counted when counting is switched on for the server (**Count Data** in the **+**), with the last second of each
  open connection missed when they restart. A VPN from your own script isn't counted. The limit's window names
  those on the server that aren't. When Xray restarts (a device
  added or removed, a pause), up to a minute on Reality isn't counted. A pause (by hand, at a limit or after a last
  day) also takes the device out of Reality and the add-on VPNs, which restarts them. Everyone on Reality is then without it for
  about 6 seconds, and their open downloads break off: Xray looks at its cover site first. So does adding or removing a device. A
  VPN from your own script isn't covered; remove the device to cut that off. Devices on Reality can't reach
  ports 29810 to 29899 on any host: the counter talks to sing-box there.
- **Places at once** can miss sharing and can, more rarely, see it where there's none:
  - People behind one router, or on one provider's nearby addresses, are one place.
  - Someone who has the profile but isn't using it isn't seen.
  - WireGuard and AmneziaWG remember one address per device: a second user who does little may be missed, and three can
    look like two.
  - A provider that moves a phone between distant address ranges can make it look like two places.
  - Hysteria2, Shadowsocks and TUIC need **Count Data**. VPNs from your own scripts, and devices coming through another
    server (**Two Servers in a Row**), aren't counted.
  - A pause takes the device out of Reality and the add-on VPNs, which restarts them: everyone on them reconnects.

  A device that's already paused for another reason doesn't count towards a person's number. The server has only been
  tried against stand-in and test clients, not against real sharing on real carriers: start with **Only tell me**.
- **Speed caps** cover WireGuard and OpenVPN only. **AmneziaWG** isn't capped or filtered by AdGuard Home;
  a pause does stop it.
- **Removing a device** revokes its OpenVPN certificate, which can't be undone, and ends its
  subscription address at once. If it's connected over OpenVPN, that restarts for a few seconds so it's
  cut off now; the others reconnect by themselves.
- **What was there stays:** an Xray or AdGuard Home that VPN Sync didn't set up, and profiles of other
  servers in the same folder, are left alone.
- **Subscriptions** need TCP 80. With AdGuard Home on it, remove that, turn subscriptions on and install
  it again (its panel is then on port 3001). **Pocket ID** needs TCP 80 the same way.
- **OpenVPN speeds** update once a minute, with its status file. Connects show within seconds.
- **A WireGuard device** counts as connected while its last handshake is under 3 minutes old.
- **Phones and TVs** can't be updated remotely: after an IP change they need their profile again, unless dynamic
  DNS is on and their profile has the name (a name of your own, once you have pointed it at the new IP).
- **IPv6 and profiles:** without dynamic DNS only OpenVPN profiles hold the IPv6 address (as a second one, after
  the IPv4 address). WireGuard profiles and the links stay on IPv4.
- **Idle auto-stop** saves no money: providers bill a stopped server, and a Lightsail server without a static IP
  gets a new address when it starts again, unless it has dynamic DNS with DuckDNS or Cloudflare. It only counts
  time this Mac watched the server without a break, so a night of sleep or a lost connection starts the count
  again.
- **Cloud providers:** only Lightsail has run with a real account. Hetzner, DigitalOcean, Vultr, Tencent Cloud,
  Alibaba Cloud and Huawei Cloud were built from their documentation and tested against stand-ins, so check the
  provider's console after a change there.
- **Create Cloud Server…** only makes a bare Ubuntu 24.04 server. Add it with **Add Server…** and set it up with
  **Set Up…**. It has not been run against real provider accounts yet, so check the provider's console for what it
  made.
- **Link quality** and **Traffic by hour** need the server tools of 1.8.0. Update the server's tools first
  (**Upkeep → Update**, or `vpn-sync server install <server>`).
- **macOS** asks once for access to the Desktop folder and for notifications.

### IKEv2 (IPsec)

It was supported until November 2026. A server that still runs it keeps it, but VPN Sync no longer
manages it: removing a device there doesn't revoke its IKEv2 certificate. VPN Sync warns you and
names the command.
