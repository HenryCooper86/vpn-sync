#!/usr/bin/env bash
# The Update button of the Linux app, for real (docs/updates.md), in a Linux container: the app is built twice from
# this checkout, as the version app/Info.plist says ("old") and as a higher one ("new", 1.99.0 unless NEW= says);
# the old one is installed from its .deb and, for another user, from its .tar.gz; a stand-in GitHub (HTTPS, with
# GitHub's redirect to another host for a release's files) serves the new one's files with a SHA256SUMS signed by a
# throwaway key from packaging/release-signing.swift; and UpdateTrial.kt does what pressing Update does, on the
# installed copy's own jars. It checks that the .deb is replaced through apt-get and the .tar.gz folder swapped, that
# the new version opens again by itself (under Xvfb), and that a release with no signature yet, or a changed file, is
# refused with nothing changed. It also checks what connects the computer: the .deb brings the helper, its polkit policy,
# rule and services; an update keeps them and what they keep (the connection's profile); removing the package leaves nothing;
# and the .tar.gz's new copy carries the new ones. The app runs as a user, u, as it would; pkexec has no password window in a container, so
# `sudo -n` (no password for u) stands in for it, and the root script gets pkexec's clean environment (env -i PATH=…).
#
# On a Mac with Docker (OrbStack) and Swift. It downloads a JDK image, Gradle's Linux dependencies and Ubuntu packages:
# slow here (see CONTRIBUTING.md); leave it out of the usual runs. It builds x64 (Rosetta on Apple silicon) on Ubuntu
# 22.04: under Rosetta, tar in 24.04 can't stat files ("Function not implemented"). PLATFORM=linux/arm64 builds arm64.
# Run as root, jpackage's launcher (Temurin 21) dies here with a segmentation fault before the app starts, old version
# and new alike, also when started by hand: should the new one die so, the trial checks that it was started again, and
# says so, instead of asking it its version.
#   tests/updates/linux-trial.sh          (KEEP=1 keeps its folder, with the builds and logs, and the container)
set -euo pipefail

