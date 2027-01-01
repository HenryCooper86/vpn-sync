# Release notes

## 1.25.0 (1 January 2027)

- **A new key for a server whose key an iPhone can't use**, such as the RSA key Lightsail gives by default. The iPhone
  app can only use Ed25519 keys, and no other key can be turned into one, so such a server couldn't be exported. In
  **Settings → Other Devices**, the server now has **Make a New Key…**: VPN Sync adds a new key to the server beside
  the present one, checks that it logs in, and uses it from then on. The present key keeps working, so nothing that has
  it is shut out, and it is kept on the Mac beside the new one. Devices you shared the server with earlier get the new
  key when you share it again. In a terminal it is `vpn-sync server newkey NAME`. The export also says what the key is
  (RSA, ECDSA, PKCS#8, PuTTY or one with a passphrase) instead of only that it isn't in OpenSSH format.
- **Choose what to connect with** on an Android phone or TV: **WireGuard**, as before and unless you choose another;
  **AmneziaWG**, which is WireGuard in disguise for networks that block it, with the standard or the stronger disguise;
  **Reality**, which looks like a visit to an ordinary website; **Hysteria2**, for poor connections;
  **Shadowsocks**; or **OpenVPN**, the oldest, which is slower but works in many places. The server needs to have the
  type: AmneziaWG, Hysteria2 and Shadowsocks are add-ons. On the phone
  it's **Connect with** in **This Phone**, for each server; **Look for Other Types** finds a type the server got
  since, and a chosen type that has come back. If the chosen type is gone from the server, the app says
  so and doesn't switch to WireGuard by itself. Turning on the stronger disguise for this phone leaves it connected
  until its new profile is there. With any type but WireGuard the phone goes straight to the server, not through
  another one first. The Linux and Windows apps still connect with WireGuard only, and the Mac and iPhone are as they
  were.
- **With Reality, Hysteria2 and Shadowsocks**, IPv6 is blocked rather than carried, names are looked up at 1.1.1.1
  and 8.8.8.8 through the tunnel, and a change of network cuts the connections that are open, which apps then make
  again. Reality doesn't carry UDP to port 443, so a browser goes over TCP instead of QUIC. A ping is answered on
  the phone itself and a connection seems to open at once, whether the server is there or not, so they say nothing
  about the server: **Connected** in the app does, as it is shown only once a real answer has come back through the
  tunnel. A wrong key shows as **No Answer** after about 15 seconds, a server that stops within 3 minutes. Reality
  over XHTTP and TUIC aren't among the types (TUIC's client code is under the GPL).
- **With OpenVPN**, the phone or TV uses the device's own profile from the server, the `.ovpn`, and needs no other app.
  A server with a UDP and a TCP port is tried over UDP first, then over TCP. The first answer gets 15 seconds, or 27 or
  39 when the profile has two or three addresses; then the app says **No Answer** and goes on trying until
  **Disconnect**. Nothing gets out past the VPN while it connects, and a change from Wi-Fi to mobile data is followed
  within a few seconds. A server that had a public IPv6 address when OpenVPN was set up carries IPv6 too; with any other,
  IPv6 is refused at once rather than carried outside.
  Always-on VPN with the block, the notification's figures, the tile, the choice of apps and connecting when the phone
  starts work as with the other types. When a connection ends for good the app says why: the server's certificate isn't
  the profile's, the server no longer takes this device's profile, the server's OpenVPN is set up in a way VPN Sync
  can't use, or the server ended the connection. If it was connected before, still nothing gets out: the app says
  **No Answer** with the reason, and there is no internet. What ends that: a connection that works, another type once its tunnel is up, **Disconnect**,
  **Get Its Profile Again** or new keys (the app asks first), removing the server or this device from it, a Wi-Fi you trust when
  that setting is on and Always-on VPN isn't, or another VPN app. That app then keeps the VPN until you press **Connect** or,
  with **Connect away from Wi-Fi you trust** on, until the phone comes to another Wi-Fi or mobile data that isn't
  trusted while no other VPN is up. Pressing **Connect** there opens nothing on the way, also when the
  server's name isn't found. Nor does choosing another type; but once that type's tunnel is up, answered or not, it's a
  connection like any other: nothing gets out past it, and what you choose after it can let things out for a few seconds.
  **Get Its Profile Again** has to turn the VPN off to fetch the profile, and says so before it does; if the new one never
  connects, the VPN ends up off. As the phone goes over from UDP to TCP while
  connected, or is connected again after that, something can get out for a few milliseconds, about a tenth of a second
  when the choice of apps is another one; Android's own block closes that too. An app from the choice of apps that is
  uninstalled meanwhile ends no connection. Only a profile as VPN Sync's server writes it is taken. One with other
  lines, added by hand or written by another server, can't be used.
- **After Android ended the app while it was connected**, or restarted with **Connect when this phone starts** on: with
  OpenVPN nothing gets out from the moment the app is back until it's connected or you disconnect. The other types are as
  before: with a server given by its address nothing gets out once the tunnel is up, which is at once; with one given by a
  name everything is outside until the name is found. Android starts the app again
  between half a second and two seconds later when tried; until then everything is outside. A device whose clock is behind
  after a restart first gets the time, outside the VPN.
- **Disconnect works at once while the server's name is looked up**, with every type, and nothing connects afterwards. It
  could take half a minute with a name server that doesn't answer.
- **The apps read the server's links strictly**: only what a VPN Sync server writes is taken. A Hysteria2 link has to
  carry the server's certificate (`pinSHA256`), which links from server tools of before 5 December 2026 don't. An
  update of the server tools (**Set Up This Server…**) now writes the add-ons' links again, so such a link gets it.
  No key changes and nothing restarts.
- **The Android apps run their VPN with libraries and a service of their own** now, for every type. Always-on VPN,
  Block connections without VPN, the choice of apps, the tile and the notification work as before. One library holds
  WireGuard's code, AmneziaWG's and the parts of Xray that Reality, Hysteria2 and Shadowsocks need; a second, about
  5.7 MB of each app, has OpenVPN's own client (openvpn3 with OpenSSL). The phone's app and the TV's are now about
  48 MB each, up from about 32 MB. 32-bit x86 Android devices are no longer supported; arm64, 32-bit ARM and x86_64
  are.
- **The other types go to a TV too**, from the Android, Windows and Linux app, which let you choose when the device has
  more than one. A TV that has more than one has its own **Connect with** row, and that is where its type is switched:
  sending a profile again, from the Mac too, doesn't switch it. While it is set to another type than WireGuard for a
  server, a profile for another device of that server is added but not switched to. A link or an OpenVPN profile
  whose server has an address on a home network isn't taken by a TV. With a name that leads to one, the TV says that the
  server's name wasn't found; WireGuard and AmneziaWG work there. The Mac app, the command and the iPhone send WireGuard for now. A TV with an older VPN
  Sync says it is too old for the other types.
- **The TV takes only profiles written the way the servers write them** now. One with settings added by hand is refused.
- **Licences**: a page in the Android apps with the licences of the open-source code inside their VPN. On the phone in
  **Settings**; on the TV in its settings, and on the first screen while it has no servers. Four parts, Xray-core, its
  REALITY code, a small scripting bridge it uses (gopher-luar) and openvpn3, are under the Mozilla Public License 2.0;
  the page says where their source is. openvpn3 has one small change of VPN Sync's, which is public in the repository:
  a packet that the system doesn't take at once is dropped, because waiting for it could hang the connection, and
  **Disconnect** with it, under heavy sending. OpenSSL is there under the Apache License 2.0 and Asio under the Boost
  Software License 1.0. Nothing under the GPL or the LGPL is in the apps: an LGPL rate limiter that Xray's Reality code
  asks for is replaced by a small one of VPN Sync's own.
- **Known:** all six types have been tried step by step only on Android emulators against servers in containers (for the
  first five a phone with API 37 and a TV with API 36, set up by the server tools). Just before this release both apps
  were installed over the published 1.24.0 on one real phone and one real 32-bit TV and used there with servers on the
  internet. Nothing went wrong, but no list was kept of which types and steps were tried. A real sleep and an Android
  below 14 haven't been tried. On the TV
  emulator Reality, Hysteria2 and Shadowsocks were tried with profiles put there for the trial, not sent from a
  phone. That IPv6 doesn't leak with these three has not been measured. With Reality and a server on a private
  address (one at home), the app itself can't reach the server while connected, because the server's Reality doesn't
  pass traffic to private addresses. OpenVPN was tried on emulators with Android 17 and 64-bit ARM: over UDP and TCP,
  switching to and from WireGuard, a wrong key and a wrong certificate authority, a server stopped and started, Wi-Fi
  to mobile data and back, the app killed, Always-on VPN with and without the block across a restart, a server with IPv6,
  a server whose certificate became another one while connected, an app uninstalled while connected, and a TV that got the profile
  from the phone and went over from a dead UDP address to TCP. Its builds for 32-bit ARM and x86_64 were never
  run on an emulator; the 32-bit one is what that TV has. OpenVPN over UDP on a TV hasn't been tried, nor a **Disconnect** that gets stuck. When Android ends the
  app while it is connected, the VPN is gone until the app is back, between half a second and two seconds when tried, unless Android's
  own block is on.
