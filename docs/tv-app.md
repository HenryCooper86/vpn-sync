# VPN Sync for Android TV and Google TV: design

A TV app that connects the TV to the VPN itself, and looks after servers from the sofa for those who want that. It is a
download of its own on GitHub (`VPN-Sync-<version>-android-tv.apk`, app id `local.vpnsync.tv`), built from the same Kotlin code
as the Android, Windows and Linux app (`multiplatform/tvApp`, with the screens and logic in `shared/…/tv`).

## In steps

1. **Connect.** One screen: Connect, which server, whether it works, connect when the TV starts. WireGuard, and later
   the other types too.
2. **Send to TV** from what a person already has: the `vpn-sync` command, the Android, Windows and Linux app, the Mac
   and the iPhone.
3. **Servers on the TV:** how they are, who is connected, the everyday actions, and everything the other apps do behind one
   PIN, made for a remote. Optional: the TV gets servers' keys only when their owner sends them.
4. **AmneziaWG**, standard or stronger disguise, **Reality**, **Hysteria2**, **Shadowsocks** and **OpenVPN**, beside
   WireGuard. Later: the VPN only for chosen apps.

## Connecting

The app's own VPN service and two libraries run the tunnel in user space, the same as in the phone app, for arm64-v8a,
armeabi-v7a and x86_64: [androidtunnel/](../androidtunnel/README.md) has WireGuard, AmneziaWG and, through Xray,
Reality, Hysteria2 and Shadowsocks; [androidopenvpn/](../androidopenvpn/README.md) has OpenVPN. The app keeps one
tunnel up at a time.

A server's row says "as" which device, with the type when it isn't WireGuard. When the TV holds both types for a
server, a **Connect with** row chooses between them. The first one sent is the one it connects with, until another is
chosen there.

What the screen says comes from the tunnel, not from the button: **Connected** only after the server has answered (a
handshake; with Reality, Hysteria2 and Shadowsocks, an answer that came back through the tunnel; with OpenVPN, the
server's word that it's up), **No answer** when it hasn't within 15 seconds (27 or 39 for an OpenVPN profile with two
or three addresses), or when the last answer is older than 3 minutes.
While there is no answer the TV's traffic isn't let out past the VPN: it stays up until Disconnect is pressed. That is also
so when an OpenVPN connection that was up ends for good: the screen says **No answer** and why, and that the TV has no
internet until you disconnect. What ends that is a connection that works, another type once its tunnel is up, **Disconnect**, removing the server from the TV, or another VPN app that you connect with.
A profile sent to the TV then, or another server chosen, takes its place: when that one connects, something can get out for
the few milliseconds in which Android changes over (3 to 10 packets in 3 to 8 ms when tried, with one sent each millisecond); when it
doesn't, nothing does, and the screen says what went wrong. Another type opens nothing on the way to it either, but once its tunnel is up, answered or not, it's
a connection like any other: nothing gets out past it, and what is chosen after it is an ordinary change, which can let things out for a few seconds. When Android ends the app itself while it's connected,
everything is outside until Android has started it again, between half a second and two seconds when tried. With OpenVPN nothing gets out from then on until it's
connected or you disconnect. With the other types, a server given by its address lets nothing out once its tunnel is up, which is at once; with one given by a
name everything is outside until the name is found. The same after the TV has started, if it connects then. Only a TV whose clock is behind, as after a power cut, first gets the
time, outside the VPN and for up to two minutes. Otherwise changing the
server takes one tunnel down before the other is up; the new server's name is looked up before that, once: when
it isn't found, the old tunnel may be the reason. When it can't connect at
all, and wasn't connected before, the VPN is off and the screen says so. After the TV starts it goes on trying for as long as the server's name isn't found:
the router may need longer to start than the TV.

## Getting a profile onto the TV

Nobody wants to type a private key with a remote. The TV shows a code; the sender puts the profile in it.

