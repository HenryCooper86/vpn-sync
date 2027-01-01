# libvpnsync-openvpn.so

Connects the Android apps' device, phone or TV, to the person's own OpenVPN server, such as the one that `server/install.sh` sets up.
It is OpenVPN's own client core (`openvpn3`, release 3.11.9, MPL-2.0) with OpenSSL 3.5.10 and Asio 1.24.0, and one file of our own,
`jni/openvpn.cpp`, as the way in from Java. It goes into the apps beside `androidtunnel/`'s library, which has the other VPN types: this
one is C++ with no runtime of its own, so the two can be in one process (tried 20 times in a row, one after the other).

```
./build.sh                  # out/jniLibs/<ABI>/libvpnsync-openvpn.so for arm64-v8a, armeabi-v7a and x86_64; or only for those named
./build.sh --work FOLDER    # the same, with the downloads and what is made on the way in FOLDER, not in build/
check/library.sh            # what the libraries give away and need, and whether they were made from what is here
check/notices.py [FOLDER]   # LICENSES.txt against the files that the compiler read
check/tun.sh                # which routes and name servers come out of what a server may say
check/codes.sh [FOLDER]     # whether jni/openvpn.cpp and openvpn3 have the same names for what can happen; build.sh runs it too
check/emulator.sh PHONE.ovpn   # on Android's emulator against a real server; it says itself what it needs
```

`build.sh` needs Android's NDK 29.0.14206865 and CMake 3.31.5 from its SDK, and curl, patch, perl and make. `fetch.sh` downloads the sources, each
in one version with its SHA-256. The same source makes the same bytes, in whichever folder (tried on one Mac; not whether a Linux
makes the same). Beside each library it writes down what it was made from, in `out/stamps/<ABI>`: the SHA-256 of a list with one line
for each of `CMakeLists.txt`, `build.sh`, `fetch.sh` and every file in `jni/` and `patches/`, in the byte order of their paths, each
line being the file's SHA-256, two spaces and its path; and in a second line the library's own SHA-256, so that no other one can be in
its place. `androidtunnel/` does the same with its own files. `build.sh --stamp` says what the first line should be.

It's built for size (`-Oz`, LTO, equal functions folded). That is about a megabyte less than with `-O2`, a quarter of one once
compressed. Fetching 100 MB was as fast either way on the emulator, and the difference in processor time was no larger than from one
try to the next.

`patches/` changes two lines of openvpn3's source: sending never waits. As published, a packet that the system doesn't take at
once holds up the core's one thread for good, and `stop` with it. That happened on the emulator while other apps were sending as much
as they could, once in 178 connections; with the change not in 1,600. Such a packet is lost now, as any may be.

`LICENSES.txt` has the licences of all that is compiled in, and has to be wherever the library is. openvpn3 is there under the
MPL-2.0 or the AGPL-3.0, whichever one chooses, and it's the MPL here: whoever changes its files has to publish the change, as
`patches/` does. Nothing that is only under the GPL, the LGPL or the AGPL may get in.

Nothing is logged, and no text comes back, only numbers: the core's messages quote the profile. `build.sh --log` makes a library for
trying things, which sends them to logcat; it's put elsewhere, and is never for the apps.

## For the app

The class is `local.vpnsync.link.OpenVpnNative`, exactly so, with `Calls` and `Tun` inside it. The library looks them up by these names
when it's loaded, and `System.loadLibrary` throws if one isn't there. So a shrinker has to keep all three, with their members.

