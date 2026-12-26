#!/usr/bin/env bash
# server/install.sh for real, on each distribution the README names: the bundle runs in a container with systemd and
# downloads the real OpenVPN and WireGuard installers (Nyr's), and what it leaves is looked at and used.
#   tests/server/test_install.sh [IMAGE ...]     (needs docker and the network; without IMAGE all of them:
#                                                 debian:12 debian:13 ubuntu:22.04 ubuntu:24.04 ubuntu:26.04 almalinux:9
#                                                 almalinux:10 rockylinux/rockylinux:9 rockylinux/rockylinux:10 fedora
#                                                 quay.io/centos/centos:stream9 quay.io/centos/centos:stream10)
# A container can't load a kernel module, so WireGuard is only installed where the host kernel has it (or builds it
# in) and "ip link add type wireguard" works; where not, install.sh runs with --no-wireguard and the WireGuard checks change.
# (On Debian and Ubuntu apt installs no "recommended" packages: WireGuard's would be a kernel image, which a container never boots.)
# Everything it makes is called vpnsync-install-* and removed again.
set -uo pipefail
mode="${1:-}"
if [[ $mode == --inside ]]; then
	wg=$2
	fails=0
	ok() { if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected [$3] got [$2]"; fails=$((fails + 1)); fi; }
	devices() { vpn-export-profiles --list | awk -F'\t' '$1=="DEVICE" {print $2}'; }
	rm -f /run/nologin; mkdir -p /dev/net; [[ -c /dev/net/tun ]] || mknod /dev/net/tun c 10 200
	# (nobody outside is asked for this machine's address)
	cat > /usr/local/bin/curl <<'X'
#!/bin/bash
case "$*" in *checkip*|*ipify*|*no-ip*) echo 203.0.113.9 ;; *) exec /usr/bin/curl "$@" ;; esac
X
	chmod +x /usr/local/bin/curl
	opts=(--public-ip 203.0.113.9 --openvpn-proto udp --openvpn-port 1194 --wireguard-port 51820 --client phone)
	[[ $wg == 1 ]] || opts+=(--no-wireguard)
	( cd /repo/server && bash install.sh "${opts[@]}" ) > /run/setup 2>&1
	rc=$?; ok "install.sh ends with SETUP_OK" "$rc,$(tail -1 /run/setup)" 0,SETUP_OK; [[ $fails -eq 0 ]] || tail -30 /run/setup
	missing=$(for t in vpn-status vpn-usage vpn-add-client vpn-remove-client vpn-update vpn-reality; do [[ -x /usr/local/sbin/$t ]] || echo $t; done)
	ok "the tools are in /usr/local/sbin" "$missing" ""
	ok "the three timers are enabled" "$(systemctl is-enabled vpn-endpoint-sync.timer vpn-usage.timer vpn-upkeep.timer | paste -sd' ')" "enabled enabled enabled"
	ok "and what blocks paused devices as it starts" "$(systemctl is-enabled vpn-hold.service),$(systemctl start vpn-hold.service && systemctl show -p Result --value vpn-hold.service)" enabled,success
	ok "OpenVPN is set up" "$([[ -f /etc/openvpn/server/server.conf ]] && echo conf),$(ls /root/vpn-setup/phone.ovpn 2>/dev/null | wc -l)" conf,1
	if [[ $wg == 1 ]]; then ok "WireGuard is set up" "$([[ -f /etc/wireguard/wg0.conf ]] && echo conf),$(ls /root/vpn-setup/phone.conf 2>/dev/null | wc -l)" conf,1
	else ok "WireGuard is left out" "$([[ -f /etc/wireguard/wg0.conf ]] && echo conf)" ""; fi
	out=$(vpn-status 2>&1); ok "vpn-status runs and ends" "$?,$(tail -1 <<< "$out")" 0,END
	ok "and the device is there" "$(devices)" phone
	vpn-usage report > /run/rep 2>&1; ok "vpn-usage report runs" "$?" 0
	out=$(vpn-add-client other 2>&1); ok "a device is added" "$?,$(grep -c '^ADDED=other' <<< "$out"),$(devices | grep -c other)" 0,1,1
	ok "with its profiles" "$(ls /root/vpn-setup/other.ovpn 2>/dev/null | wc -l),$([[ $wg == 1 ]] && ls /root/vpn-setup/other.conf | wc -l || echo 1)" 1,1
	out=$(vpn-remove-client other 2>&1); ok "and removed" "$?,$(grep -c '^REMOVED=other' <<< "$out"),$(devices | grep -c other),$(ls /root/vpn-setup/other.ovpn 2>/dev/null | wc -l)" 0,1,0,0
	ok "the first one stays" "$(devices)" phone
	[[ $fails -eq 0 ]] || { echo "--- installer logs"; tail -30 /root/vpn-setup/*-install.log 2>/dev/null; }
	[[ $fails -eq 0 ]]; exit
fi
cd "$(dirname "$0")/../.." || exit 1
T=vpnsync-install${INSTALL_T:+-$INSTALL_T}          # (INSTALL_T: another name, to run several of these at once)
[[ $# -gt 0 ]] || set -- debian:12 debian:13 ubuntu:22.04 ubuntu:24.04 ubuntu:26.04 almalinux:9 almalinux:10 rockylinux/rockylinux:9 rockylinux/rockylinux:10 fedora quay.io/centos/centos:stream9 quay.io/centos/centos:stream10
trap 'docker rm -f $T-srv >/dev/null 2>&1' EXIT
rc=0
for img in "$@"; do
	echo "== $img"
	t=$T-img
	# only systemd and the little a plain server has; install.sh and the VPN installers bring the rest
	if [[ $img == debian:* || $img == ubuntu:* ]]; then
		# (the WireGuard package wants a "wireguard-modules" and would fetch a whole kernel for it: the host's does that here)
		cat <<D
FROM $img
ENV DEBIAN_FRONTEND=noninteractive
RUN echo 'APT::Install-Recommends "false";' > /etc/apt/apt.conf.d/99norec && apt-get update -qq && apt-get install -y -qq systemd systemd-sysv dbus iproute2 iptables openssl curl procps ca-certificates kmod >/dev/null 2>&1
RUN mkdir -p /m/DEBIAN && printf 'Package: host-kernel\nVersion: 1\nArchitecture: all\nMaintainer: x\nDescription: x\nProvides: wireguard-modules (= 1.0.0)\n' > /m/DEBIAN/control && dpkg-deb -b /m /m.deb >/dev/null && dpkg -i /m.deb >/dev/null
CMD ["/sbin/init"]
D
	else
		printf 'FROM %s\nRUN dnf install -y -q systemd iproute iptables-nft openssl procps-ng tar findutils diffutils kmod hostname >/dev/null\nCMD ["/sbin/init"]\n' "$img"
	fi | docker build -q -t "$t" - >/dev/null || { echo "FAIL $img: no image"; rc=1; continue; }
	docker rm -f $T-srv >/dev/null 2>&1
	docker run -d --privileged --cgroupns=private --name $T-srv --tmpfs /run --tmpfs /tmp -v "$PWD:/repo:ro" "$t" >/dev/null
	for _ in $(seq 60); do case "$(docker exec $T-srv systemctl is-system-running 2>/dev/null)" in running|degraded) break ;; esac; sleep 1; done
	# WireGuard needs the host kernel's module
	wg=0; docker exec $T-srv bash -c 'ip link add wgtest type wireguard && ip link del wgtest' >/dev/null 2>&1 && wg=1
	[[ $wg == 1 ]] || echo "     (no WireGuard in this kernel: installing with --no-wireguard)"
	docker exec $T-srv bash /repo/tests/server/test_install.sh --inside "$wg" || rc=1
	docker rm -f $T-srv >/dev/null; docker rmi -f "$t" >/dev/null 2>&1
done
exit $rc
