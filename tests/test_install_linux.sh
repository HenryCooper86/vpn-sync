#!/bin/bash
# install-linux.sh, into a temporary home: what it puts where, that the command it installs runs, what it says when a
# program is missing, and that --uninstall takes away what it put there and nothing else. Needs no root and no network.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/vpnsync-install.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
fail=0
check() { # check DESCRIPTION COMMAND...
	local what="$1"; shift
	if "$@" >/dev/null 2>&1; then echo "ok $what"; else echo "FAILED: $what"; fail=1; fi
}
has() { grep -q -- "$2" <<< "$1"; }

home="$tmp/home dir"; mkdir -p "$home/.config/vpn-sync"
echo keep > "$home/.config/vpn-sync/known_hosts"
out=$(HOME="$home" PATH="/usr/bin:/bin" ./install-linux.sh 2>&1)
check "the command is in ~/.local/bin" test -x "$home/.local/bin/vpn-sync"
check "the server tools are in ~/.local/share/vpn-sync/server" test -x "$home/.local/share/vpn-sync/server/install.sh"
check "the server tools' version is there" test -s "$home/.local/share/vpn-sync/server/lib/VERSION"
check "zsh's completion is there" grep -q '^#compdef vpn-sync' "$home/.local/share/zsh/site-functions/_vpn-sync"
check "and it ends in a call of the function" grep -q '^_vpn_sync "\$@"$' "$home/.local/share/zsh/site-functions/_vpn-sync"
check "bash's completion is there" grep -q '_vpn_sync_bash' "$home/.local/share/bash-completion/completions/vpn-sync"
check "bash takes the completion" bash -n "$home/.local/share/bash-completion/completions/vpn-sync"
check "it says where it put them" has "$out" ".local/bin/vpn-sync"
check "it says ~/.local/bin isn't in the PATH" has "$out" "isn't in your PATH"
if command -v zsh >/dev/null 2>&1; then check "zsh takes the completion" zsh -n "$home/.local/share/zsh/site-functions/_vpn-sync"; fi
out=$(HOME="$home" PATH="$home/.local/bin:/usr/bin:/bin" ./install-linux.sh 2>&1)
check "it says nothing of the PATH when ~/.local/bin is in it" test -z "$(grep "isn't in your PATH" <<< "$out")"
check "the installed command answers" env HOME="$home" "$home/.local/bin/vpn-sync" help
check "its tools are found where the installer put them" test "$(HOME="$home" "$home/.local/bin/vpn-sync" version | head -n 1)" != ""

# a stale server folder is replaced, not merged
touch "$home/.local/share/vpn-sync/server/old-file"
HOME="$home" PATH="/usr/bin:/bin" ./install-linux.sh >/dev/null
check "installing again replaces the server tools" test ! -e "$home/.local/share/vpn-sync/server/old-file"

# a program that is missing: said by name, with the packages, and nothing is installed
bin="$tmp/bin"; mkdir "$bin"
for p in dirname id install rm cp mv chmod rmdir cat mkdir uname env grep; do ln -s "$(command -v "$p")" "$bin/$p"; done
home2="$tmp/home2"; mkdir "$home2"
rc=0; out=$(HOME="$home2" PATH="$bin" "$(command -v bash)" ./install-linux.sh 2>&1) || rc=$?
check "without python3, ssh and curl it stops" test "$rc" -ne 0
check "it names python3 with apt's and dnf's package" has "$out" "python3  (apt install python3, dnf install python3"
check "it names ssh with apt's and dnf's package" has "$out" "(apt install openssh-client, dnf install openssh-clients"
check "it names curl" has "$out" "curl  (apt install curl, dnf install curl"
check "it installed nothing" test ! -e "$home2/.local"

check "an unknown option is refused" test "$(HOME="$home2" ./install-linux.sh --nonsense >/dev/null 2>&1; echo $?)" = 64

# --uninstall: exactly what was put there
mkdir -p "$home/.local/bin" "$home/.local/share/zsh/site-functions"
touch "$home/.local/bin/other-tool" "$home/.local/share/zsh/site-functions/_other"
out=$(HOME="$home" ./install-linux.sh --uninstall 2>&1)
check "the command is gone" test ! -e "$home/.local/bin/vpn-sync"
check "the server tools are gone" test ! -e "$home/.local/share/vpn-sync"
check "the completion is gone" test ! -e "$home/.local/share/zsh/site-functions/_vpn-sync"
check "the bash completion is gone" test ! -e "$home/.local/share/bash-completion/completions/vpn-sync"
check "another tool in the same folder stays" test -e "$home/.local/bin/other-tool"
check "another completion stays" test -e "$home/.local/share/zsh/site-functions/_other"
check "the settings stay" test "$(cat "$home/.config/vpn-sync/known_hosts")" = keep
check "it says what stays" has "$out" "left alone: ~/.config/vpn-sync"
check "uninstalling again is no error" env HOME="$home" ./install-linux.sh --uninstall

exit $fail