- **The notification on an Android phone says more.** While the phone is connected it counts the time and shows
  what has been received and sent. Pulled down, it also says how fast each is going now, which device this phone
  is on the server, and since when it has been connected. The figures move every two seconds while the screen is
  on. In the Android app, on phones and tablets; the TV app is as it was.
- **Fixed: turning dynamic DNS on failed for a name whose record was new.** The server asked its own resolver
  about the name in the second after making the record (or, with a name of your own, before you had added it),
  and that resolver then remembered "no such name" for as long as the zone says: half an hour at Cloudflare, while
  the server waits 3 minutes. The message asked for a record that was already there. Now the server gives the
  provider a few seconds, asks the public resolvers first, and asks its own only once one of them gives the
  server's IP. When its own still says nothing, it drops what that one remembers where it can, and otherwise goes
  by the public ones when the server's IP is all they give, and says so. The messages now say which resolver
  doesn't have the name. For DuckDNS, Cloudflare and a name of your own; in the server tools.
- Still so: with a name of your own, add its record before you turn dynamic DNS on. A public resolver that was
  asked before the record existed can remember "no such name" for up to half an hour too, and the message now
  says that. For up to half an hour after the server went by the public resolvers, its IPv6 check can say that
  the name doesn't lead to it over IPv6 yet.

## 1.24.0 (30 December 2026)

- **Dynamic DNS with a name of your own**: a third choice beside DuckDNS and Cloudflare, for a host name you keep
  pointed at the server yourself at any DNS provider (**Your own name** in the apps, `vpn-sync ddns <server> own
  <host name>`). There is no token and the server asks nothing of any DNS provider. It needs an A record for the
  server's IP before you turn it on, and the server tools of 1.24.0. The server never moves the name: it looks it
  up, and tells you when it stops leading to the server, so it works best with a static IP. Pocket ID can use it
  too. It has been turned on once for real, with a name kept at Cloudflare, and Pocket ID was installed on that
  name with a Let's Encrypt certificate. A changed IP, IPv6 and a restore have only been tried in test containers.
- **Known:** a server that looks a name up before its DNS record exists remembers "no such name" for a while (up
  to 30 minutes at Cloudflare), longer than the 3 minutes that turning dynamic DNS on waits. The message then asks
  for a record that is already there. Trying again later works. This is so for DuckDNS and Cloudflare too.

## 1.23.0 (30 December 2026)

- **Pocket ID** is a new add-on: a sign-in service of your own, so that apps you run yourself let you in with a passkey
  instead of a password (OpenID Connect). VPN Sync installs it, updates it, keeps it in the backups and removes it; it
  doesn't sign in with it itself. It needs dynamic DNS on the server (a passkey belongs to a name) and TCP 80 for its
  certificate. After installing, its entry gives a one-time link to sign in and add your passkey; nobody else can become
  its admin, and it is never started without a user in its database. An update or a restore that is cut off loses
  nothing. It contacts nothing by itself. Not yet tried with a real name, a real certificate or a real passkey.
- **Places at once**: limit from how many places a device may be in use at the same time, against a profile or link that was
  passed on. A place is a network, so people behind one router are one place. It only tells you, or pauses the device for at
  least an hour, and lifts by itself. **Devices at once** does the same for how many of a person's devices may be in use.
- Set it in every app and with `vpn-sync places` and `vpn-sync person … places`. A device in use from two places or more says
  so on its row, with their networks on its page and in the 24-hour report, with or without a limit.
- The server's alerts tell when a device or a person is over the limit, and the Mac notifies too. It needs the server tools
  of 1.23.0. It has not been tried against real sharing on real carriers yet: start with **Only tell me**.
- **The Android app connects this phone by itself**, with WireGuard and without another app: **Use the VPN on This Phone** on the first
  screen. It stays connected when the app is closed and, with **Connect when this phone starts**, comes back after a restart. The
  notification says how the connection is and has **Disconnect**; the quick-settings tile **VPN Sync** connects and disconnects.
  **Apps That Use the VPN** takes all apps, only the ones you tick, or all but those. Switching servers or changing the choice
  while connected puts the connection up again at once.
  **Block the internet without the VPN** opens Android's VPN settings and says what to turn on there. With Android's **Always-on
  VPN** the app connects by itself, and says that Android keeps it on instead of offering **Disconnect**.
  **Connect away from Wi-Fi you trust** connects on any other network and disconnects on the ones you have trusted.
- **The Linux app connects this computer by itself** too, with NetworkManager or wg-quick: **Use the VPN on This Computer**. It can
  block the internet without the VPN, which holds when the connection drops, and connect when the computer starts, before anyone
  signs in. Nothing lifts that block without telling you first. **Connect away from Wi-Fi you trust** works there too, with NetworkManager, and also while the app is closed. When
  networking was switched off and on, the connection comes back by itself. While it's connected, the check for blocked ports
  waits until you disconnect. The `.deb` and `.rpm` bring the part that connects, and end the connection and take that part away
  when the app is removed; the `.tar.gz` installs it with your password the first time you press **Connect**.
- **The Windows app connects this computer by itself** too: **Use the VPN on This Computer**. Windows asks for permission once, at
  the first **Connect**, and from then on it connects and disconnects without asking. It can block the internet without the VPN and
  connect when the computer starts, before anyone signs in. Only the person who installed that part can use it. Press **Stop Using
  the VPN on This Computer…** before you uninstall the app: without that, a connection that is up stays up until Windows
  restarts, and only then does the part that connects see that the app is gone and remove itself. WireGuard's signed driver `wireguard.dll` comes along under its own licence. The part that connects
  isn't signed, so Windows says its publisher is unknown, and all of this was tried only on GitHub's Windows Server, never on a
  real PC; a restart was only imitated there.
- **The TV app** no longer carries two command-line tools that came along with WireGuard's library. It never used them, and their
  licence (GPL) isn't this project's. Connecting works as before.
- **Each device's data on Hysteria2, Shadowsocks and TUIC**: now and then sing-box says that a connection ended before it
  says how much it carried. The counter took the first for the last word and left out what the connection carried in its
  last second. It takes the numbers now when they follow. The guide also said that sing-box remembers the last 1000
  connections that ended. It forgets them whenever it tidies its memory, so one that ends while the counter is starting
  again after a failure can be missing its last seconds. As before, `vpn-sync addon <server> count status` says how
  much was missed.
- **Connecting a Mac or an iPhone by the app itself is prepared and switched off**: it needs a paid Apple account to sign, no
  download has any of its code, and it has been compiled but never run. Connect them with WireGuard's app, as before.

## 1.22.0 (28 December 2026)

- **Everything on the TV**: **Manage This Server…** opens what the other apps do: devices and guest passes, limits, people, traffic
  and reports, updates, ports and networks, privacy, Reach Home, alerts, settings. All of it works with just the remote.
  Still only on the phone and the computer: adding a server, import and export, backups, and stopping or starting a server at its provider.
- **The PIN once**, not for every change: it's good until you leave your servers, or for 5 minutes without pressing anything.
  Then what is open closes. Meanwhile the TV's screen can't be captured, as a device's private key may be on it.
- What the other apps copy or share is a **QR code** on the TV.
- **Install Updates** on the TV shows how far it is: every part, what it's at and for how long. You can leave the page and come
  back to it, and what came of it stays there until you have read it.
- On the TV, **Your servers** could open with **Remove the Servers…** selected. It opens on the first server now.
- On Windows, Linux and Android, a keyboard no longer presses what's on a page while it is working on something, and a profile that
  was still coming when a device's page closed isn't kept any more.
- Nothing changed in the server tools but their number.

## 1.21.1 (27 December 2026)

- On the TV, **Install Updates** brings the server tools too. It said "Server tools to update" and had no way to do it.
- `vpn-sync` on Ubuntu 26.04: syncs of one server at the same moment could still get in each other's way and stop with "another
  sync took over" or "couldn't write". Ubuntu's new `mkdir` can tell two programs that each has made the same folder; the locks of
  syncs and of backups no longer rely on it. Macs weren't affected. The server tools stay at 1.21.0.

## 1.21.0 (27 December 2026)

- **Your servers on the TV**: how they are, who is connected, and the everyday actions: pause and resume a device, restart a
  VPN, reboot, install updates. Anyone with the remote can look; every change asks for a 6-digit PIN you choose on the TV.
- **A clearer TV app**: which server the TV connects through is apart from managing servers, what belongs together is in one
  panel, every action shows what OK does, and only the row the remote is on is white.
- **Send Servers to TV…** in every app's Settings (and `vpn-sync to-tv --servers`), or scan the TV's QR code and choose
  **Servers to manage**. The TV needs this version too. Nothing changed in the server tools but their number.

## 1.20.0 (27 December 2026)

- **VPN Sync for Android TV and Google TV**, a new app: it connects the TV itself, with WireGuard, and can do so whenever
  the TV starts. No stronger disguise yet, and servers aren't managed on it yet.
- **Send to TV…** for a device in every app (and `vpn-sync to-tv`): the profile goes straight to the TV over your own
  network, encrypted with the code on its screen. With a phone, scan the TV's QR code.
- Three syncs of one server at the same moment: one could stop with "another sync took over", or run beside another. Now
  they always wait for each other.

## 1.19.1 (26 December 2026)

- **Renew the Disguise** works from the Mac app and the command. In 1.19.0 they said that the server's tools were too old,
  whatever they were; the phones, Windows and Linux weren't affected. The server tools stay at 1.19.0.