1. **Add from phone or computer** on the TV opens a port on the home network and shows its address, a code of 12
   characters (60 bits, from the system's random source) and both as a QR code (`vpnsync://tv?at=192.168.1.20:47800&code=…`).
2. The sender takes one of the device's profiles (a WireGuard, AmneziaWG or OpenVPN file, or a Reality, Hysteria2 or
   Shadowsocks link) from its server over SSH as always, seals it with the code and sends it to the TV
   (`POST /vpnsync-tv`). Nothing goes over any other server.
3. The TV opens it, answers with a sealed yes that names the message it got, and closes the port.

The TV tells the type from the profile's text. A profile of a type it doesn't use for that server is kept beside the
one it does and doesn't take over, since some senders only have WireGuard. A WireGuard profile with another private key
than the one kept means the device has new keys, so the other types kept for it are removed, if the TV also has a
WireGuard one for it to compare with. When the type in use goes that way, the TV disconnects, and the screen for the
profile that arrived says to choose one.

While the chosen device of a server is on another type than WireGuard (or one that can't be read), a profile for another
device name there is added but not chosen, also with the TV disconnected; the screen says which device the TV is still
set to connect as.

It keeps one profile of each type for a server and device, and takes
only the sections and keys that the servers write (`link/ProfileCheck.kt`, and `link/ShareLink.kt` for links): a
profile edited by hand with other settings is refused. A link or an OpenVPN profile that was sent must also lead out onto
the internet: one whose server is an address of a home network is refused, and with a name that leads to one the TV doesn't
connect and says that the server's name wasn't found. WireGuard and AmneziaWG connect to a server at home either way.

The seal is the one of the backups (`model/BackupSeal.kt`: PBKDF2-SHA256, AES-256-CTR, HMAC-SHA256 over everything, checked
before anything is decrypted) under another first line, with 200,000 rounds: the code is random, not chosen by a person.

- Somebody on the same network sees that something was sent, not what, and can't put a profile of their own on the TV
  without the code on its screen.
- A code works once, for 10 minutes, while its screen is open, and for at most 10 wrong tries.
- The reply is sealed too, so another device that took the TV's address can't say yes in its place.
- A message is at most 256 KB, is read within 10 seconds and one at a time.

### The senders

| | Where | Code |
|---|---|---|
| Command | `vpn-sync to-tv SERVER DEVICE [ADDRESS]`, `vpn-sync to-tv --servers [SERVER…]`; the code is asked for or read from stdin, never an argument | `TV_PY`, `tv_cmd` in `vpn-sync` |
| Mac | a device's **…** menu → **Send to TV…**; Settings → Other Devices → **Send Servers to TV…**; both run the command | `app/SendToTVSheet.swift` |
| iPhone | the device's page → **Send to TV…**, Settings → **Send Servers to TV…**, or the TV's QR code in the Camera | `ios/…/Model/TvSender.swift`, `Views/SendToTVViews.swift` |
| Android, Windows, Linux | a device's menu or page, Settings → **Send Servers to TV…**; on Android also the QR code | `multiplatform/shared/…/tv/TvSender.kt`, `ui/devices/SendToTv.kt` |

The Android, Windows and Linux app offers **Connect with** (of WireGuard, AmneziaWG, Reality, Hysteria2,
Shadowsocks and OpenVPN, those the device has) when the device has more than one, also when
Send is pressed before it has looked: it then shows the choice and sends on the next press. The
command, the Mac and the iPhone send WireGuard for now. A TV app from before these types answers that it can't take
such a profile, and the sender says that the TV's VPN Sync is too old.

They take only addresses of a home network (10/8, 172.16/12, 192.168/16, 169.254/16), so a QR code that somebody else made
can't have a profile sent over the internet. A scanned code only fills the sheet in: the person chooses the device and
presses Send. The profile isn't written to the sender's disk (the command keeps it in its temporary folder while it runs).

## Servers on the TV

Anyone in the room can look; changes need a PIN. Connect and Disconnect never do.

| | |
|---|---|
| To see | each server: whether it answers, its VPNs, who is connected, traffic, updates that wait; each device: how it's connected, what it used, its limit |
| To do | pause and resume a device, restart a VPN, reboot the server, install updates (the server tools the app has with it first, then security updates and newer programs) |
| **Manage This Server…** | everything else the phone app does, on its own pages |
| Not here | what needs a file or a provider's key: adding a server, import and export, backups, stopping or starting a server at its provider |

The screens are the TV's own (`ui/tv/TvServerPages.kt`); what they show and do is the phone app's `Store` and `ServerLive`. The TV
is connected to its servers only while one of these screens is open; a change that has begun is finished all the same.

**Install Updates** has a page of its own (`TvWork`): each part with a tick, a spinner or "Waiting", its time, and what the
installer says it's at. The server gives no percentage, so none is made up. The page can be left, the row on the server's page
says how far it is, and the result stays until it was looked at.

### The other apps' pages, with a remote

**Manage This Server…** has the parts of a server at the left and the chosen one at the right (`ui/tv/TvManage.kt`). What's in
them, and what opens from them, are the phone app's own composables: a new feature there is on the TV too.
`LocalRemote` (`ui/Remote.kt`) says that there's a remote instead of a finger, and changes what has to be different:

- Everything is a quarter larger, and what has the focus has a white ring.
- The page scrolls with the focus, and a long stretch without anything to press a step at a time, so nothing is jumped
  past. When what had the focus goes away, its place keeps it. From what opens on top, Back leads to where one was.
- Sheets, menus and questions are pages in the one window. Questions open on Cancel.
- The keyboard comes with OK, not when the arrows pass a field.
- There's no clipboard and nothing to share to: a QR code takes their place (`platform.tv`).

`TvSheetsTest` opens every page and walks it with the arrows: something that can be pressed and isn't reached fails it. To see
them on an emulator, a debug build has the made-up servers: `adb shell am start -S -n
local.vpnsync.tv/local.vpnsync.tvapp.TvActivity --ez demo true` (PIN 042042; its servers, profiles and keys are in memory).

### Getting them there

The same code screen, port and seal as for a profile. The message has `servers` in it (each one's address, login, host key and
SSH key, as in a `.vpnsync` file, and nothing of its cloud; those they're reached through go along) in place of `server`, `device` and `conf`. A TV with 1.20 answers that it isn't a
profile, and the sender then says that the TV's app needs an update.

**What is sent replaces all servers on the TV.** That is what makes the PIN's reset safe, see below.

### The PIN

- 6 digits, chosen on the TV right after servers came, and only then. Until there is one, the TV only shows.
- The question "Restart WireGuard on Tokyo?" and the PIN are one screen: what will happen is above the digits, and the
  sixth right digit does it. After that it's good until the servers' screens are left, or for 5 minutes without a key: changes
  then ask with Cancel and a button, and when the time is over what is open closes, a QR code too. Work that has begun goes on, but doesn't
  keep the pages open; the key that comes too late does nothing; a letter typed on the screen's keyboard counts as a key.
- While it's good the window is `FLAG_SECURE`: no screenshot, recording or picture in the list of recent apps has a code in it.
- After 5 wrong tries it waits a minute, then twice as long after each further one, up to an hour. The tries are kept, and
  the wait begins again when the app is started again: closing the app or changing the TV's clock doesn't shorten it.
- Forgotten: send the servers again and choose a new one. Someone who has the remote but not the servers' keys can only
  put servers of their own there, and yours are gone from the TV then.
- It's kept as a PBKDF2 hash in the Keystore's care. It protects from people with the remote, not from someone who takes
  the TV apart: a TV that is lost or sold with servers on it means new SSH keys for them.

## A newer version

When one is out, the first screen has a row with **Update**; it is checked and installed as in the other apps
([updates.md](updates.md)).

## Keys

The profile is in the Android Keystore's care, as the phone app's keys are (`KeystoreSecrets`), and in no backup. Without
servers sent to it, the TV holds its own device's profile and nothing else, so a TV that is sold or lost is one Remove (or
Replace Keys) away from harmless.
