# WireGuardKit

WireGuard's own Swift library, which VPN Sync's tunnel extensions for the Mac and the iPhone are built with. Nothing here is in the apps people get today: it is only compiled into builds with `VPNSYNC_TUNNEL` (`../Tunnel`).

`Sources/` is copied from [wireguard-apple](https://github.com/WireGuard/wireguard-apple), commit `2fec12a6e1f6e3460b6ee483aa00ad29cddadab1` of 15 February 2023, the newest there is (its last tag is older). MIT: `COPYING`. The first commit here has the files exactly as they were, so `git log -p` shows every change since.

## Left out

- WireGuard's own apps, their network extension, `Sources/Shared` and the Xcode project.
- `Package.swift` and the module maps: the sources are compiled into the extension, with a bridging header (`../Tunnel/Bridging-Header.h`).
- `WireGuardKitGo`'s `Makefile`, `dummy.c` and the patch for Go's runtime: `build-go.sh` does their work.

## Changed

| What | Why |
|---|---|
| `WireGuardKitC.h` includes `<sys/types.h>` | With today's SDKs `u_int32_t` and the like aren't there any more unless they are asked for. |
| `go.mod`, `go.sum`: Go 1.27.5, and the versions in `homegate/go.mod` | One wireguard-go in the project (upstream's is from February 2023). `api-apple.go` compiles with it as it is. |
| `notices_test.go`, `VPNSyncTunnel-LICENSES.txt`: new, ours | The licences of what is compiled in go with the extension, and the test compares them with what is in it. |
| Go's runtime: the same change as upstream's patch, made in another way | Upstream copies the whole Go and patches it, and the patch no longer fits. `build-go.sh` replaces the three files for this build only (`go build -overlay`), and stops if they don't look as it knows them. |

The change to the runtime: timers go by a clock that goes on while the device sleeps (`mach_continuous_time`), since a WireGuard session is dead after three minutes, asleep or not.

## Building the Go part

```bash
apple/WireGuardKit/build-go.sh              # apple/build/{macosx,iphoneos,iphonesimulator}/libwg-go.a
apple/WireGuardKit/build-go.sh iphoneos     # only one
cd apple/WireGuardKit/Sources/WireGuardKitGo && go test .        # the licences
```

It needs Xcode and Go. `app/build.sh` and the Xcode project run it by themselves for builds with the tunnel. (`go vet` has three remarks about `api-apple.go`; they are upstream's.)

## What is compiled in

| | Version | Licence |
|---|---|---|
| Go's runtime and standard library | 1.27.5 | BSD-3-Clause |
| golang.zx2c4.com/wireguard | v0.0.0-20261024220952-b3bc704ef0ee | MIT |
| golang.org/x/crypto | v0.59.0 | BSD-3-Clause |
| golang.org/x/net | v0.63.0 | BSD-3-Clause |
| golang.org/x/sys | v0.50.0 | BSD-3-Clause |

`go.sum` also names wintun (MIT), gvisor (Apache 2.0), btree (Apache 2.0) and x/time (BSD-3-Clause), which wireguard-go uses elsewhere; they aren't compiled in.