## 1.19.0 (26 December 2026)

No new screens: this one makes what is there hold up. It came from comparing VPN Sync with the other tools of its kind and
from looking for what breaks when an answer is lost, a disk is full, or two things happen at once.

- **Stronger Disguise** uses AmneziaWG 3.1. By the makers of AmneziaWG, networks have learned to block versions 1.5 and 2.
  A server that has version 2 says so, and **Renew the Disguise** moves it over; its devices need a new profile, and
  AmneziaVPN 5.0.1.5 or AmneziaWG 3.1 or later. `vpn-sync disguise <server> renew`.
- **Reality needs an up-to-date app**: Xray takes only a newer key exchange since September. The setup page and the guide say
  so now.
- **Mac:** removing or adding a device is done on the server you confirmed it for, also when you look at another one before a
  sync has ended. It could reach the other server.
- **Android, Windows, Linux:** leaving the app doesn't cut a change half way any more, such as a guest pass without its last
  day. (Android can still stop an app in the background by itself: stay in it until a change is done.)
- **Lost connections:** the apps and the command say when it isn't known whether something was done, and look again, in
  place of calling it done or failed.
- **Two syncs at once** wait for each other. An older one could put a device's old keys back over its new ones.
- **A full disk** on the server no longer empties the usage, limits and profiles files, and the server's alerts still go out.
- **Paused devices** stay without internet while a server restarts; before, they had it for about 20 seconds.
- **A VPN you stopped** stays stopped when a device is paused or added.
- **Hours and daily limits** follow your time zone on Ubuntu 24.04 and Debian 13 too when your computer uses an older name
  for it, such as Asia/Calcutta or Europe/Kiev. If that is you, set one limit or last day again after the update: the
  server didn't keep the zone before.
- **Alerts** also come when the data counter of the add-ons fails. WireGuard's QR codes follow a changed port. Two devices
  can't have names that differ only in capitals.
- **The terminal menus** can turn on the removal of old guest passes; the number of days was ignored.

The server fixes need the server tools of 1.19.0: `vpn-sync update <server> tools`, or **Update** in the apps.

## 1.18.1 (25 December 2026)

- **Reality in the Clash apps** (Clash Verge, FlClash, Stash and others that follow a subscription): it never connected,
  so they only got through on the add-ons. Now it does. The server tools need the update; the apps then take the new
  profile by themselves.
- **Server alerts** also come at 80% of a daily or monthly limit, and at 100% of one that only alerts. Before, only the Mac
  app said so, while it was open.

## 1.18.0 (24 December 2026)

- **Reach Home**: open what is at home while you're away: shared folders, a printer, a camera. A Raspberry Pi, a Mac or
  a router that stays there calls your server, so no port is opened at home. You choose what is shared and who gets in;
  each thing has a name, such as `nas.home`. In **Tools** on the Mac, under **Server care** in the other apps, and
  `vpn-sync at-home <server>`.
- **Choose Sites**, in a device's menu: everything through the VPN, all but some sites, or only some. By group (sites in
  China, streaming, AI apps, social media) or by name. For the Clash apps that follow the device's subscription.
  `vpn-sync sub <server> sites <device>`.
- **Stronger Disguise**, for networks that recognise AmneziaWG too: its version 2, beside the standard one, so you move
  devices one at a time. It needs AmneziaVPN 4.8.12.9 or later and a new profile. `vpn-sync disguise <server>`.
- **Two Servers in a Row**, in a device's menu: in through one of your servers, out through another. The first knows the
  device and not the sites, the second the sites and not the device. Over WireGuard, with a new profile.
  `vpn-sync two-servers <server>`.

All four are off until you turn them on, and need the server tools of 1.18.0: the apps offer the update, and
`vpn-sync update <server> tools` does it from the command line.

## 1.17.0 (23 December 2026)

- **Privacy & Protection**, for each server, in every app: four switches, and how many of them are on. **Keep devices
  apart**: a guest's phone can't reach your other devices (one person's own devices still can, if you like).
  **Encrypted DNS**: the names of the sites you visit leave the server encrypted, to Quad9, Cloudflare, Mullvad or
  AliDNS. **Keep fewer logs**: the server's logs are deleted after 1 to 30 days. **Hide the server's internals**: devices
  can't ask the cloud provider about the server. Devices need no new profile. The security audit is
  its second tab on the Mac, and on Android, Windows and Linux. `vpn-sync privacy <server>` does the same.
  A server set up from now on keeps devices apart and hides its internals from the start. On your present servers
  nothing changes until you turn a switch on.
- **Connect Automatically…**, in a device's menu: its VPN is on away from home, always, or on mobile data only, by itself.
  You name the Wi-Fi networks you trust and send a link; its page sets an iPhone, iPad or Mac up in three steps, with
  the free WireGuard app. On Android the same page shows how to keep the VPN on. `vpn-sync sub <server> invite DEVICE
  --auto away --trust Home` makes the link too.
- **Am I Protected?**: one answer about the device in your hands. It says which address websites see, whether site
  names are looked up inside the VPN, and whether IPv6 goes around it; for a leak it says what to do. In **Tools** on the
  Mac, behind the shield on the iPhone, and above the servers in the other apps.
- **AdGuard Home answers for every VPN**: it now also filters names for Reality, Hysteria2, Shadowsocks and TUIC.
  For that its own limit of 20 questions a second is lifted once; a limit you set yourself stays, and those VPNs then
  ask as before.
- **The setup pages have the apps' look**, dark and light: purple in place of green.
- **Three small icons can be seen in the Mac app's dark look**: the one that copies an add-on's password, the one that
  lists a provider's servers again, and the arrow back from a device's 24-hour report. They were dark purple on dark
  purple, as the drop-down menus were.

The server tools are 1.17.0 too, and the first two need them: the apps offer the update, and
`vpn-sync update <server> tools` does it from the command line.

## 1.16.4 (23 December 2026)

- **The 512 MB plans of DigitalOcean and Vultr** are in **Create Cloud Server…** on the Mac: $4 and $3.50 a month.
  Vultr has it in New Jersey only, so the form now shows the plans of the region you chose, and says where that one is.
- `vpn-sync cloud sizes vultr` and `cloud create` no longer offer the plan without an IPv4 address, which the VPNs need.
- **Drop-down menus can be read in the Mac app's dark look.** What was chosen in them was dark purple on dark purple;
  it is now the paler purple the app's other text has there. The light look is as it was.

The server tools stay at 1.16.3: servers need no update.

## 1.16.3 (22 December 2026)

- **512 MB of memory is enough.** Setting up a server with less than about 1.2 GB of memory and no swap now adds the
  1 GB swap file by itself, before anything else is installed. It was an add-on you had to know about, and without it a
  later update of the system could use up all the memory and leave the server not answering. Updating the server tools
  adds it to a small server that has none. Swap that is there is left alone, and a swap file you remove isn't added
  again. With less than 2 GB of free disk, setup says so and goes on without it.

The server tools are 1.16.3 too: the apps offer the update to servers set up before, and
`vpn-sync update <server> tools` does it from the command line.

## 1.16.2 (22 December 2026)

- **A server that couldn't be added no longer keeps its name.** When the login failed while adding a server, the Mac
  app and `vpn-sync server add` had saved it already, so trying again with the right user or key said that the name
  already exists. Now a server is saved only once the login works, and a failed try leaves nothing behind. (One made
  with `vpn-sync cloud create` is still kept: it exists, and is billed.)
- **Back to the details when setting up fails.** On the Mac, Android, Windows and Linux, a server you have just added
  whose set-up fails has **Change Details…**: it goes off the list, and the form comes back as you filled it in.

The server tools stay at 1.16.0: no server has to be updated for this release.

## 1.16.1 (22 December 2026)

- **The icon in the Dark, Clear and Tinted styles.** On iOS 26 and macOS 26 the icon kept only its brightness in
  the Clear and Tinted styles, and the picture became a milky grey. Now the person stands in front of the glass,
  in black and white, with their face, goggles and beard clear; Dark puts them on a charcoal background. The usual
  look is the picture as before. Android has themed icons: with them on, the launcher draws the person in its own
  colour.
- **Android, Windows and Linux: rows line up.** A row's value and arrow end at its right edge (they ended in a
  different place on every row of a device's page), every row in Settings starts at the same place, buttons at
  the ends of rows line up with switches and values, and the down and up arrows of the device list's speeds are
  in one column.

The server tools stay at 1.16.0: no server has to be updated for this release.

## 1.16.0 (21 December 2026)

New:

- **Delete a server at its provider.** Removing a server only ever took it off this Mac; the server itself kept
  running, and being billed, until you deleted it in the provider's console. Now the Mac app has **Manage servers →
  ⋯ → Delete at Lightsail…** (or Hetzner, DigitalOcean, Vultr), and the command has `vpn-sync cloud delete <server>`,
  also in its menus. It shows what would go and what would stay, and deletes nothing until you type the server's
  name. Then the server goes for good, a Lightsail static IP is released with it (one attached to nothing is billed),
  and the server is removed from this Mac. The snapshots VPN Sync took of it are kept unless you tick **Also delete
  the snapshots** (`--snapshots`); what stays and is billed is said at the end. The usual Lightsail key policy
  doesn't allow deleting, on purpose: `vpn-sync aws policy --delete` prints the one that does, and without it VPN
  Sync changes nothing and offers the console. The iPhone, Android, Windows and Linux apps don't have this.
- **Tencent Cloud, Alibaba Cloud and Huawei Cloud.** Their lightweight servers (Lighthouse, Simple Application
  Server, Flexus L) get what a Hetzner or Vultr server has: stop, start and restart, the state and address, VPN
  ports opened and closed in the provider's firewall, and on Tencent and Alibaba also snapshots, the month's data
  against the plan, and buying a server (`vpn-sync cloud create tencent`, and **Create Cloud Server…** in the Mac
  app: the plan and its price are shown first, and a month is paid at once). Each uses an access key, an id and a
  secret, saved in **Settings → Cloud** or with `vpn-sync cloud token set tencent|alibaba|huawei`, and a server's id
  there is its region and its id (`ap-singapore:lhins-abc12345`). Delete at the provider works on Tencent Cloud
  (returned, then terminated) and for Huawei's Flexus L instances (unsubscribed); Alibaba's API has no delete.
  Huawei Cloud's API has no snapshots, data allowance or way to buy these servers from here, and its security group
  is usually shared by the region's other servers, so VPN Sync asks before it changes one. The iPhone, Android,
  Windows and Linux apps stop and start these servers, show the allowance and open ports once the Mac's export
  includes the key. All of it was built from the providers' published API descriptions and tested against
  stand-ins, not real accounts; check a provider's terms before you run a VPN on its servers.

The server tools say 1.16.0 too, with nothing changed in them: no server has to be updated for this release.

## 1.15.1 (21 December 2026)

Changed:

- The Mac app's **Settings → Phones** is now **Other Devices**, and **Export for a Phone…** is **Export to Other
  Devices…**: the file it makes sets up the Windows and Linux apps as well as the iPhone, iPad and Android ones, and
  now it says so. The export in the Android, Windows and Linux app and in the `vpn-sync` menus has the same name, and
  the iPhone's and the other apps' instructions point to the new place. The file itself and `vpn-sync iphone` are as
  they were.

The server tools stay 1.15.0: nothing on the servers changed.

## 1.15.0 (19 December 2026)

Changed:

- **A new look, the same on every app**: the one the website's "Try it here" demo has. Dark is a dusk backdrop from
  indigo to violet with purple buttons, pills and flat rows; Light is a pale version of it. Purple is the accent
  everywhere, in place of the system's colour, and each device's avatar has the same colour on every app.
- On the Mac the servers and **Add Device** are in the title bar, the VPNs sit beside the server's name when the
  window has room, Activity is a column at the right of a wide window (it stays a tab in a narrow one), and a wide
  list has **Pause** and **Limit** on each device's row. New windows open wider.
- With the servers in the title bar, the server's name on the Mac no longer opens a menu of them. The button beside
  it still opens the list of servers to add, edit, rename or remove one, and **All Servers Overview…** has a button
  there (it is in **Tools** too). In that list the wrench for pending upkeep is right beside each server's name,
  and the speeds and devices online have a column of their own, so nothing overlaps the buttons any more.
- On the iPhone and iPad the glass cards are flat cards on the backdrop, and forms and lists sit on it too. The bars
  and their buttons stay the system's.
- On Android, Windows and Linux the pages and sheets have the backdrop, the chosen tab is a white pill, and switches
  and main buttons are purple.

The server tools say 1.15.0 too, with nothing changed in them: no server has to be updated for this release.

## 1.14.3 (18 December 2026)

Fixed:

- On the Mac, a narrow window no longer leaves a gap at the right of the server card at the top. The Trends card on the
  Traffic tab was wider than the window could be: its week chart now goes under the calendar when they don't fit side
  by side, and Download and Upload over the speed chart stack when they don't fit beside the units.

The server tools stay 1.14.0: nothing on the servers changed.

## 1.14.2 (18 December 2026)

Fixed:

- On Android, **Unlock** under the app lock did nothing when pressed with a finger, so after a cancelled fingerprint
  prompt the app had to be closed and opened again. (A finger sends tiny moves between touching and lifting; the lock
  took those, and the button counted the touch as cancelled.)

The server tools stay 1.14.0: nothing on the servers changed.

## 1.14.1 (17 December 2026)

Changed:

- **A new icon**, VPN Sync's picture (the one on its GitHub profile) instead of the shield and key, on the Mac, iPhone, iPad,
  Android, Windows and Linux, in the window and the installers too.

The server tools stay 1.14.0: nothing on the servers changed.

## 1.14.0 (17 December 2026)

New:

- **Update from the app** on the Mac, Android, Windows and Linux: when a newer VPN Sync is out, **Update** downloads it,
  checks it and installs it, and the app opens again (on Android you open it again yourself). Nothing is downloaded
  until you press it. An update is installed only when its release is signed with VPN Sync's own key; anything else is
  deleted and the app says why. Where a copy can't replace itself (a Mac app in Downloads, a Linux app installed some
  other way), there is **Release Page** as before. This version has to be installed the old way; later ones come
  through the button. The iPhone and iPad app is updated as before.

