# libvpnsync-tunnel.so

Connects the Android apps' device, phone or TV, to the person's own server. One library with every VPN type in it that is
written in Go: WireGuard's own code (`golang.zx2c4.com/wireguard`, MIT), AmneziaWG's (`github.com/amnezia-vpn/amneziawg-go/v3`, MIT),
and of Xray (`github.com/xtls/xray-core`, MPL-2.0) what Reality, Hysteria2 and Shadowsocks need.
It's one because two libraries written in Go can't be in one Android process: each keeps its own state in the same place of a
thread. So `libwg-go.so`, which comes with WireGuard's library for Android, mustn't be in the apps beside it.

```
go test ./...            # on any computer; with a JDK in JAVA_HOME also from Java (else that one is skipped, but not on CI)
go test -race ./...       # the same without Reality's traffic: Xray's Vision has a race of its own (see carried in core/xray_test.go)
./build.sh               # out/jniLibs/<ABI>/libvpnsync-tunnel.so for arm64-v8a, armeabi-v7a and x86_64; or only for those named
```

`build.sh` needs Go and Android's NDK 29.0.14206865. It builds with a clock that goes on while the phone sleeps, and stops when Go
isn't as it knows it: then the places where Go's runtime asks for the time have to be looked at again. The same source makes the
same bytes, in whichever folder (tried on one Mac; not whether a Linux makes the same). Beside each library it writes down what it
was made from and its own SHA-256 (`out/stamps/`), and the apps aren't built with one that was made from other sources than are there, or
that isn't the one it was written for.

`core/` is what connects, with nothing of Android or Java in it. `holder.go` is the one tunnel there may be at a time, `android.go`
and `jni.c` are the way in from Java. `LICENSES.txt` has the licences of what is compiled into it, and has to be wherever the
library is: `TestNotices` fails when a module or Go is another one than it says, or has a licence that isn't allowed.
`core/tun_linux_test.go` says how to try it with a real tun, in a container.

Nothing is logged, and no text comes back, only codes: the libraries' own messages quote the settings, with the keys in them.

## What of Xray is in it

Xray 26.12.22. Its releases are tagged in a way that Go's modules don't take, so `go.mod` has that tag's commit. Its own `core`
package brings every protocol, transport and app it has, so it isn't used (only the tests do, as the server): `core/xray_instance.go`
puts together what is needed, and nothing else gets into the library. That is:

| | |
|---|---|
| `core/runtime`, `core/configpb` | what holds the parts together |
| `app/dispatcher`, `app/router`, `app/proxyman`, `app/policy` | from the tun to the server; the router is empty, so there is one way |
| `app/stats` | only its kind of counter, which the tun counts with: there are two of our own |
| `proxy/tun` | TCP and UDP out of the tun's packets (with a small network stack of Xray's own) |
| `proxy/vless/outbound`, `transport/internet/raw`, `transport/internet/reality` | Reality |
| `proxy/hysteria`, `transport/internet/hysteria`, `transport/internet/tls`, and two of `finalmask` | Hysteria2, its disguise and its port hopping |
| `proxy/shadowsocks_2022` | Shadowsocks 2022 |
| `transport/internet`, `app/dns/types` | where sockets are opened, to have each protected, and where names are looked up, to have none looked up |
| `common/…` | what these are written with |

These bring more of Xray along (its log, its own name server, its reader for geo files), which is never started.

Xray, and two modules it uses, are under the Mozilla Public License 2.0, the one exception to MIT, BSD and Apache here. It wants the
source of those files to be had, so `LICENSES.txt` says where each version's is. They are used as they are: who changes one has to
publish the change. Nothing under the GPL, the LGPL or the AGPL may be in the library. Xray's Reality code asks for one that is,
`github.com/juju/ratelimit`, for a server's side that is never used here: `ratelimit/` is a small one of our own in its place.

A newer Xray: change `go.mod`, run `go mod tidy` and the tests. `TestNotices` says what `LICENSES.txt` lacks; `TestEveryDialIsProtected`,
`TestEveryHopIsProtected` and `TestSilentServerNeverAnswers` are the ones to believe about the rest.