```kotlin
package local.vpnsync.link

internal object OpenVpnNative {
    init { System.loadLibrary("vpnsync-openvpn") }

    interface Calls {
        /** Before each socket is used: VpnService.protect(socket). */
        fun protect(socket: Int): Boolean
        /** Makes the tun: its number from ParcelFileDescriptor.detachFd(), or -1. */
        fun establish(tun: Tun): Int
        /** CONNECTED, RECONNECTING, or a code below 0: it's over, and this is the last call. */
        fun event(what: Int)
    }

    class Tun(
        @JvmField val addresses: Array<String>,   // "10.8.0.2/24"
        @JvmField val routes: Array<String>,      // "0.0.0.0/0"; what is left out on purpose is already taken out of them
        @JvmField val dns: Array<String>,         // "1.1.1.1"
        @JvmField val search: Array<String>,      // "example.com"
        @JvmField val mtu: Int,
        @JvmField val ipv6: Boolean,              // the server gave an IPv6 address
        @JvmField val besides: Boolean,           // not everything is to use the VPN: the rest goes its usual way
    )

    const val CONNECTED = 1
    const val RECONNECTING = 2

    /** The connection's number, above 0, or a code below 0. */
    @JvmStatic external fun start(profile: ByteArray, calls: Calls): Int
    /** 0, and [into] (three or more) has bytes received, bytes sent, and when the server last answered; or a code, and it's as it was. */
    @JvmStatic external fun stats(handle: Int, into: LongArray): Int
    /** 0 or a code. */
    @JvmStatic external fun reconnect(handle: Int): Int
    /** 0 or a code. */
    @JvmStatic external fun stop(handle: Int): Int
}
```

The signatures, for whoever writes it otherwise: `start([BLlocal/vpnsync/link/OpenVpnNative$Calls;)I`, `stats(I[J)I`, `reconnect(I)I`,
`stop(I)I`, all four static (`@JvmStatic`: without it they aren't found); `protect(I)Z`,
`establish(Llocal/vpnsync/link/OpenVpnNative$Tun;)I`, `event(I)V`; `Tun`'s constructor
`([Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;[Ljava/lang/String;IZZ)V`, with the arguments in the order above.

- **`profile`**: the text of the `.ovpn` file, with the keys in it. Up to 256 KB. It has to work without asking for anything: with no
  user name and password (or both in a block `<auth-user-pass>`), and with a private key that has no password. `start` reads it on the
  thread that it's called on, and says -2 at once for much of what is wrong with it; the rest of -2 comes as an event right after.
- **The core gives up on very little.** With a wrong `tls-crypt`
  key, a client certificate that the server doesn't take, or a server that isn't there it tries again for ever, and all the app hears is
  `RECONNECTING`, or nothing. **The app has to time the first connection itself**, and call `stop`. A profile with a UDP and a TCP address goes
  over to the second after `server-poll-timeout` (10 seconds in this project's profiles), so it should wait for more than twice that.
- **`event`**: `CONNECTED` is the server's word that it's up: certificates checked, addresses given, the tun made. `RECONNECTING` is that
  it isn't, or not any more, and that the core is at it. Each is said only when it changes. `RECONNECTING` can come before the first
  `CONNECTED`. A connection that goes silent is noticed when the server's `ping-restart` is over (120 seconds with this project's server).
- **`establish`** is called once the server has said what the tun should be like, before the first `CONNECTED`. It can be called again later when
  the server says something else, or has another address: then the new tun has to be made while the old one is still there, which the library closes after.
  When nothing has changed, the tun stays as it is over a reconnection, and nothing gets past it meanwhile.
- **The tun's number** is the library's from the moment `establish` returns it. It closes it once, before `stop` returns and before the last
  event. The app hands it over with `detachFd()` and never closes it. `setBlocking` makes no difference.
- **A connection that was up may end for good** (the codes below), and then the tun goes, with everything on the device going outside again. An app that
  doesn't want that keeps a second number of each tun it hands over (`ParcelFileDescriptor.dup()`): the tun is there for as long as one of them is open, and what
  goes into it when the library has gone leads nowhere. Another tun in its place, made in the last event, isn't as good: Android takes about 2 ms to change over.
  The same goes for each new tun that `establish` asks for: 1 to 8 packets of one a millisecond got out as the app went from UDP to TCP.
- **`protect`** is asked for every socket before it's connected, also when it connects anew. A no or an exception is a no: that try fails, and
  the core tries again after 2 seconds, asking again. It never becomes an event of its own.
- An exception in any of the three is taken as a no (`event`: as nothing), and is gone.
- **`reconnect`**: the device is on another network. A new socket, protected again, to the same server, and the same tun. Needed over UDP:
  without it nothing gets through until `ping-restart` is over. A TCP connection is ended by Android, and the core tries again by itself after
  about 5 seconds, so it's only quicker. When there's no network at all the core goes on trying, about every 2 seconds while the device is awake; call it when there is one again.
- **There's no pause.** openvpn3 has one, for a device without a network or with its screen off. It isn't needed: the tun stays while the core
  tries, none of its timers wakes the device, and `reconnect` does at once what a resume would.
- **When the server last answered**: when a packet last came from it, in milliseconds since 1970; 0 before the first `CONNECTED`. The server
  sends something every 10 seconds here (its `ping`), also when nobody does anything. While it's connecting anew it stays at the last one of the
  connection before, since what comes then may lead to nothing.
- **Bytes received and sent**: with what the VPN adds, from the first packet of the first try on. They go on over a reconnection.

### The tun

`VpnService.Builder` gets `addresses`, `routes`, `dns`, `search` and `mtu` as they are, and nothing else but the session's name and the choice of apps.

- **IPv6**: this project's OpenVPN server has it when the server had a public IPv6 address as OpenVPN was installed (`server-ipv6`, and all of IPv6
  is routed in). Then `ipv6` is true, and its address and `::/0` are in `addresses` and `routes`. Otherwise it has none: `ipv6` is false, there is no IPv6 in `addresses`, `routes` or `dns`, and `besides` is
  false. **The app then adds nothing for IPv6 at all, and doesn't call `allowFamily`**: Android blocks a kind of address that a VPN has nothing
  of, and says so to the apps at once, which go on with IPv4. That is in the documentation of `Builder.allowFamily`, and was so when tried (Android 17:
  "Host unreachable" after 1 ms, nothing got out). To route `::/0` into the tun as well blocks it just the same, but no answer
  comes, so each app waits for its own timeout first (5 seconds of 5, when tried): the Go library answers such packets itself, this core
  doesn't. One IPv6 name server is enough to undo Android's block, so the app mustn't add its own there.