Fixed:

- The overview of all servers marks the server to use now as **Best**, not "fastest": a slower server with every port open
  comes before a quicker one with a port blocked. In the Mac app and in `vpn-sync overview`.

The server tools are those of 1.13.0 with a new number: a server that has 1.13.0 doesn't need the update it's offered.

## 1.13.0 (16 December 2026)

New:

- **Server care on the iPhone, iPad, Android, Windows and Linux**: the security audit with its safe hardening, the server's
  own alerts, dynamic DNS, an encrypted backup (the same file the Mac and the command make) and the overage guard, in a
  card on the server's page.
- **The Windows, Linux and Android app sets a server up**: installs the VPNs on a fresh server, or updates the tools, with
  no Mac and no terminal.
- **An app lock on the Mac and on Windows**, off until you turn it on: Touch ID, an Apple Watch or the Mac's password, or
  Windows Hello, when the app opens, after the computer was locked or asleep, and after some time without use.
- **In the terminal**: `vpn-sync cloud create` makes a server at Lightsail, Hetzner, DigitalOcean or Vultr (the price is
  shown and asked about first); `vpn-sync guest-pass` makes a visitor's device with its last day, limit and setup link in
  one step; `vpn-sync overview` and `vpn-sync best` show all servers and the one to use now; `vpn-sync idle` stops cloud
  servers nobody uses, also by a timer.

Fixed:

- Mac: running **Set Up…** again on a server no longer sets its devices' DNS back to Cloudflare.

The server tools are those of 1.12.0 with a new number: a server that has 1.12.0 doesn't need the update it's offered.

## 1.12.0 (16 December 2026)

**Update your servers:** Xray 26.10.31 closes a hole by which a stranger could get root through MPTCP in the Linux kernel
(CVE-2026-98432). Update the server tools, then Xray (**Upkeep** on the Traffic tab, or `vpn-sync update <server> tools` and
`vpn-sync update <server> apply xray`), install the security updates and restart. Until then **Security Audit → Apply Safe
Hardening** turns MPTCP off.

New:

- **An update that fixes a security hole stands out**: in red in every app, marked URGENT in the command, a problem in
  `vpn-sync doctor`, and the server's own alerts tell of it. The security audit checks for the hole above.
- **The overage guard is on the server itself** and works with every Mac switched off: it counts the server's traffic
  against the provider's monthly allowance and pauses the devices you haven't pinned at 95%. Who had it on in the Mac app
  has it on the server once its tools are updated. `vpn-sync guard <server> on` in the terminal, also for a provider that
  doesn't say what the allowance is.
- **New servers get Reality on TCP 443** and OpenVPN on UDP 1194; the Mac app ticks Reality for a new server. On another
  port, and looking like one of Apple's sites, a server is blocked much more easily, so those sites are no longer offered.
  Servers you already have keep their ports and site; the audit and **Change Ports…** say when they aren't the best.
- **The Android, Windows and Linux app says when a newer VPN Sync is out**, once a day, with a switch in its Settings.

Fixed:

- A second OpenVPN port on TCP no longer defaults to 443 where another VPN has it.
- Mac: **Find a Better Site…** was cut off in **Change Ports…**.
- Servers are offered the new tools (1.12.0): **Update** on the Upkeep card, or `vpn-sync update <server> tools`.

## 1.11.1 (15 December 2026)

Fixed, on the iPhone and iPad with iOS 27.2:

- Menus closed by themselves when Face ID locked the app: iOS now counts an open menu as the app not being active,
  and the lock's cover came up over it. The cover now waits until the app is really in the background, and is drawn
  at once, so the app switcher's picture still shows the lock.
- A server's **…** menu was taller than the screen and iOS no longer scrolls such a menu: **Power** was out of reach.
  **Add Devices**, **Guest Pass** and **Select Devices to Remove** are now one row of icons at its top.
- The row of VPNs on a server's page scrolls with a swipe again; a tap on one gives Restart, Stop or Start.
- No scroll bars anywhere, also in lists and sheets.

The server tools stay 1.11.0.

## 1.11.0 (15 December 2026)

New:

- **Find a better cover site for Reality** (**Find a Better Site…** next to Reality's site on the Mac, in the server's
  **Ports** card on the iPhone, iPad, Android, Windows and Linux; `vpn-sync reality <server> sites`): the server tries
  about twenty big sites and lists the ones Reality can look like, quickest first, with why the others can't be used.
  One press uses it; devices with a subscription follow by themselves.
