# libvpnsync-tunnel.so

Connects the Android apps' device, phone or TV, to the person's own server. One library with every VPN type in it that is
written in Go: WireGuard's own code (`golang.zx2c4.com/wireguard`, MIT), AmneziaWG's (`github.com/amnezia-vpn/amneziawg-go/v3`, MIT),
and of Xray (`github.com/xtls/xray-core`, MPL-2.0) what Reality, Hysteria2 and Shadowsocks need.
It's one because two libraries written in Go can't be in one Android process: each keeps its own state in the same place of a
thread. So `libwg-go.so`, which comes with WireGuard's library for Android, mustn't be in the apps beside it.

```
go test ./...            # on any computer; with a JDK in JAVA_HOME also from Java (else that one is skipped, but not on CI)
go test -race ./...
./build.sh               # out/jniLibs/<ABI>/libvpnsync-tunnel.so for arm64-v8a, armeabi-v7a and x86_64; or only for those named
```

`build.sh` needs Go and Android's NDK 29.0.14206865. It builds with a clock that goes on while the phone sleeps, and stops when Go
isn't as it knows it: then the places where Go's runtime asks for the time have to be looked at again. The same source makes the
same bytes, in whichever folder (tried on one Mac; not whether a Linux makes the same). Beside each library it writes down what it
was made from (`out/stamps/`), and the apps aren't built with one that was made from other sources than are there.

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
| `proxy/tun` | TCP and UDP out of the tun's packets (with gVisor's network stack) |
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

- **`kind`**: 1 WireGuard, 2 AmneziaWG. (3 is kept for Xray.)
- **`fd`**: the tun's, from `ParcelFileDescriptor.detachFd()`. It's the library's from the call on, whatever comes back: it closes it
  once, and the app never does. Its MTU is read from it, so the `Builder` has to have set it.
- **`protector`**: the `VpnService`, or any object with a public `boolean protect(int)`. Asked for each socket (IPv4's and IPv6's)
  before anything is sent on it, in `start` and in `networkChanged`. A no or an exception is a no: then nothing is sent at all.
  The library holds on to the object until `stop` has returned, or `start` with a code.
- **When the server last answered**: the newest handshake, in milliseconds since 1970; 0 when there was none yet. `start` doesn't
  wait for it: that the tunnel is up says nothing about the server.
- **`networkChanged`**: the device is on another network. New sockets, protected again, and a sign of life to the server if there's a
  session. When it says a code other than -7 and -8 the tunnel is still up, but has no sockets: nothing goes out until the next
  `networkChanged` that says 0.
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
  called on; with other VPN types to come it may be another one.
- `stop` waits for a `networkChanged` that is going on, and with it for its `protect`. A second `stop` at the same time waits as well,
  and says 0. One that comes later says -7.
- `stats` can wait for as long as a `networkChanged` or a `stop` takes.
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
