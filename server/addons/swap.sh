#!/usr/bin/env bash
# A swap file: 1 GB of disk that stands in for memory, so a small server (512 MB or 1 GB) gets through its
# own updates. Without it, an update that needs more memory than there is stops the server answering.
# Only where there is no swap yet; swap that was there is never touched.
set -euo pipefail
. /usr/local/lib/vpn-sync/common.sh
FILE=${VPNSYNC_SWAPFILE:-/swapfile-vpn-sync}
MB=${VPNSYNC_SWAP_MB:-1024}
SWAPS=${VPNSYNC_SWAPS:-/proc/swaps} FSTAB=${VPNSYNC_FSTAB:-/etc/fstab}
in_use() { awk 'NR>1 {print $1}' "$SWAPS" 2>/dev/null || true; }      # a line for each
NO_SWAP=/var/lib/vpn-sync/no-swap      # its owner took it out: install.sh doesn't add it again by itself
ours_on() { has_line "$FILE" "$(in_use)"; }
case "${1:-}" in
meta) printf 'NAME=Swap file\nKIND=service\nPORTS=\nUNITS=\nLINKS=0\nDESC=%s\n' \
	"1 GB of disk that stands in for memory, so a server with 512 MB or 1 GB gets through its own updates. Not needed with 2 GB or more." ;;
install)
	require_root
	others=$(in_use | grep -vxF "$FILE" | paste -sd' ' - || true)
	[[ -z "$others" ]] || { echo "this server has swap already ($others); nothing was added" >&2; exit 1; }
	# (not asked when an install that was cut off left the file: on, it stays; off, it's written again in its own place)
	if ! ours_on; then
		free=$(df -Pm "$(dirname "$FILE")" | awk 'NR==2 {print $4}'); left=0
		[[ ! -f "$FILE" ]] || left=$(( $(stat -c %s "$FILE") / 1048576 ))
		[[ "$free" =~ ^[0-9]+$ ]] && (( free + left >= MB + 1024 )) || { echo "a 1 GB swap file wants 2 GB of free disk; there's ${free:-?} MB" >&2; exit 1; }
	fi
	# (from here vpn-addon runs uninstall when anything fails)
	mkdir -p "$ADDON_DIR/swap"; chmod 700 "$ADDON_DIR/swap"
	# (one that an install which was cut off left on is kept: turning it off may need memory there isn't)
	if ! ours_on; then
		rm -f "$FILE"
		# disable copy-on-write on btrfs (Fedora default) before writing blocks
		( umask 077; : > "$FILE" )
		command -v chattr >/dev/null && chattr +C "$FILE" 2>/dev/null || true
		# written out, not just reserved: a file with holes can't be swap on every file system
		( umask 077; dd if=/dev/zero of="$FILE" bs=1M count="$MB" status=none ) || { echo "the swap file couldn't be written" >&2; exit 1; }
		chmod 600 "$FILE"
		mkswap "$FILE" >/dev/null
		swapon "$FILE" 2>/dev/null || { echo "this server can't use a swap file (its file system, or it's a container)" >&2; exit 1; }
	fi
	# on again after a restart: a line of its own at the end of fstab, which stays as it is otherwise
	if ! grep -qE "^${FILE}[[:space:]]" "$FSTAB" 2>/dev/null; then
		[[ ! -s "$FSTAB" || -z "$(tail -c 1 "$FSTAB")" ]] || echo >> "$FSTAB"
		printf '%s none swap sw 0 0\n' "$FILE" >> "$FSTAB"
	fi
	rm -f "$NO_SWAP"
	echo "1 GB of swap is on, and comes back after a restart" ;;
uninstall)
	require_root
	if ours_on; then
		# what's in it has to fit in memory again: asked first, as a server that's short would stop programs instead
		used=$(awk -v f="$FILE" '$1==f {print $4}' "$SWAPS"); avail=$(awk '/^MemAvailable:/ {print $2}' "${VPNSYNC_MEMINFO:-/proc/meminfo}" 2>/dev/null || true)
		[[ ! "$used" =~ ^[0-9]+$ || ! "$avail" =~ ^[0-9]+$ ]] || (( used + 65536 <= avail )) \
			|| { echo "there isn't enough free memory to do without the swap right now; try again later" >&2; exit 1; }
		swapoff "$FILE" || { echo "there isn't enough free memory to do without the swap right now; try again later" >&2; exit 1; }
	fi
	[[ ! -f "$FSTAB" ]] || sed -i --follow-symlinks "\\#^${FILE}[[:space:]]#d" "$FSTAB"
	rm -f "$FILE"; rm -rf "$ADDON_DIR/swap"
	# (an install that failed is undone through here too, before it has its .conf: that isn't the owner's choice)
	if [[ -f "$ADDON_DIR/swap.conf" ]]; then mkdir -p "${NO_SWAP%/*}"; : > "$NO_SWAP"; fi
	echo "the swap file is gone" ;;
info) awk -v f="$FILE" '$1==f { printf "SWAP_SIZE=%.0f\nSWAP_USED=%.0f\n", $3 * 1024, $4 * 1024 }' "$SWAPS" 2>/dev/null || true ;;
users|profiles) ;;
esac