- **A device that moved off a VPN** is in the 24-hour report: "It moved from WireGuard to Reality on 12 Dec: WireGuard
  may be blocked where it is now." With alerts on, the server tells you too, once a week per device and VPN.
- **Try It With Sample Servers** on the first screen of the iPhone, iPad, Android, Windows and Linux app: made-up
  servers to look around before you have one. Your own servers, keys and settings aren't touched.
- A **privacy page** on the website (what the apps keep, and whom they talk to), linked from the apps' Settings.
- Ready for the App Store and a notarized Mac app once there is a paid Apple Developer account:
  [docs/apple-release.md](docs/apple-release.md). Until then everything is built and installed as before.

Fixed:

- Android: the demo used the phone's real keyring and folders. It has its own now, and leaves nothing behind.
- Servers are offered the new tools (1.11.0): **Update** on the Upkeep card, or `vpn-sync update <server> tools`.

## 1.10.0 (14 December 2026)

New:

- **Trends** (Traffic tab on the Mac, iPhone, iPad, Android, Windows and Linux; `vpn-sync trends`): this month against
  the same days of last month, what it comes to at the pace of the last days, every day of the last half year as a
  calendar, how much each weekday usually takes, and each month with who used the most. For all devices, a person or
  one device, and with a monthly limit around which day it is used up.