## Against a real server, without a phone

`cmd/try` is a small Linux program that connects with a profile as a device gets it from the server (WireGuard's, or
AmneziaWG's in any disguise), through the same `core` as the apps. It makes a tun, sends the profile's traffic for one
address into it, and tries a TCP connection there until the server has answered and that address has said yes or no.

```
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -o try ./cmd/try
./try [-timeout 30s] [-probe 10.66.0.1:80] phone.conf       # as root, with /dev/net/tun and ip
```

It says `ok answered received=N sent=N` and ends with 0, or `failed` and why (a code of the table below, or which step)
and ends with 1. The profile and its keys are never printed. It turns the profile into settings itself, in `profile.go`:
the apps do that in Kotlin, so this doesn't try theirs. `tests/server/test_amneziawg.sh` uses it.

A file that begins with `{` is an Xray configuration, as below, and goes to the library as it is. It needs a `-probe`: an address
beyond the server that answers HTTP, such as `1.1.1.1:80`, for something has to come back.

## For the app

`local.vpnsync.link.Native`, exactly so: the names are what the library is found by. The functions mustn't be `internal`
(Kotlin gives those another name); the object may be. With or without `@JvmStatic`.

```kotlin
package local.vpnsync.link

internal object Native {
    init { System.loadLibrary("vpnsync-tunnel") }

    /** The tunnel's number, above 0, or a code below 0. */
    @JvmStatic external fun start(kind: Int, fd: Int, settings: String, protector: Any): Int
    /** 0, and [into] (three or more) has bytes received, bytes sent, and when the server last answered; or a code, and it's as it was. */
    @JvmStatic external fun stats(handle: Int, into: LongArray): Int
    /** 0 or a code. */
    @JvmStatic external fun networkChanged(handle: Int): Int
    /** 0 or a code. */
    @JvmStatic external fun stop(handle: Int): Int
}
```

- **`kind`**: 1 WireGuard, 2 AmneziaWG, 3 Xray: Reality, Hysteria2 or Shadowsocks, whichever the settings say.
- **IPv6**: WireGuard and AmneziaWG carry it when the profile has it. Kind 3 carries none and refuses it itself: an IPv6 packet
  from the tun is dropped before Xray sees it, and is answered with ICMPv6's "no route to destination", so that the device's apps
  go on with IPv4 at once (no answer for an ICMPv6 error, or to what comes from or goes to many). It isn't counted as sent. The app
  still routes `::/0` into the tun, without an IPv6 address there, so that none can go past the VPN.
- **`fd`**: the tun's, from `ParcelFileDescriptor.detachFd()`. It's the library's from the call on, whatever comes back: it closes it
  once, and the app never does. Its MTU is read from it, so the `Builder` has to have set it.
- **`protector`**: the `VpnService`, or any object with a public `boolean protect(int)`. Asked for each socket (IPv4's and IPv6's)
  before anything is sent on it, in `start` and in `networkChanged`. A no or an exception is a no: then nothing is sent at all.
  Xray opens sockets all the time, one for each connection or each hop: `start` and `networkChanged` ask once, about a socket that
  isn't used, to say a no at once, and then each one is asked about before it's connected. A no then is the end of that socket only.
  The library holds on to the object until `stop` has returned, or `start` with a code.
- **When the server last answered**: the newest handshake, in milliseconds since 1970; 0 when there was none yet. `start` doesn't
  wait for it: that the tunnel is up says nothing about the server. Xray's types have no such handshake, so there it's when something
  last came through the tunnel. At the start, after `networkChanged`, and when nothing came for 60 seconds, the library asks a name server
  (1.1.1.1, then 8.8.8.8) for the root's name servers, through the tunnel; only the answer to that question counts. While there is
  none it asks again after 1, 2, 4 seconds and so on up to 60. A server that is there but has no way out hasn't answered, then.
- **Bytes received and sent**: with what the VPN adds for WireGuard and AmneziaWG, without it for Xray, and without the library's
  own question. They go on over a `networkChanged`.
- **`networkChanged`**: the device is on another network. New sockets, protected again, and a sign of life to the server if there's a
  session. Xray is started anew on the same tun: connections through it are cut, and the device's apps make new ones. When it says a
  code other than -7 and -8 the tunnel is still up, but has no sockets: nothing goes out until the next `networkChanged` that says 0.
- **`stop`** takes the tunnel down and returns when it's gone and the tun is closed.

| Code | |
|---|---|
| 0 | done |
| -1 | something else, such as no socket to be had |
| -2 | the settings aren't taken |
| -3 | the server's address: there is none, or it's a name, or has no port |
| -4 | the tun can't be used |
| -5 | a socket couldn't be protected: `protect` said no, threw, or isn't there |
| -6 | another tunnel is up, or on its way up or down: `stop` it first. That one isn't touched |
| -7 | no tunnel with this number: it was stopped, or never was |
| -8 | the tunnel ended by itself, because its tun is gone, as when another VPN app takes over. It still has to be stopped |
| -9 | this library doesn't have that VPN type |

`core/core.go` has the same list. Numbers aren't used again, so one that is out of date is always -7.

### Threads

Any thread may call any of them, at the same time too. None belongs on the main thread:

- `start` and `networkChanged` wait for `protect`, which Android answers in its own time. Both call it on the thread that they were
  called on. Xray also calls it on threads of its own, several at the same time, for as long as the tunnel is up.
- `stop` waits for a `networkChanged` that is going on, and with it for its `protect`. A second `stop` at the same time waits as well,
  and says 0. One that comes later says -7.
- `stats` can wait for as long as a `networkChanged` or a `stop` takes. (Xray's own part of it waits for nothing.)
- `stop` and `networkChanged` also wait for every `protect` that Xray is in, and up to a second for the tun to take what is left.
- `protect` mustn't call any of these, nor wait for a thread that does: it would wait for itself.

### What `settings` is

Lines of `key=value`, each ending in a line feed, with no empty line among them: what WireGuard calls the
[configuration protocol](https://www.wireguard.com/xplatform/#configuration-protocol), as after `set=1`. Keys are in
hexadecimal, small letters.

**WireGuard**: what `com.wireguard.config.Config.toWgUserspaceString()` says, as it is:

```
private_key=8011…9168
replace_peers=true
public_key=6f5b…d162
allowed_ip=0.0.0.0/0
allowed_ip=0:0:0:0:0:0:0:0/0
endpoint=203.0.113.7:51831
persistent_keepalive_interval=25
preshared_key=3057…3cc9
```

It leaves `endpoint` out when it didn't find the server's name: that's a -3 here.

**AmneziaWG**: the same from the profile without its disguise, and the disguise's lines right after the line `private_key`.
They have to come before the first `public_key`. Each line of the profile becomes one, in the profile's order:

| In the profile | In the settings | |
|---|---|---|
| `Jc`, `Jmin`, `Jmax` | `jc`, `jmin`, `jmax` | the number as it is; `jmin` not above `jmax` |
| `S1` to `S4` | `s1` to `s4` | the number as it is; 12 or more, all four, with a `header_protection_key` |
| `H1` to `H4` | `h1` to `h4` | a number, or `from-to`; none may overlap another |
| `HeaderProtectionKey` | `header_protection_key` | from base64 to 64 hexadecimal digits |
| `RandomTrailers` | `random_trailers` | `on` becomes `true`, `off` becomes `false`: `on` itself isn't taken |

`testdata/amneziawg/` has a profile (`.conf`) as the server writes it and these lines (`.uapi`) for each disguise: `standard`,
`stronger`, and `stronger-version2`, which servers have that were set up before the stronger one was AmneziaWG 3.1. The keys in them
are made up.

The library refuses what it can't use, and that is all: how many junk packets are too many, or which addresses a profile that came
from somebody else may name, the app has to decide before it hands the settings over. AmneziaWG's code knows more keys than these
(`i1` to `i5`, the timings); the server never writes them, and nobody has tried them here.

**Xray**: a configuration as Xray's own are, in JSON, with only this in it. For Reality:

```json
{
  "log": {"loglevel": "none", "access": "none"},
  "stats": {},
  "policy": {"system": {"statsInboundUplink": true, "statsInboundDownlink": true}},
  "inbounds": [{"tag": "tun", "protocol": "tun", "settings": {"name": "tun0", "mtu": 1500}}],
  "outbounds": [{
    "tag": "proxy", "protocol": "vless",
    "settings": {"address": "203.0.113.7", "port": 443, "id": "6e64f4c1-8b0e-4d5c-9d0b-2f1f6a1f0c11", "encryption": "none", "flow": "xtls-rprx-vision"},
    "streamSettings": {
      "network": "tcp", "security": "reality",
      "realitySettings": {"serverName": "www.example.com", "fingerprint": "chrome", "publicKey": "…", "shortId": "0a1b2c3d"}
    }
  }]
}
```

For Hysteria2 the outbound is this one. `finalmask` is left out when the link has neither `obfs` nor more than one port; in it
`salamander` comes first and `udphop` last:

```json
{
  "tag": "proxy", "protocol": "hysteria",
  "settings": {"address": "203.0.113.7", "port": 443, "version": 2},
  "streamSettings": {
    "network": "hysteria", "security": "tls",
    "tlsSettings": {"serverName": "www.example.com", "alpn": ["h3"], "pinnedPeerCertSha256": "…"},
    "hysteriaSettings": {"version": 2, "auth": "…"},
    "finalmask": {"udp": [
      {"type": "salamander", "settings": {"password": "…"}},
      {"type": "udphop", "settings": {"mode": "intervalLocal,intervalRemote", "remotePorts": "20000-20199", "interval": "30"}}
    ]}
  }
}
```

And for Shadowsocks, without `streamSettings`:

```json
{
  "tag": "proxy", "protocol": "shadowsocks",
  "settings": {"address": "203.0.113.7", "port": 8388, "method": "2022-blake3-aes-128-gcm", "password": "SERVERKEY:USERKEY"}
}
```

| | |
|---|---|
| `log`, `stats`, `policy` | may be left out; nothing is logged and everything is counted either way |
| `inbounds` | exactly one, with the tag `tun`. `name` has to be there, and isn't used. `mtu` is 1280 to 65535; when the tun's own is smaller, that one is taken |
| `outbounds` | exactly one; its `tag` is free |
| `address` | IPv4 or IPv6 without brackets, never a name: the app looks it up before. Else, or without a `port`, it's a -3 |
| `serverName` | a host name with a dot in it |
| `fingerprint` | one that Xray knows, such as `chrome` or `firefox`, but not Go's own |
| `publicKey` | 32 bytes in base64 as in the link (`-` and `_`, no `=`) |
| `shortId` | up to 16 hexadecimal digits, an even number of them, or left out |
| `pinnedPeerCertSha256` | 64 hexadecimal digits without colons. It has to be there: without it anybody could be the server |
| `salamander`'s `password` | 4 bytes or more |
| `remotePorts` | `from-to` or one port, and more of them after commas |
| `interval` | seconds from 5 to 3600, or `from-to`; a string either way |
| Shadowsocks' `password` | two keys of 16 bytes in base64 as it usually is (`+`, `/` and `=`) |

Anything else in it is a -2, whatever it would do, even if Xray itself would take it: another inbound or a port to listen on, `api`,
`metrics`, `dns`, `routing`, the name of a file anywhere, `sockopt`, `allowInsecure`, `masterKeyLog`, `mux`, a way out past the server;
also a comment, something after the last bracket, or more than 64 KB. Xray's own reader never sees the text: `core/xray_settings.go`
reads it, and makes what Xray gets out of the values it knows. A key that a later server writes has to be added there first.

Xray's own way to the tun, a variable in the process's environment, isn't used, nor does it work with a copy of the descriptor. What it
keeps for the whole process (who opens sockets) is why there can be only one of its tunnels at a time, which the one number that
there is at a time sees to anyway: a second one is a -6.
