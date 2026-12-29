// vpn-sync-tunnel: puts the Windows app's computer on the VPN. It is a Windows service, WireGuard's own
// (golang.zx2c4.com/wireguard/windows) with wireguard.dll beside it, and the commands with which the app installs it and tells
// it what to do. The service runs as SYSTEM, and what it's given comes from a program anyone could have written: README.md says
// where it draws the line, and how the app uses the commands.
package main

import "os"

func main() { os.Exit(run(os.Args[1:])) }