- Where Android's block isn't enough the library sees to it: when the server gives only a part of IPv6 while all of IPv4 goes through
  the VPN, or the profile says `block-ipv6` and `besides` is true, `::/0` is in `routes`. The same goes for IPv4 the other way round. A server that
  does have IPv6 was tried as well, through the phone's app too: the tun gets its address and routes, 1 MB came over IPv6 through the server, and
  nothing of IPv6 got outside.
- The core says "IPv6 is allowed" of every tunnel that nobody forbade it for. The library doesn't pass that on: it isn't a reason to let it out.
- **`besides`**: neither all of IPv4 nor all of IPv6 is routed in (less than half of its public addresses). Then the app calls `allowFamily` for both, as it does for the other types.
- **`dns`** may be empty, also when everything goes through the VPN: the server gave none, or one that doesn't parse, for which the core drops
  all of them. The app then has to add one (IPv4, unless `ipv6`), or names would be asked for at the network's own server, through the VPN or not at
  all. Servers that are to be asked over TLS or HTTPS, or on a port of their own, are left out: Android can't be told so.

### Codes

| Code | From | |
|---|---|---|
| 0 | all but `start` | done |
| -1 | all, `event` | something else |
| -2 | `start`, `event` | the profile isn't taken: it can't be read, asks for something, has a directive that the core refuses, or leads to a proxy that doesn't answer |
| -4 | `event` | no tun: `establish` said no or threw, or it can't be used |
| -6 | `start` | there's another connection, also one that has ended by itself: `stop` it first. That one isn't touched |
| -7 | `stats`, `reconnect`, `stop` | no connection with this number: it was stopped, or never was |
| -8 | `stats`, `reconnect` | it has ended by itself. It still has to be stopped |
| -10 | `event` | the server's certificate isn't one that the profile takes: another CA, expired, too weak |
| -11 | `event` | the server said that it doesn't take the profile's certificate |
| -12 | `event` | nothing in common: no TLS version or cipher, or compression, which isn't done here |
| -13 | `event` | the server refused the login, or wants a password that isn't there |
| -14 | `event` | the server said that it's over, or it was `inactive` for as long as the profile or the server allows |
| -15 | `stop` | told to stop, but it's still in a callback. It goes by itself as soon as that returns |

