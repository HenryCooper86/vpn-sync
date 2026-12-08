#!/usr/bin/env bash
# The Linux app folder as a .tar.gz, for systems without dpkg or rpm (the release's linux job; CI's desktop job
# checks it). jpackage names the folder and its program after the app ("VPN Sync/bin/VPN Sync"): in the tarball the
# folder is vpn-sync-app, with a vpn-sync-app link to the program in it, so `vpn-sync-app/vpn-sync-app` starts it.
#   linux-tarball.sh <createDistributable's app folder> <file.tar.gz>
set -euo pipefail
apps=$1; out=$2
name=$(cd "$apps" && ls)
[ "$(wc -l <<< "$name")" = 1 ] || { echo "linux-tarball: more than one app in $apps" >&2; exit 1; }
[ -x "$apps/$name/bin/$name" ] || { echo "linux-tarball: no program $apps/$name/bin/$name" >&2; exit 1; }
ln -sfn "bin/$name" "$apps/$name/vpn-sync-app"
tar -czf "$out" -C "$apps" --transform "s,^$name,vpn-sync-app," "$name"
