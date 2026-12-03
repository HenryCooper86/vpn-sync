#!/usr/bin/env bash
# The swap file add-on with the real swapon and the real /etc/fstab:   tests/server/test_swap.sh --here
# It turns this machine's swap off, and adds and removes a swap file. So it runs only where that's said to be
# fine: a Linux machine that's thrown away afterwards (CI's "real" job). Needs sudo and 2 GB of free disk.
# (test_tools.sh tests the same add-on on a made-up server, with stand-ins for swapon and swapoff.)
set -euo pipefail
[[ "${1:-}" == --here && "$(uname)" == Linux ]] || { echo "usage: tests/server/test_swap.sh --here   (on a Linux machine that's thrown away afterwards)" >&2; exit 64; }
cd "$(dirname "$0")/../.."
if [[ $EUID -ne 0 ]]; then exec sudo bash "$PWD/tests/server/test_swap.sh" "$@"; fi
fail=0
ok() { if [[ "$2" == "$3" ]]; then echo "ok $1"; else echo "FAIL $1: expected [$3] got [$2]"; fail=$((fail + 1)); fi; }
F=/swapfile-vpn-sync
on() { awk -v f=$F '$1==f' /proc/swaps | wc -l; }

install -d /usr/local/lib/vpn-sync/addons /usr/local/sbin /var/lib/vpn-sync
cp server/lib/* /usr/local/lib/vpn-sync/; cp server/addons/*.sh /usr/local/lib/vpn-sync/addons/; install -m 755 server/bin/* /usr/local/sbin/
fstab=$(cat /etc/fstab)

if [[ -n "$(awk 'NR>1' /proc/swaps)" ]]; then
	rc=0; out=$(vpn-addon install swap 2>&1) || rc=$?
	ok "a machine with swap of its own: nothing is added" "$rc,$(grep -c 'has swap already' <<< "$out"),$(ls $F 2>/dev/null | wc -l)" 1,1,0
	swapoff -a
fi
ok "no swap now" "$(awk 'NR>1' /proc/swaps | wc -l)" 0
rc=0; out=$(vpn-addon install swap 2>&1) || rc=$?
ok "installed" "$rc,$(on),$(stat -c %a $F 2>/dev/null)" 0,1,600
[[ $rc -eq 0 ]] || echo "$out"
ok "about 1 GB of it" "$(awk -v f=$F '$1==f {print ($3 > 1040000 && $3 <= 1048576) ? "yes" : $3}' /proc/swaps)" yes
ok "its size, for the apps" "$(vpn-addon info swap | grep -c '^SWAP_SIZE=10[0-9]*$')" 1
ok "a line in fstab" "$(grep -c "^$F none swap sw 0 0$" /etc/fstab)" 1
# as at a restart: off, and on again from fstab alone
swapoff $F; swapon -a; ok "fstab turns it on" "$(on)" 1
rc=0; vpn-addon install swap >/dev/null 2>&1 || rc=$?; ok "twice is once" "$rc,$(on),$(grep -c "^$F " /etc/fstab)" 0,1,1
rc=0; vpn-addon uninstall swap >/dev/null 2>&1 || rc=$?
ok "removed" "$rc,$(on),$(ls $F 2>/dev/null | wc -l)" 0,0,0
ok "fstab as it was" "$(cat /etc/fstab)" "$fstab"
if [[ $fail -eq 0 ]]; then echo "all passed"; else echo "$fail failed"; exit 1; fi
