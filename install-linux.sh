#!/bin/bash
# Installs vpn-sync on Linux: the command, the server bundle it uploads, and zsh's completion for it.
# For yourself (~/.local), or for everyone with --system (/usr/local; run it as root yourself, it never calls sudo).
# install-linux.sh --uninstall takes away what this put there, and only that: ~/.config/vpn-sync stays.
set -euo pipefail
use="usage: install-linux.sh [--system] [--uninstall]"
system=0 uninstall=0
for a in "$@"; do
	case "$a" in
		--system) system=1 ;;
		--uninstall) uninstall=1 ;;
		*) echo "$use" >&2; exit 64 ;;
	esac
done
[ "$(id -u)" -ne 0 ] || system=1
if [ $system -eq 1 ]; then
	bin=/usr/local/bin share=/usr/local/share/vpn-sync zshdir=/usr/local/share/zsh/site-functions bashdir=/usr/local/share/bash-completion/completions
else
	[ -n "${HOME:-}" ] || { echo "install-linux.sh: HOME isn't set" >&2; exit 1; }
	bin="$HOME/.local/bin" share="$HOME/.local/share/vpn-sync" zshdir="$HOME/.local/share/zsh/site-functions" bashdir="$HOME/.local/share/bash-completion/completions"
fi

if [ $uninstall -eq 1 ]; then
	if [ -f "${XDG_CONFIG_HOME:-${HOME:-/nonexistent}/.config}/systemd/user/vpn-sync-backups.timer" ]; then
		echo "note: the hourly backups' timer is still on; stop it with: systemctl --user disable --now vpn-sync-backups.timer"
	fi
	for f in "$bin/vpn-sync" "$zshdir/_vpn-sync" "$bashdir/vpn-sync"; do
		if [ -e "$f" ]; then rm -f "$f"; echo "removed: $f"; fi
	done
	if [ -d "$share/server" ]; then rm -rf "$share/server"; echo "removed: $share/server"; fi
	rmdir "$share" 2>/dev/null || true
	echo "left alone: ~/.config/vpn-sync (your servers, keys and settings). Delete it yourself to forget them."
	exit 0
fi

cd "$(dirname "$0")"
[ -f vpn-sync ] && [ -d server ] || { echo "install-linux.sh: run it from VPN Sync's folder (vpn-sync and server/ are there)" >&2; exit 1; }

# what the command needs, with the packages that bring it
missing=""
need() { # need PROGRAM APT-PACKAGE DNF-PACKAGE PACMAN-PACKAGE
	command -v "$1" >/dev/null 2>&1 || missing="$missing$1  (apt install $2, dnf install $3, pacman -S $4)
"
}
need python3 python3 python3 python
need ssh openssh-client openssh-clients openssh
need curl curl curl curl
need ssh-keygen openssh-client openssh-clients openssh
if [ -n "$missing" ]; then
	printf 'install-linux.sh: this is missing, and vpn-sync needs it:\n%s' "$missing" >&2
	exit 1
fi
command -v openssl >/dev/null 2>&1 || echo "note: openssl isn't there, and backups need it (apt install openssl, dnf install openssl)"
if [ "${BASH_VERSINFO[0]}" -lt 3 ] || { [ "${BASH_VERSINFO[0]}" -eq 3 ] && [ "${BASH_VERSINFO[1]}" -lt 2 ]; }; then
	echo "install-linux.sh: vpn-sync needs bash 3.2 or newer, and this is $BASH_VERSION" >&2; exit 1
fi

install -d -m 755 "$bin" "$share" "$zshdir" "$bashdir"
install -m 755 vpn-sync "$bin/vpn-sync"
# the new bundle next to the old one first: a copy that fails (a full disk) leaves the old one
rm -rf "$share/server.new"
cp -R server "$share/server.new"
chmod -R a+rX "$share/server.new"
rm -rf "$share/server"
mv "$share/server.new" "$share/server"
chmod 755 "$share/server/install.sh" "$share/server/bin/"* "$share/server/lib/"*.exp "$share/server/addons/"*.sh
echo "installed: $bin/vpn-sync and $share/server"
# zsh's completion: what vpn-sync prints, as a file zsh loads by itself (autoloaded: it runs the function it defines)
{ "$bin/vpn-sync" completion zsh; echo '_vpn_sync "$@"'; } > "$zshdir/_vpn-sync"
chmod 644 "$zshdir/_vpn-sync"
echo "installed: $zshdir/_vpn-sync (zsh's completion)"
"$bin/vpn-sync" completion bash > "$bashdir/vpn-sync"
chmod 644 "$bashdir/vpn-sync"
echo "installed: $bashdir/vpn-sync (bash's completion)"
if [ $system -eq 0 ]; then
	echo "  for zsh, in ~/.zshrc before compinit:  fpath=(~/.local/share/zsh/site-functions \$fpath)"
	echo "  or just run:  vpn-sync completion install"
fi
case ":$PATH:" in
	*":$bin:"*) ;;
	*) echo "note: $bin isn't in your PATH. To use the vpn-sync command, add this to ~/.profile (or ~/.bashrc, ~/.zshrc):"
	   echo "  export PATH=\"$bin:\$PATH\"" ;;
esac
echo "next: vpn-sync server add NAME --host ADDRESS --key FILE.pem   (vpn-sync doctor checks this computer)"