-1 to -8 mean what they mean in `androidtunnel/`; -3, -5 and -9 don't come from here. -2, -4, -10 and what `establish` leads to were tried;
-11, -13 and -14 are only from reading the source: OpenVPN's server mostly drops a client that it doesn't take without a word. Numbers of
connections aren't used again, so one that is out of date is always -7.

### Threads

- One connection at a time in the process. `start` makes a thread for it, named `openvpn`, and returns before anything is connected; the first
  callback may come before it has returned. Don't call it on the main thread: it reads the profile and its certificates.
- Every callback comes on that thread, one after the other, never two at once, and nothing else happens on the connection until it returns.
  It has no `Looper`. They may take their time: `protect` and `establish` ask Android.
- Any thread may call `stats`, `reconnect` and `stop`, at the same time too. `stats` and `reconnect` don't wait for a callback. A callback may call them.
- **`stop`** can be called at any moment: before anything is connected, while a callback runs, twice, from several threads. Once it was
  called no new callback begins, and there's no last event. It returns 0 when the core has ended and the tun is closed: under 200 ms in all tries,
  unless a callback is running, for which it waits, up to 5 seconds. After that it says -15, and the connection goes away by itself when the callback
  returns; until then `start` says -6. A tun that `establish` returns after `stop` was called is closed at once. But Android has put it in the place of
  whatever tun there was by then, another VPN type's too: so after -15 **the app mustn't put up anything else** until `stop` says 0 or -7.
- `stop` from a callback can't wait for itself: it says -15 and all goes when that callback returns. In the last event it says 0.
- So `establish` mustn't wait for a lock that is held by whoever is in `stop`.
- When it ended by itself, the last event comes after the tun is closed. `stop` is still needed, and quick.
- The library blocks no signals on that thread (`CMakeLists.txt` says why), and handles none.

### Sleep

The core's times are by the wall clock, but its timers stand still while the device sleeps, and none wakes it. So when a device wakes after longer than
`ping-restart`, nothing happens until the next packet or the next ping (up to 10 seconds awake); then the core sees that too much
time has passed, drops the connection and makes a new one 2 seconds later. **On wake, if the server last answered longer ago than 120 seconds, the app
should call `reconnect`**: that is at once. If it's less, leave it: the server still knows the device. Also when the clock was set back by a lot, for until
it has caught up a silent server isn't noticed. This is from reading the source; it hasn't been tried on a device that sleeps.

## What a profile can do

The app has to look at a profile before it hands it over, and let through only directives that it knows. The core refuses some that do
harm, and ignores others, but it does what these say: `http-proxy`, `route`, `dhcp-option`. A list of what is allowed has to be made knowing that

- **`setenv opt X …` is `X …`**, so it has to be looked through: `setenv opt http-proxy` asked the proxy.
- **Lines that begin with `# OVPN_ACCESS_SERVER_` aren't comments** to the core, but directives of their own: `# OVPN_ACCESS_SERVER_EXTERNAL_PKI=1` made
  it refuse the profile, `…AUTOLOGIN=1` made it go on where it would have asked for a password. The app should take all comments out.
- A directive that is there twice counts as the later one, `remote`, `route` and name servers excepted, which add up.
- What stands in `remote` can be a name. It's looked up outside the VPN at first, but when it connects anew the question goes into the tun, which leads nowhere
  then. The app should look it up before and put the address there.

No file is ever opened for a profile, and nothing is run: this build has no code that starts a program or listens on a port, and what reads files in it isn't
called with anything of the profile's. "Tried" is with this library on the emulator, each beside a profile that works; "read" is from the source only.

