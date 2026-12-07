#!/bin/bash
# Installs vpn-sync on this Mac: the command, the server bundle it uploads, and the app.
set -euo pipefail
[ $# -le 1 ] || { echo "usage: install-mac.sh [--no-app]" >&2; exit 64; }
case "${1:-}" in ""|--no-app) ;; *) echo "usage: install-mac.sh [--no-app]" >&2; exit 64 ;; esac
cd "$(dirname "$0")"
install -d "$HOME/.local/bin" "$HOME/.local/share/vpn-sync"
install -m 755 vpn-sync "$HOME/.local/bin/vpn-sync"
# the new bundle next to the old one first: a copy that fails (a full disk) leaves the old one
rm -rf "$HOME/.local/share/vpn-sync/server.new"
cp -R server "$HOME/.local/share/vpn-sync/server.new"
rm -rf "$HOME/.local/share/vpn-sync/server"
mv "$HOME/.local/share/vpn-sync/server.new" "$HOME/.local/share/vpn-sync/server"
chmod 755 "$HOME/.local/share/vpn-sync/server/install.sh" "$HOME/.local/share/vpn-sync/server/bin/"* \
	"$HOME/.local/share/vpn-sync/server/lib/"*.exp "$HOME/.local/share/vpn-sync/server/addons/"*.sh
echo "installed: ~/.local/bin/vpn-sync and ~/.local/share/vpn-sync/server"
case ":$PATH:" in
	*":$HOME/.local/bin:"*) ;;
	*) echo "note: ~/.local/bin isn't in your PATH. To use the vpn-sync command, add this to ~/.zshrc:"
	   echo '  export PATH="$HOME/.local/bin:$PATH"' ;;
esac
if [ "${1:-}" != "--no-app" ]; then ./app/build.sh; fi