if [ "${1:-}" = --inside ]; then
	# ---- in the container ----
	step=$2
	export GRADLE_USER_HOME=/root/gh GRADLE_RO_DEP_CACHE=/ro-cache ANDROID_HOME=/sdk
	case $step in
	tools)
		apt-get update -q
		DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends python3 xvfb xauth openssl binutils procps sudo iproute2 util-linux \
			"$(apt-cache show pkexec >/dev/null 2>&1 && echo pkexec || echo policykit-1)"     # (the app looks for pkexec)
		# jpackage runs dpkg-deb through fakeroot: the build is root here already, so it goes straight through
		printf '#!/bin/sh\nexec "$@"\n' > /usr/local/bin/fakeroot && chmod +x /usr/local/bin/fakeroot
		;;
	build)
		# $3: the version to build; the app folder, the .deb and the .tar.gz go to /work/$4
		version=$3; out=/work/$4
		mkdir -p /root/gh/wrapper && [ -d /root/gh/wrapper/dists ] || cp -r /ro-dists /root/gh/wrapper/dists
		rm -rf /root/build && cp -r /work/src /root/build
		sed -i -E "s|(<key>CFBundleShortVersionString</key><string>)[0-9.]+|\1$version|" /root/build/app/Info.plist
		cd /root/build/multiplatform
		./gradlew --console=plain -q --no-configuration-cache --no-watch-fs :desktopApp:packageDeb :desktopApp:createDistributable :shared:desktopTestClasses \
			|| { tail -n 30 desktopApp/build/compose/logs/*/*.txt 2>/dev/null; exit 1; }
		mkdir -p "$out"
		arch=$(dpkg --print-architecture | sed 's/amd64/x64/')
		bin=desktopApp/build/compose/binaries/main
		cp $bin/deb/*.deb "$out/VPN-Sync-$version-linux-$arch.deb"
		/root/build/.github/linux-tarball.sh "$bin/app" "$out/VPN-Sync-$version-linux-$arch.tar.gz"
		rm -rf /work/trial-classes && cp -r shared/build/classes/kotlin/desktop/test /work/trial-classes
		;;
	tls)
		mkdir -p /work/tls && cd /work/tls
		openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout ca.key -out ca.pem -days 2 -subj /CN=trial-ca \
			-addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign 2>/dev/null
		openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout server.key -out server.csr -subj /CN=github.com 2>/dev/null
		printf 'subjectAltName=DNS:github.com,DNS:api.github.com,DNS:objects.githubusercontent.com\nextendedKeyUsage=serverAuth\n' > ext
		openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -out server.pem -days 2 -extfile ext 2>/dev/null
		rm -f trust.p12 && keytool -importcert -noprompt -alias trial -file ca.pem -keystore trust.p12 -storetype PKCS12 -storepass changeit >/dev/null
		;;
	serve)
		# GitHub as the app sees it: the newest release's tag, and a release's files through a redirect to another host
		cat > /work/github.py <<'EOF'
import http.server, json, os, ssl, sys
new = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        host = self.headers.get("Host", "").split(":")[0]
        p = self.path.split("?")[0]
        pre = "/HenryCooper86/vpn-sync/releases/download/"
        if host == "api.github.com" and p == "/repos/HenryCooper86/vpn-sync/releases/latest":
            return self.send(200, json.dumps({"tag_name": "v" + new, "html_url": "https://example.com/"}).encode())
        if host == "github.com" and p.startswith(pre):
            rest = p[len(pre):]
            if os.path.isfile("/work/release/" + rest) and ".." not in rest:
                self.send_response(302); self.send_header("Location", "https://objects.githubusercontent.com/release/" + rest)
                self.send_header("Content-Length", "0"); self.end_headers(); return
        if host == "objects.githubusercontent.com" and p.startswith("/release/") and ".." not in p:
            f = "/work" + p
            if os.path.isfile(f):
                return self.send(200, open(f, "rb").read())
        self.send(404, b"Not Found")
    def send(self, code, body):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, f, *a):
        sys.stdout.write("github: %s %s\n" % (self.headers.get("Host"), f % a)); sys.stdout.flush()
s = http.server.ThreadingHTTPServer(("0.0.0.0", 443), H)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain("/work/tls/server.pem", "/work/tls/server.key")
s.socket = c.wrap_socket(s.socket, server_side=True)
s.serve_forever()
EOF
		nohup python3 /work/github.py "$3" > /work/github.log 2>&1 &
		nohup Xvfb :99 -screen 0 1280x900x24 > /work/xvfb.log 2>&1 &
		sleep 2
		;;
	esac
	exit 0
fi

# ---- on the Mac ----
here=$(cd "$(dirname "$0")/../.." && pwd)
old=$(sed -nE 's|.*<key>CFBundleShortVersionString</key><string>([0-9.]+)</string>.*|\1|p' "$here/app/Info.plist")
new=${NEW:-1.99.0}
work=$(mktemp -d "${TMPDIR:-/tmp}/vpn-sync-linux-trial.XXXXXX")
cid=""
cleanup() {
	if [ -n "${KEEP:-}" ]; then echo "linux-trial: kept $work${cid:+ and the container $cid (docker rm -f it)}"
	else [ -z "$cid" ] || docker rm -f "$cid" >/dev/null; rm -rf "$work"; fi
}
trap cleanup EXIT
fail() { echo "linux-trial: FAILED: $*" >&2; [ -f "$work/github.log" ] && tail -n 20 "$work/github.log" >&2; exit 1; }
ok() { echo "linux-trial: ok: $*"; }

rsync -a --exclude .git --exclude 'build/' --exclude '.gradle/' --exclude '.kotlin/' "$here/" "$work/src/"
printf 'sdk.dir=/sdk\n' > "$work/src/multiplatform/local.properties"      # (the Android SDK is only read when Gradle is set up)
cid=$(docker run -d --platform "${PLATFORM:-linux/amd64}" \
	--add-host github.com:127.0.0.1 --add-host api.github.com:127.0.0.1 --add-host objects.githubusercontent.com:127.0.0.1 \
	-v "$work:/work" -v "$HOME/.gradle/caches:/ro-cache:ro" -v "$HOME/.gradle/wrapper/dists:/ro-dists:ro" \
	-v "${ANDROID_HOME:-$HOME/Library/Android/sdk}:/sdk:ro" eclipse-temurin:21-jdk-jammy sleep infinity)
inside() { docker exec "$cid" bash /work/src/tests/updates/linux-trial.sh --inside "$@"; }
run() { docker exec "$cid" bash -c "$1"; }

inside tools > "$work/tools.log" 2>&1 || fail "the container's tools"
inside build "$old" old || fail "building $old"
inside build "$new" new || fail "building $new"
arch=$(run 'dpkg --print-architecture | sed s/amd64/x64/')
ok "built $old and $new ($arch)"

# the release, signed with a throwaway key
mkdir -p "$work/release/v$new"
cp "$work/new/"* "$work/release/v$new/"
(cd "$work/release/v$new" && shasum -a 256 VPN-Sync-* > SHA256SUMS)
public=$(swift "$here/packaging/release-signing.swift" new-key "$work/key")
inside tls
inside serve "$new"

trial() {   # trial <user> <app folder> [more arguments]
	local user=$1 app=$2; shift 2
	# (jpackage's runtime has no java program: the JDK it was made from runs the installed copy's jars)
	run "su $user -s /bin/bash -c 'cd ~ && DISPLAY=:99 /opt/java/openjdk/bin/java -cp \"$app/lib/app/*:/opt/trial-classes\" \
		\"-Djpackage.app-path=$app/bin/VPN Sync\" -Djavax.net.ssl.trustStore=/work/tls/trust.p12 -Djavax.net.ssl.trustStorePassword=changeit \
		local.vpnsync.platform.UpdateTrialKt $public $*'"
}
crashed() { run "ps -eo stat=,args= | grep -c '^Z.*\[VPN Sync\] <defunct>'" || true; }
opened() {  # opened <launcher> <crashed before>: the pid of the app started again, once it runs; "crashed" when
	# its launcher was started but died (the container's first process doesn't reap, so it stays as a zombie)
	for _ in $(seq 60); do
		pid=$(run "pgrep -f -x '$1'" || true)
		[ -n "$pid" ] && { sleep 3; run "kill -0 $pid" && { echo "$pid"; return 0; }; }
		[ "$(crashed)" -gt "$2" ] && { echo crashed; return 0; }
		sleep 1
	done
	return 1
}
launcher_died="was started again, but jpackage's launcher died at once, as it does when started by hand here (see the top)"
version_of() { run "/opt/java/openjdk/bin/jcmd $1 VM.system_properties" | sed -n 's/^vpnsync.version=//p'; }
run 'rm -rf /opt/trial-classes && cp -r /work/trial-classes /opt/trial-classes && chmod -R a+rX /opt/trial-classes'
run 'id u >/dev/null 2>&1 || useradd -m u; echo "u ALL=(root) NOPASSWD: ALL" > /etc/sudoers.d/u && chmod 0440 /etc/sudoers.d/u'

# ---- the .deb ----
run "DEBIAN_FRONTEND=noninteractive apt-get install -y -q /work/old/VPN-Sync-$old-linux-$arch.deb" > "$work/deb-old.log" 2>&1 || fail "installing the old .deb"
[ "$(run "dpkg-query -W -f '\${Version}' vpn-sync-app")" = "$old" ] || fail "the old .deb isn't installed"
ok "the .deb of $old is installed"
helper="/usr/lib/vpn-sync-link/vpn-sync-link /usr/share/polkit-1/actions/local.vpnsync.link.policy /usr/share/polkit-1/rules.d/50-local.vpnsync.link.rules /usr/lib/systemd/system/vpn-sync-link.service /usr/lib/systemd/system/vpn-sync-link-block.service /usr/lib/NetworkManager/dispatcher.d/90-vpn-sync-link"
run "test -x /usr/lib/vpn-sync-link/vpn-sync-link && ls $helper > /dev/null" || fail "the .deb didn't bring the helper, its policy and services"
ok "it brought the part that connects this computer"
# (as after a connection: the update must leave what it keeps, the removal must not)
run 'mkdir -p /var/lib/vpn-sync-link && printf "block=no\nstart=yes\n" > /var/lib/vpn-sync-link/options'

# not signed yet: refused, nothing downloaded but the list and its (missing) signature
out=$(trial u /opt/vpn-sync-app --root-stand-in 2>&1) && fail "took a release with no signature"
grep -q "isn't ready yet" <<< "$out" || fail "no signature: $out"
grep -q "VPN-Sync-$new-linux-$arch.deb" "$work/github.log" && fail "downloaded the file of an unsigned release"
ok "a release with no signature yet: \"$(grep -o "The update to [^\"]*while\." <<< "$out" | head -1)\""

swift "$here/packaging/release-signing.swift" sign "$work/key" "$work/release/v$new/SHA256SUMS" > "$work/release/v$new/SHA256SUMS.sig"
swift "$here/packaging/release-signing.swift" verify "$public" "$work/release/v$new/SHA256SUMS" "$work/release/v$new/SHA256SUMS.sig"

z=$(crashed)
out=$(trial u /opt/vpn-sync-app --root-stand-in 2>&1) || fail "the .deb's update: $out"
echo "$out" | sed 's/^/    /'
[ "$(run "dpkg-query -W -f '\${Version}' vpn-sync-app")" = "$new" ] || fail "the .deb isn't $new after the update"
grep -q "Deb" <<< "$out" || fail "not found as installed from the .deb"
run "test -x /usr/lib/vpn-sync-link/vpn-sync-link && ls $helper > /dev/null" || fail "the update lost the helper"
run 'grep -qx start=yes /var/lib/vpn-sync-link/options' || fail "the update forgot the connection"
ok "the update kept the helper and what it keeps"
pid=$(opened "/opt/vpn-sync-app/bin/VPN Sync" "$z") || fail "the app didn't open again"
run "ls /tmp | grep -c vpn-sync-update" > /dev/null && fail "the root folder was left behind"
[ -z "$(run "ls -A /home/u/.cache/vpn-sync-app/update 2>/dev/null")" ] || fail "the download was left"
if [ "$pid" = crashed ]; then
	ok "the .deb: $old replaced by $new through apt-get; $new $launcher_died"
else
	v=$(version_of "$pid")
	[ "$v" = "$new" ] || fail "the app that opened again is $v"
	[ "$(run "/opt/java/openjdk/bin/jcmd $pid VM.system_properties" | sed -n 's/^jpackage.app-path=//p')" = "/opt/vpn-sync-app/bin/VPN Sync" ] \
		|| fail "jpackage.app-path isn't the launcher's"
	run "kill $pid"
	ok "the .deb: $old replaced by $new through apt-get, and $new opened again by itself (pid $pid)"
fi

# ---- the .tar.gz, in u's home ----
run "su u -c 'mkdir -p ~/apps && tar -xzf /work/old/VPN-Sync-$old-linux-$arch.tar.gz -C ~/apps'"
app=/home/u/apps/vpn-sync-app
# a changed file: refused, the folder as it was
cp "$work/release/v$new/VPN-Sync-$new-linux-$arch.tar.gz" "$work/good.tar.gz"
printf 'x' >> "$work/release/v$new/VPN-Sync-$new-linux-$arch.tar.gz"
out=$(trial u $app 2>&1) && fail "took a changed file"
grep -q "isn't the signed release" <<< "$out" || fail "changed file: $out"
run "grep -q 'vpnsync.version=$old' '$app/lib/app/VPN Sync.cfg'" || fail "the folder changed after a refused file"
[ "$(run "ls -A /home/u/.cache/vpn-sync-app/update 2>/dev/null | wc -l")" = 0 ] || fail "the refused download was left"
ok "a changed .tar.gz: \"The download isn't the signed release, so it wasn't installed.\", nothing changed"
mv "$work/good.tar.gz" "$work/release/v$new/VPN-Sync-$new-linux-$arch.tar.gz"

z=$(crashed)
out=$(trial u $app 2>&1) || fail "the .tar.gz's update: $out"
echo "$out" | sed 's/^/    /'
grep -q "TarGz" <<< "$out" || fail "not found as unpacked from the .tar.gz"
pid=$(opened "$app/bin/VPN Sync" "$z") || fail "the app didn't open again"
[ "$pid" = crashed ] || [ "$(version_of "$pid")" = "$new" ] || fail "the app that opened again isn't $new"
run "grep -q 'vpnsync.version=$new' '$app/lib/app/VPN Sync.cfg'" || fail "the folder isn't $new"
[ "$(run "ls -A /home/u/apps")" = "vpn-sync-app" ] || fail "something was left beside the folder: $(run "ls -A /home/u/apps")"
[ "$(run "stat -c %U $app/bin")" = u ] || fail "the new folder isn't the user's"
[ -z "$(run "ls -A /home/u/.cache/vpn-sync-app/update 2>/dev/null")" ] || fail "the download was left"
if [ "$pid" = crashed ]; then
	ok "the .tar.gz: the folder of $old swapped for $new and the old one deleted; $new $launcher_died"
else
	run "kill $pid"
	ok "the .tar.gz: the folder of $old swapped for $new, the old one deleted, and $new opened again by itself (pid $pid)"
fi
# ---- what connects the computer: in the new .tar.gz's app, and gone with the package ----
run "cat '$app'/lib/app/*.jar > /dev/null && for j in '$app'/lib/app/*.jar; do /opt/java/openjdk/bin/jar tf \"\$j\"; done | grep -qx linux-link/vpn-sync-link" \
	|| fail "the .tar.gz's app doesn't carry the helper to install"
ok "the .tar.gz's app carries the helper to install"
run "DEBIAN_FRONTEND=noninteractive apt-get remove -y -q vpn-sync-app" > "$work/deb-remove.log" 2>&1 || fail "removing the .deb"
left=$(run "ls -d $helper /usr/lib/vpn-sync-link /var/lib/vpn-sync-link /run/vpn-sync-link 2>/dev/null" || true)
[ -z "$left" ] || fail "removing the .deb left: $left"
ok "removing the package left nothing of the connection"
echo "linux-trial: all good"