| Directive | What the core does | |
|---|---|---|
| `up`, `down`, `route-up`, `ipchange`, `tls-verify`, `learn-address`, `plugin` | nothing; it connects as if they weren't there | tried |
| `down-pre`, `route-pre-down` | the same | read |
| `script-security`, `tmp-dir`, `user`, `engine`, `providers`, `mlock`, `mark`, `local`, `lport`, `replay-persist` | nothing | tried |
| `management` and all that begin so | refuses the profile (-2). After `ignore-unknown-option management`, or as `setenv opt management`, it ignores it. There is no port either way | tried |
| `log`, `log-append`, `status`, `syslog`, `writepid`, `daemon`, `cd`, `chroot`, `config`, `askpass`, `capath`, `secret` | refuses it | tried |
| `ca FILE`, `cert FILE`, `key FILE`, `tls-crypt FILE` | takes the file's name for the text itself, which it isn't: refuses it | tried |
| `crl-verify FILE`, `extra-certs FILE` | the same, but finds nothing in it and goes on: **there's no list of revoked certificates then** | tried |
| `auth-user-pass FILE` | doesn't read it; wants a user name, so -2. In a block it takes user and password from there | tried |
| `pkcs12 FILE` | refuses it. As a block it ignores it | tried |
| `<connection>` | takes `remote`, `port` and `proto` out of it and nothing else. When there's a `remote` outside, that one was taken | tried |
| `http-proxy` | **goes through that proxy** when the server is reached over TCP; over UDP it refuses the profile. Inside `<connection>` it ignores it | tried |
| `socks-proxy` | refuses it | tried |
| `setenv X …` | nothing gets into the process's environment. `CLIENT_CERT 0` leaves the certificate out, `GENERIC_CONFIG` refuses the profile, `UV_…` goes to the server with `push-peer-info`; others nothing | tried, but for `UV_…` |
| `route-nopull` | leaves out the server's routes, its `redirect-gateway` and its name servers. The profile's own `route` counts: a VPN for these few networks, `besides` | tried |
| `pull-filter` | does what it says | tried with `ignore` |
| `redirect-gateway`, with `def1`, `local`, `bypass-dhcp` | all of IPv4, as one route `0.0.0.0/0` | tried |
| `redirect-gateway ipv6` | also all of IPv6, but only when the server gives an IPv6 address; else nothing more | tried without one |
| `redirect-gateway !ipv4`, `redirect-private` | also takes back the server's own `redirect-gateway`: no route, `besides` | tried |
| `route`, `route … net_gateway` | one more route; or that network is taken out, as many routes around it | tried |
| `route` with a name, `route-ipv6` without an IPv6 address | leaves the route out | tried |
| `dhcp-option DNS`, `DOMAIN` | before the server's own; a search domain | tried |
| `dhcp-option DNS` with something that isn't an address | drops every name server, the server's too | tried |
| `dhcp-option PROXY_HTTP` | nothing | tried |
| `dns server` | nothing beside the server's `dhcp-option DNS`, which counted | tried |
| `block-outside-dns` | nothing; Android asks only the VPN's name servers anyway | tried |
| `block-ipv6`, `block-ipv4` | that kind is blocked, unless the server gives an address of it | tried where the server gives IPv4 and no IPv6 |
| `compress` | accepted, but nothing is compressed | tried |
| `comp-lzo` | the connection ends with -12 when the server doesn't have the same | tried |
| `cipher BF-CBC` | ignored: the server chooses among AES-GCM and ChaCha20-Poly1305 | tried |
| `tls-version-min 1.0`, `tls-cipher` | accepted. TLS 1.0 and 1.1 aren't in this build, so the first changes nothing; the second can make it take weaker certificates (`@SECLEVEL=0`) | tried that it's accepted, the rest read |
| `tun-mtu` | what the server says counts | tried |
| `dev tap`, no `client`, `fragment`, `mode server`, `tls-server`, `ifconfig` | refuses it | tried |
| anything that it doesn't know | refuses it, unless `ignore-unknown-option` has named it | tried |

## Trying it against a server

`check/emulator.sh` needs a server from `server/install.sh` with OpenVPN over UDP and TCP, for which any container with systemd will do, a profile of its own with
`10.0.2.2` as the address, and `check/answer.py 10.8.0.1 10.9.0.1` running on it. It puts a small app of its own on the emulator, with its own
package name, and takes it off again. CI doesn't run it. The parts and what each looks at are in the script.