- **A message for everyone:** a text of yours at the top of every device's page and the setup pages ("We move to a new
  address on Sunday"), for some days or until you remove it, and a link for asking you at the foot. On the Mac it is under
  **Subscription Address…**, in the other apps in the server's **…** menu, in the terminal `vpn-sync sub <server>
  notice` and `contact`. VPN apps that show a contact get a web address too.
- The apps open, copy and share **a device's own page**. Until now only the command printed its address.
- A subscription has the server's name in the VPN app, instead of its address.
- The charts of data have round lines (100 GB, not 93.13 GB).

Fixed, on the server:

- The first minute of an OpenVPN connection was sometimes left out of a device's data.
- The overage guard's pause could end while the provider's month was still running, as that goes by UTC.
- Removing a device whose removal failed on one VPN can be run again: its settings are kept until it is off all of them.
- A guest whose automatic removal failed is tried again every day, and it's logged. Backups include who is a guest
  and the automatic removal.
- Restoring a backup made by older tools keeps the guest marks and the automatic removal that server has.
- The security audit reads `PermitRootLogin` the way sshd does, and doesn't warn about root when it can only use a key.
- The 24-hour report tells a pause by the overage guard from other pauses.

Fixed, in the apps and the command:

- `vpn-sync sub <server> bypass add` and `remove` sent an empty domain.
- iPhone and Android: the data cap of a guest pass was never set. When its last day, cap or mark can't be set, the app
  now says which one and offers to set it again.
- iPhone: a change that is running when the app goes to the background or the phone locks is finished first, and
  Shortcuts say what was done when only a part was.
- Android, Windows and Linux: a guest pass whose answer was lost on the way is looked up and gets its limits, and one
  that was made on only a part of the VPNs is shown, to set up or remove.
- Mac: the overage guard goes by the provider's month, and doesn't pause devices by last month's count on the 1st.
- Mac: after a switch of network the shared SSH connections are made anew without cutting off what is running.
- Android, Windows and Linux: on a wide screen a message is in front of an open sheet; turning a tablet or resizing
  the window keeps the server you were on; the shortcuts work after Settings was open; a host name that
  isn't found and a refused connection are named as such; a keyring that doesn't answer isn't a missing key; numbers sent
  to the server are right with Arabic, Persian or Bengali digits; a PuTTY key is exported in the form the iPhone reads.
- Servers are offered the new tools (1.10.0): **Update** on the Upkeep card, or `vpn-sync update <server> tools`.

## 1.9.14 (13 December 2026)

- Android tablets and other wide screens: a sheet that was open when the app locked (Settings, Add Server, a device)
  is hidden until the app is unlocked, and comes back with what was typed in it. On a wide screen a sheet is a window
  of its own, and it stayed in front of the lock, where it could be read and used.
- No new server tools: servers stay on 1.9.8 and need no update.

## 1.9.13 (13 December 2026)

- Android: while the app is locked, a screen reader (TalkBack) reads only the lock. The servers' names and addresses
  and the devices underneath were hidden from the eye but still read out.
- Android: a menu that was open when the app locked closes, and a question that was open ("Remove…?") waits until the
  app is unlocked. Both are drawn in front of the lock, where they could be seen and pressed.
- Android: with a keyboard connected, Tab and Enter stay on **Unlock** and nothing typed reaches a form underneath.
- No new server tools: servers stay on 1.9.8 and need no update.

## 1.9.12 (13 December 2026)

- Android: the lock no longer looks cut in half while the phone asks for a fingerprint. The phone's own fingerprint
  panel covers the lower part of the screen (more than half on a OnePlus), and the app's lock sat in the middle, behind
  it, with an empty strip above. Now the lock is in the upper part while the panel is up, and in the middle without it.
- Android: after a cancelled fingerprint prompt, **Unlock** asks again. The button didn't answer taps, so the only way
  back in was to leave the app and open it again.
- Android 15 and later: the prompt says the app's name once, not twice.
- No new server tools: servers stay on 1.9.8 and need no update.

## 1.9.11 (12 December 2026)

- The Mac app's **Settings → iPhone** is now **Phones**: the file it exports always worked for the Android app too, and
  now it says so. **Copy to Android Phone** puts it in the Downloads of the phone on the Mac's cable and checks the
  copy (`vpn-sync iphone --android` does the same). That needs USB debugging on in the phone's developer options and
  Google's `adb` on the Mac; **Show in Finder** is there for sending it any other way.
- No new server tools: servers stay on 1.9.8 and need no update.

## 1.9.10 (12 December 2026)

- The Android app has the iPhone and Mac app's icon, the glass shield with the glowing key, instead of a simpler
  drawing of it, and follows the launcher's themed icons with the same shapes. Its welcome screen shows the iPhone's
  shield with a lock, and so does the Windows and Linux app's.
- The Mac and iPhone apps are the same as 1.9.9 but for the version, and servers stay on 1.9.8: no update needed.

## 1.9.9 (11 December 2026)

- How VPN Sync works, in plain words: the website has a new page (vpnsync.bionicloud.net/how-it-works/), in English
  and Chinese, on what runs where, what each server does every minute, what a device gets and where your secrets stay.
  The apps open it from **Help → How VPN Sync Works** on the Mac, Windows and Linux, and from Settings on the iPhone,
  next to a link to the website. For contributors, the repository has the technical account of the same:
  [docs/architecture.md](docs/architecture.md).
- No new server tools: servers stay on 1.9.8 and need no update.

## 1.9.8 (11 December 2026)

- Each device with a subscription address has a page of its own, for whoever uses it. It says whether the device
  is in use and over which VPN (or when it last was), why it's paused and when it has internet again, what it has
  left, and what it used today and this month, with a chart of each of the last 30 days and one of today's hours,
  and its internet hours. In English and Chinese, light and dark, without scripts; it updates every minute, and says
  so when its numbers are old. Only that device's own use of that server is on it. The setup page links to it, the
  subscription names it to the device's app (Hiddify shows it), and `vpn-sync sub <server> page DEVICE` prints its
  address. Its secret opens the page only, not the VPN.
- Server tools 1.9.8: update the servers to get it. They keep each device's use by the hour for today, and when it
  last used the VPN and over which. Removing a device now also drops what it used, so a new device of the same
  name starts with nothing.
- Updating a server's tools brings its subscriptions' file server up to date at once. It used to wait for the next
  certificate check, up to 6 hours later, so a new setup page or subscription feature arrived late.

## 1.9.7 (10 December 2026)

- Subscriptions say what each device has left: a device with a data limit or a last day sends its app the usage,
  the limit and the end date (the `subscription-userinfo` header), so Hiddify, Clash and mihomo apps, v2rayN and
  sing-box based apps show how much data and how many days remain. Its setup page shows the same as a line and a
  bar, in English and Chinese. A device with neither sends nothing new, and no device's numbers reach another's.
  Servers show it once their tools are updated.
- Server tools 1.9.7: update the servers (`vpn-sync update NAME tools`, or Update… in the apps) to get it.

## 1.9.6 (10 December 2026)

- Stopping a server leaves its provider's firewall as it is: the VPN ports stay open while it's stopped, as SSH
  always did. Until now a stop closed them and a start opened them again, which needed more of the Lightsail key's
  policy than it might allow: a stop could end with "Couldn't close TCP 443…". A start still opens ports that an
  older version closed, and no longer says it couldn't open one that is already open.
- The Mac app's notices, and its "doesn't answer from this network" card, have a × that closes them. So do the
  messages at the bottom of the iPhone, Android, Windows and Linux apps, which also stay up longer when they're long.
- Nothing changes on the servers: their tools stay 1.9.3, and there's nothing to update there.

## 1.9.5 (10 December 2026)

- The `vpn-sync` command and the Mac app no longer say a newer VPN Sync is out when it's already installed. They
  went by the server tools' version, which stays behind when a release changes only the apps: after 1.9.4,
  `vpn-sync doctor` said "1.9.4 is out (this is 1.9.3)". `vpn-sync version` now says the command's own version, and
  `doctor` names the server tools' version next to it.
- Nothing changes on the servers: their tools stay 1.9.3, and there's nothing to update there.

## 1.9.4 (9 December 2026)

- iPhone, Android, Windows and Linux: after **Install…** for security updates, the server's card shows what's true
  right away: no more Install button when nothing waits, and **Reboot…** when the server needs a reboot to finish.
  Until now the card kept the old count for up to 8 minutes. The button is called Reboot… as on the Mac.
- Nothing changes on the servers: their tools stay 1.9.3, and there's nothing to update there.

## 1.9.3 (9 December 2026)

- Setup links: the subscription card has **Add it to Hiddify**, which puts the address into Hiddify in one press
  when it's on that device. Only an address of the server's own makes the button. Servers show it once their tools
  are updated.
- Homebrew: the `vpn-sync` command installs on Linux too, with zsh and bash completion.
- The servers' tools are 1.9.3: the apps offer **Update** for them, which leaves the VPNs as they are.
- Which app connects to which VPN, on every system: a new page on the website (English and Chinese), and a short
  table in the README.

## 1.9.2 (9 December 2026)

- iPhone: the server's "…" menu stays open while the live numbers update behind it, instead of being put up again
  every few seconds; the same for the VPN buttons (OpenVPN, WireGuard…). Restart All VPNs, Reboot, Stop and Start
  are together under **Power**, so the menu fits the screen and no longer scrolls.
- iPhone: "Installing security updates…" and the other progress and result messages have a solid background, so
  the cards under them no longer show through their text; progress sits at the bottom of the screen, and the last
  card can be scrolled clear of it. Lists scroll without scroll bars.
- Mac: the menu bar panel opens at the first server. This Mac's VPNs are read when the app starts, so their card
  is already there instead of appearing after the panel opens and pushing the list down.
- Nothing changes on the servers: their tools stay 1.9.0, and there's nothing to update there.

## 1.9.1 (8 December 2026)

- Android: the welcome screen no longer says to drop the servers file on the window. On a phone it says to open the
  file with Import Servers…, open it in Files, or share it to VPN Sync.
- Nothing changes on the servers: their tools stay 1.9.0, and there's nothing to update there.

## 1.9.0 (8 December 2026)

VPN Sync for Android, Windows and Linux.

**A new app, for Android phones and tablets, Windows and Linux**
- It does what the iPhone app does, with the same servers over SSH and no Mac needed once a server is set up:
  every server and its VPNs, who's online and how fast, which ports answer from this network, Check Profiles, the
  data allowance, the speed test, devices with their QR codes, files, links, limits, last day, people, speed
  cap and internet hours, Guest Pass, Lost Device, Traffic, Activity and the 24-hour report, upkeep and the second
  SSH port, and starting or stopping a cloud server with its key or token. English and Chinese.
- Servers come in three ways: the `.vpnsync` file the Mac exports (open it from Files, share it to the app, or drop
  it on the window), **Add Server…** by hand (an Ed25519, ECDSA or RSA key in OpenSSH, PEM — Lightsail's `.pem` —
  or PuTTY `.ppk` format; the server's host key is shown to check and is pinned once accepted), and on a computer
  the servers its own `vpn-sync` command already knows. A computer can export a `.vpnsync` file for a phone.
- Keys and tokens stay in the Android Keystore, Windows' Credential Manager or the Linux keyring (a file only you
  can read, encrypted, where there's no keyring, and the app says so). Android can lock the app with the
  fingerprint, face or screen lock.
- On a wide window or a tablet the servers sit in a sidebar beside the server, as on the iPad. On a computer there
  is a menu bar and keyboard shortcuts (Ctrl+R checks, Ctrl+N adds a device, Ctrl+1/2/3 the tabs).
- On the release: the Android APK, the Windows `.msi`, and the Linux `.deb`, `.rpm` and `.tar.gz` for x64 and
  arm64, with one SHA256SUMS for every file.

**Servers, the Mac and the iPhone**
- Nothing changes for them. The server tools are 1.9.0 only because the versions go together; a server on 1.8.0
  works with every app of 1.9.0, and updating it is up to you.

## 1.8.0 (7 December 2026)

Guests, a look at every server at once, a security check, and a Traffic tab that says more.

**Guests and lost devices**
- **Guest Pass** makes a device for a visitor in one go: a name (`guest-1`, `guest-2`, …), a last day (today,
  3, 7 or 30 days), a monthly data cap if you want one (5 to 50 GB, it pauses there), and a one-time setup link
  with its QR code that works for 24 hours. On the Mac it's in the devices' **…** menu, on the iPhone and iPad in
  the server's **…** menu, and Siri and Shortcuts have **Create Guest Pass** (it asks first). Without
  subscriptions it shows the WireGuard QR code instead.
- **Guests can be removed by themselves** some days after their last day (3, 7 or 30; off by default; in
  **Tools → Security Audit…**, or `vpn-sync guest-cleanup <server> status|off|DAYS`). Only devices made as a Guest
  Pass are ever removed, never one you named `guest-…` yourself (`vpn-sync guest <server> <device>` marks one by
  hand).
- **Lost Device — Revoke & Re-issue…** (right-click a device on the Mac; the device's menu on the iPhone): new
  keys on every VPN, a new subscription address and a new setup link, in one step.
- The page a setup link opens finds out what it's opened on: it opens and puts first the guide for that system,
  and says when it was opened inside WeChat, QQ, DingTalk, Line, Facebook, Instagram or Telegram, whose
  browsers can't hand a profile to the VPN app.

**Every server at once**
- **All Servers Overview…** (**Tools**, ⇧⌘A, or the server menu in the window's header): each server's devices
  online, speed, CPU and memory, data allowance, and which ports answer from here. **Best Server Now** tries them
  all and offers to switch to the fastest that isn't blocked. On the iPhone and iPad the server list shows the
  total speed, how long each server takes to answer, and a "Best right now" line; Siri has **Best VPN Server**.
- **Multi-Server Links…** puts one device's Reality, Hysteria2, Shadowsocks and TUIC links from every server in
  one list to paste, each named after its server, or into one server's subscription.
- **Idle auto-stop** (off unless you choose 2, 4, 8 or 24 hours, in the overview) stops a cloud server other than
  the one you have chosen after that long with no device on any VPN and no traffic. It only counts time this Mac
  watched the server without a break: a night of sleep or a lost connection starts the count again. The VPN ports
  stay open, so a start brings everything back. Providers still bill a stopped server, and a Lightsail server
  without a static IP gets a new address when it starts again (unless it has dynamic DNS).
- **Create Cloud Server…** (Tools) makes a new Ubuntu 24.04 server at Lightsail, Hetzner, DigitalOcean or Vultr
  with a new SSH key, after it shows you the region, the plan and its price and you say yes; then **Add Server…**
  and **Set Up…** as usual. It won't make a second server of the same name, and if the provider doesn't answer
  after the request went out it keeps the key and tells you to look in the provider's console.

**Traffic**
- The data circle shows **Today**, **Month** or **Live**, and a slice of **Other** when the server's network
  card moved clearly more than the VPNs counted (the server's own updates, other services, uncounted add-ons).
- Click a device under **By device** to see only its speed. **Usage** can be shown per person.
- **Link quality**: how many packets the server had to send again in the last 15 minutes, how long it takes to
  answer from here, and which VPNs are blocked on this network, with **Change Ports…** next to it.
- **Traffic by hour** for today, the busiest hour named.
- The daily chart splits data in and out and draws the pace the month is on against the allowance.
- CPU and memory have small charts of the last minutes.
- **Export CSV…** and **Export JSON…** (the Mac) and **Share CSV** (iPhone and iPad) save each device's data
  today and this month, today's hours and the server's last 30 days.
- **Overage guard** (in the data allowance card, off by default): at 95% of the provider's monthly allowance it
  pauses every device you haven't pinned, until the next month starts. Pin your own first.

**Security**
- **Security Audit…** (Tools, or `vpn-sync audit <server>`): SSH password and root logins, fail2ban, automatic
  updates, who can read the VPN keys and secrets, how old the keys are, and which TCP ports are open to the
  internet. **Apply Safe Hardening** (it asks first; `--harden`) makes the secret files root's alone and turns
  off SSH password logins, but only when a key login is set up, and checks that sshd really took it.
- Subscriptions have **routing presets**: China Direct (as before), Global VPN, or Streaming & AI. Domains that
  should always go direct: `vpn-sync sub <server> bypass list|add|remove|clear`.

**The Mac app**
- The header has one button: it says **Up to date**, **Sync needed** or the like, and syncs when clicked (⌘R).
  **Check** is in its right-click menu and in **Tools** (⇧⌘R).
- Notifications: **Device activity** (server alerts only, connects only, or connects and disconnects) and a
  **Repeat cooldown** in **Settings → General**. Disconnects are off by default now. A banner says whose the
  device is, where it connected from (and from where before), how many are online and today's data. No banner
  for a reconnect within 15 seconds, in the first 45 seconds after the Mac wakes, or for the same thing again
  within the cooldown.
- The menu bar panel's port chips wrap onto more lines when a server has many, and the panel lists this Mac's own
  VPNs from System Settings with a button to connect them.
- **Add Server** and **Edit Server** take a Lightsail instance name (`--instance`).

**iPhone and iPad**
- Connecting tries the server's addresses and SSH ports side by side, 2.5 seconds apart, and uses the first that
  logs in; port 8447 is tried too when no second SSH port is known, and kept when it works. When the provider says
  the server's address changed, it connects again at once.
- Speeds in MB/s or Mbit/s (**Settings → Display**), reports over 24 hours, 3 days or 7 days, **Update All…** for
  the server's programs, landscape on the iPhone, and the devices and ports from the last connection while the next
  one comes up.
- Siri: **Start or Stop Server** for cloud servers (it asks before a stop).

**Command line and Linux**
- `vpn-sync web` opens a small page in the browser, on this computer only, with every server, sync, usage, the
  security audit and doctor. The address it prints carries a key, and the page answers nothing without it.
- `vpn-sync completion bash` (and zsh, as before); `vpn-sync completion install`.
- Homebrew's formula works on Linux too, and installs the completions.
- Releases carry a `.dmg` next to the `.zip`.

**Servers**
- Paused devices are blocked with nftables where the server uses it, as with iptables.
- Subscriptions are served over IPv6 too when IPv6 is on.
- Ubuntu 24.04's `ssh.socket` ports are found.
- Downloads are checked as they arrive (SHA-256), and the Reality service runs with a tighter sandbox.

**Fixes**
A review of this release before it went out found these, and they are fixed:
- **Apply Safe Hardening** made `/etc/vpn-sync` root's alone, and Hysteria2, Shadowsocks and TUIC (which run as
  `nobody` and read their settings there) would not have started again. The audit no longer touches folders,
  and no longer calls their normal permissions a failure; it tightens only the files that hold secrets, and
  leaves the sing-box add-ons' files readable by their group. Its SSH setting comes before cloud-init's, which
  had overruled it, and automatic updates count as on only when they really are. `vpn-sync server uninstall`
  takes the SSH setting away again.
- **Idle auto-stop** counted only OpenVPN and WireGuard devices seen in the last three minutes, so a server in use
  over Reality or an add-on looked idle, and after a night of sleep the Mac could stop a server at once. It also
  closed the Lightsail ports.
- **Overage guard** paused devices for good; it pauses them until the next month now, and says so when old
  server tools can't.
- **Guest cleanup** removed any device whose name began with `guest` once its last day had passed, and held up
  the server's counting for a minute for each one. It removes only devices made as a Guest Pass now, without
  waiting.
- `vpn-sync web` could be driven by any web page you opened, through a name that points at 127.0.0.1, and gave
  out the server list to anyone on the computer; it now checks the address it was asked by and needs the key in
  its own address on every request. It said "status pending" for every server.
- **Create Cloud Server…** deleted the new server's key when the provider was slow to answer, which could leave a
  server running (and billed) that nobody can log into, and a second try made a second server; it also asked the
  Keychain again on every redraw.
- The iPhone's quicker connecting waited for the slowest port all the same, and could leave a second SSH
  session open; a failing jump server was tried twice.
- **Create Guest Pass** in Siri could make a second guest when Siri gave up waiting.
- With ufw, closing a port could delete a rule of your own for the same port.
- The Mac said a port "answers again" when it had never said it stopped answering.
- `vpn-sync sub unput` was offered by completion but never worked; it's gone from completion.
- In Chinese, the Security Audit's findings and Link quality's retransmit figure were in English.

**Tests**
- New: the web page (`tests/test_webpanel.py`), guest passes and pauses until the next month on the command line
  and in a server container, the audit and ufw in the server tools, the idle clock and the overage label in the
  shared code.

## 1.7.0 (5 December 2026)

More places a server can live, more ways to reach it, and the command on Linux.

**Cloud providers**
- **Hetzner Cloud, DigitalOcean and Vultr**: a server there gets what a Lightsail server has. Stop, start and
  restart; its state and address; a snapshot before an install or a port change, with only the newest kept; this
  month's data against the plan on Hetzner and Vultr (only data out counts there); and its ports opened and
  closed in the provider's firewall as VPNs move. In the Mac app, **Settings → Cloud** (where **Lightsail** was)
  keeps each provider's API token, typed into a secure field, and **Add Server** and **Edit Server** pick the
  server from the provider's own list. On the command line: `vpn-sync cloud token set <provider>`,
  `vpn-sync cloud list <provider>`, `vpn-sync server edit <server> --provider hetzner|digitalocean|vultr
  --provider-id <id>`, then `vpn-sync cloud state|stop|start|restart|snapshot|snapshots|allowance|console|firewall
  <server>`, and **Cloud** in the menus. The token goes in the Keychain and reaches curl on its input, never on a
  command line. `vpn-sync aws` and Lightsail work as before.
- **Their firewalls are handled with care.** VPN Sync only removes rules it added, and on DigitalOcean only
  while such a rule is still as it was added. It never touches the rule that lets SSH in, and makes no firewall
  for a server that has none.
  - A port counts as allowed only when a rule lets everyone in. A rule of yours that lets only some addresses
    reach exactly that port (or only some IPv6 addresses, beside all of IPv4) is left as it is, and said, on the
    Mac and on the phone; the phone puts it back with the same sources after a stop. This holds for Lightsail
    too.
  - When a firewall also guards other servers, VPN Sync names them and asks first, one firewall at a time: a
    yes changes that firewall only (**Change It for Them Too** in the Mac app; for scripts `--yes` for all of
    them, or `VPNSYNC_FW_OK="ID ID"` for the ones named). Without a yes, a port move stops with nothing
    changed, and an install goes on and leaves that firewall alone. A start after **Stop and Close Ports for
    All** asks the same way before it opens them again. A Hetzner firewall given to a label and a DigitalOcean
    firewall given to tags always count as guarding others.
  - `vpn-sync server uninstall --yes` answers uninstall's own question only: a firewall that guards other
    servers keeps its ports open, and the command and the Mac app say which ports those are.
  - An answer from a provider that can't be read stops the change. It is never taken for "no rules" or
    "nobody else".
- `vpn-sync cloud token set` tries a new token before saving it: a refused one leaves the saved token as it
  was. On Vultr it adds that this computer's address may be missing from the key's Access Control list.
- **iPhone and iPad**: stop and start, the server's state, the data allowance and the firewall for servers on
  the three, with the tokens from the Mac's file when you tick them ("Include the Hetzner token";
  `vpn-sync iphone` takes them along unless `--no-key`). **Settings** removes them again. A firewall that guards
  other servers is never changed from the phone, and on DigitalOcean the phone never closes a rule.
- Nothing here has run against a real account at the three: it is built from their documentation and tested
  against stand-ins. Not offered there: a static IP, and the allowance on DigitalOcean.

**IPv6**
- **A server can be reached over IPv6 as well** (**Manage Servers… → Edit… → IPv6**, *server* → IPv6 in the
  menus, or `vpn-sync ipv6 <server> status | on | off`). Off by default; a server without a public IPv6 address
  works as before.
  - Turned on, the server finds its public IPv6 address and checks it is its own. Every VPN listens on it too
    (OpenVPN and Xray restart once, so connected devices reconnect), and the server's firewall lets them in over
    IPv6 the same way as over IPv4. Pauses and speed caps hold over IPv6.
  - On Lightsail, the VPN ports are opened in its separate IPv6 firewall too, and closed again when IPv6 is
    turned off.
  - **With dynamic DNS**, the name gets an IPv6 record next to the IPv4 one, kept up to date, and no profile
    changes.
  - **Without it**, OpenVPN profiles get the IPv6 address as a second address, tried after the IPv4 one (each
    device needs its new OpenVPN profile once). WireGuard profiles and the links hold one address and stay on
    IPv4.
  - All or none: if a step fails, or the connection to the server drops midway, everything is put back.
    **Off** takes it all back, OpenVPN's settings to the byte, and finishes an **Off** that was cut short.
- When the IPv6 address changes (a Lightsail instance stopped and started), the profiles or the name follow it
  as they do for IPv4. `vpn-sync doctor` says when the address in use is no longer the server's.
- Backups say whether IPv6 was on, and a restore turns it on again; a server without a public IPv6 address says
  so and the restore goes on.
- The iPhone's Check Profiles card says when a server can also be reached over IPv6.

**Data usage and limits**
- **Each device's data on Hysteria2, Shadowsocks 2022 and TUIC is counted**, once you switch it on for a server
  (**Count Data** in the **+**, or `vpn-sync addon <server> count on`). It goes into the same usage, limits,
  pauses, alerts and both apps as the other VPNs, and the "not counted" note goes away. It's off until you turn
  it on, because it costs memory: a small program on the server (about 20 MB, never more than 64 MB) stays
  connected to sing-box, which tells it about every connection, and adds that up per device. It needs sing-box
  1.14 or newer and runs only while one of the three is installed. Turning it on or off starts them again for a
  moment; off takes all of it away again. It keeps counting through restarts of either side, a reboot, a
  sing-box update and add-ons coming and going, and counts nothing twice.
  - What it can miss: the last second of a connection that's open when sing-box restarts; connections that end
    while the counter itself isn't running, once more than 1000 others have ended since (sing-box remembers
    its last 1000); and now and then the last
    bytes of a connection that closes the moment it has sent them, since sing-box sometimes reports the end
    before it has added them (in tests, a request of 82 bytes on about one very short connection in a hundred).
    `vpn-sync addon <server> count status` says how much it missed, as far as sing-box's own total shows it.
  - A backup remembers that counting was on, and a restore turns it on again; `vpn-sync server uninstall` takes
    it away.

**iPad**
- **The app runs on the iPad too.** In a wide window the servers are a sidebar and the chosen server's page is
  beside it; the app opens on the server you looked at last, and says so when none is chosen. In a narrow window
  (Slide Over, a narrow Split View) it works as on the iPhone. All orientations work, the sheets open as panels
  in the middle of the screen, and the cards react to the pointer. The iPhone is unchanged.

**Linux**
- **`vpn-sync` runs on Linux** (Debian, Ubuntu, Fedora, Arch; bash, python3, OpenSSH, curl, openssl) as well
  as on the Mac. Everything that doesn't need the Mac app works: servers, syncing, profiles, usage, limits,
  ports, add-ons, backups, cloud, doctor, the menus.
- `install-linux.sh` puts the command, the server tools and zsh's completion in `~/.local/bin` and
  `~/.local/share/vpn-sync` (or `/usr/local` as root or with `--system`), says what is missing and whether
  `~/.local/bin` is in PATH, and `--uninstall` removes exactly what it added. It never uses sudo.
- Secrets (the AWS key, the providers' tokens) are kept in the desktop's keyring when `secret-tool` is there
  and answers, and otherwise in files under `~/.config/vpn-sync/secrets/` that only you can read, as protected
  as an SSH key. Where the first secret went is recorded and kept (`~/.config/vpn-sync/secret-store`): a
  keyring that stops answering stops the command with one line and never turns quietly to the files.
  `VPNSYNC_SECRET_STORE=file` or `=secret-tool` changes it. `vpn-sync doctor` and the status commands say
  which is in use. Preferences are a plain file, `~/.config/vpn-sync/prefs`.
- Backups every hour come from a systemd user timer (`vpn-sync backups auto on`; off removes it). Without a
  user manager it prints the one crontab line instead of installing anything.
- What needs the Mac app (`app`, `iphone`, `reach`, importing a profile into OpenVPN Connect or WireGuard) says
  so, or says where the profile file is to import by hand. The help, the menus and zsh's completion leave those
  out on Linux.
- Not tried there yet: a real desktop keyring, a real systemd user session, and any system but Debian 12 and
  GitHub's Ubuntu.

**Fixes**
- The Mac app's live view no longer keeps reconnecting, every few seconds, to a server that has no server tools
  (after **Take VPN Sync Off…**, or before an install): it says so and looks again once a minute.
- A port change that a shared or unreadable cloud firewall stops is stopped before the snapshot, not after it.
- `vpn-sync sub on` on a server where subscriptions are already on opens their ports again.
- AdGuard Home's file with its panel's port could be written by any user on the server; it is root's alone
  now, from the next tools update or restore on.
- A backup stops, naming the add-on, when an add-on's settings can't be read, where it used to leave them out
  without a word.
- Profiles are never readable by other users of the server while an address change rewrites them, and one
  that can't be rewritten is reported.
- Reality devices can't reach sing-box's counting port on the server by a name such as `localhost` (the
  secret was still needed). To be sure of that, Reality devices can't reach ports 29810 to 29899 on any host now.
  Servers get this with the tools update.
- `vpn-usage show` on the server ended with an error when every VPN was counted.
- Mac and iPad: choosing another provider in Add or Edit Server forgets the server picked at the one before,
  and the iPad stays on its chosen server when an import renames it.
- zsh's completion offers `--yes` wherever a command takes it.
- Port lists came out garbled (", TCP , 443") where awk is mawk, as on Debian and Ubuntu; the Chinese menus
  failed on a system without the `en_US.UTF-8` locale.

**Tests**
- On GitHub: the command's tests on Linux in a new `linux` job; IPv6 with real OpenVPN, WireGuard and Xray
  traffic; counting on real sing-box on Debian, AlmaLinux and Fedora; backup and restore with the real
  AdGuard Home; stand-ins for the three providers' APIs that refuse what a provider would refuse.
- Three reviews of the whole branch (the command, the server tools, the apps) came before the release, and
  what they found is fixed above.

## 1.6.0 (5 December 2026)

Servers that watch each other, a name that follows the IP, backups that hold more, and an app to download.

**Install**
- **The Mac app is a download** on the release page, for Apple silicon and Intel in one, with the `vpn-sync`
  command and the server tools inside: the app puts them in place when there are none, or when its own are newer.
  It isn't notarized, so macOS asks once (**System Settings → Privacy & Security → Open Anyway**). `SHA256SUMS`
  next to it says what the file should be. Building it yourself works as before.
- **`brew install HenryCooper86/vpn-sync/vpn-sync`** installs the command alone.
- **Is a newer version out?** `vpn-sync version --latest` asks GitHub's public list of releases, and
  `vpn-sync doctor` mentions it when one is. The Mac app looks once a day while it's open and shows a newer
  version with a **Release Page** button; **Settings → General → Check for new versions** turns that off.
  Nothing is sent but the request, and the iPhone app never asks.

**Mac, menus and command line**
- **Servers watch each other.** A server that hangs or loses its network can't say so itself. In **Settings →
  Alerts**, tick "Also tell me when … stops answering" for another server (`vpn-sync alerts <server> watch
  <other>`): every minute the server knocks on the other's SSH port, and tells you through its own alerts when
  there was no answer 3 times in a row, and when there is one again. A server on a private network is watched by
  the one it's reached through. `vpn-sync doctor` notices a watch at an address that's out of date, and says
  when servers with alerts don't watch each other.
- **A heartbeat** (`vpn-sync alerts <server> heartbeat <https address>`): the server fetches an address every
  5 minutes, for a service like healthchecks.io or Uptime Kuma that tells you when the pings stop. It works
  without alerts being set up, and only the address's host is ever shown.
- **Dynamic DNS** (**Manage Servers… → Edit… → Dynamic DNS**, `vpn-sync ddns <server> duckdns|cloudflare`):
  profiles and links get a name instead of the IP, from DuckDNS or a domain of your own on Cloudflare. The server
  moves the name to its new IP at boot and every 15 minutes, so after an IP change phones and TVs keep working
  with the profiles they have. Turning it on, the server first points the name at itself and waits until it
  leads there; only then does every profile, link, setup page and subscription address get it, all of them or
  none. Each device needs its new profile once. The token stays on the server, readable by root only.
- **Take VPN Sync off a server** (**Manage Servers…** → ⋯ → **Take VPN Sync Off…**, `vpn-sync server uninstall
  <server>`): its tools, timers, limits and report data, firewall block and speed caps, the second SSH port,
  subscriptions, alerts and settings go. Nothing a device is connected through stops: OpenVPN and WireGuard are
  never touched, and Reality and the add-ons keep running unless you say `--with-addons`. `--dry-run` lists what
  goes and what stays.
- **`--json`** with `server list`, `usage`, `limits`, `online`, `ports`, `doctor`, `version` and
  `update <server> status` prints one JSON document for scripts, with sizes in bytes and times in epoch seconds.
  The guide has the shapes.
- **A trail when something goes wrong:** the Mac and iPhone apps write failed commands and connections to the
  system log of the device (Console.app, or `log show --predicate 'subsystem == "local.vpn-sync"'`). Server
  names are marked private; nothing leaves the device.

**Backups**
- A backup now holds **AmneziaWG** (keys, settings and devices, so they keep working after a move), **AdGuard
  Home's settings** (filters, rewrites, upstream servers, its login), **the server alerts** with the servers
  watched and the heartbeat, and **dynamic DNS**. Netdata is installed again on restore.
- A restore installs AmneziaWG first; on a server that can't take it, everything else is restored and it says
  why. AdGuard Home keeps its own settings if it doesn't answer with the backup's, so DNS never goes down.
  Alerts arrive under the new server's name. With dynamic DNS, the new server takes the name over and devices
  reconnect with the profiles they have (turn it off on the old server, or shut that down).
- Older backups restore as before. A backup with any of these needs 1.6.0 or later, and older versions refuse it
  before they change anything.

**Server**
- **Hysteria2 and TUIC links name the server's certificate** (`pinSHA256`, and `fingerprint` in a
  subscription's Clash profile). Both use a certificate of the server's own, so their links say to skip the
  check; an app that understands the pin (Hysteria's own apps, apps built on Clash Meta) now goes to no server
  that shows another certificate. Other apps go on as before. Devices get this with their next link or
  subscription update.
- **The OpenVPN and WireGuard installers are pinned:** one commit of each, checked against a SHA-256 before it
  runs, instead of whatever their repositories hold that day.
- **A download gets through when GitHub's API refuses.** The API answers one address only so many times an
  hour, and an address shared with others can be used up: Xray, sing-box, lego and AdGuard Home then didn't
  install or update. The tools now read the release's page instead, and check the download against the SHA-256
  GitHub records for it as before.
- **Fedora:** the second SSH port, the SSH port in the server's status and the ports fail2ban watches no longer
  come up empty (its newer OpenSSH prints its settings capitalised).

**Project**
- Tests for the iPhone app's own logic, for the pinned installers, for certificates with the real programs, and
  for a whole install on each of the 12 systems the README names; the tests against real programs also run
  every Monday. `SECURITY.md`, `CONTRIBUTING.md` and forms for issues.

After updating the apps, update each server's tools (Traffic tab → Upkeep, or `vpn-sync update <server> tools`):
watching, the heartbeat, dynamic DNS, uninstall and the new backups need them.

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
