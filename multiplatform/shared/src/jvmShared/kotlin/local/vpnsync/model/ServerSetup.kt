package local.vpnsync.model

// Setting a server up from this app (InstallPanel in app/ServerViews.swift, and `vpn-sync server probe` and
// `server install` in the vpn-sync command): what the server has, what to put on it, and the command that does it.
// Nothing here talks to a server; the store does (StoreSetup.kt).

import local.vpnsync.tr

/**
 * The script `vpn-sync server probe` runs on the server, word for word (a test compares it with the command's): what
 * it has of OpenVPN, WireGuard, Reality and VPN Sync's tools, and which package manager. It is a fixed text, run as root.
 */
const val SETUP_PROBE_SCRIPT = """
. /etc/os-release 2>/dev/null && echo "OS=${'$'}PRETTY_NAME"
if [ -f /etc/openvpn/server/server.conf ]; then
  echo "OPENVPN=${'$'}(awk '/^proto /{p=${'$'}2; sub("-server","",p)} /^port /{n=${'$'}2} END{print p" "n}' /etc/openvpn/server/server.conf)"
else echo "OPENVPN=none"; fi
if [ -f /etc/wireguard/wg0.conf ]; then
  echo "WIREGUARD=udp ${'$'}(awk -F" = " "/^ListenPort/{print \${'$'}2}" /etc/wireguard/wg0.conf)"
else echo "WIREGUARD=none"; fi
if [ -f /usr/local/etc/xray/vpn-sync-keys ]; then echo "REALITY=tcp ${'$'}(awk "\${'$'}1==\"port\" {print \${'$'}2; exit}" /usr/local/etc/xray/vpn-sync-keys)"
else echo "REALITY=none"; fi
if [ -x /usr/local/sbin/vpn-export-profiles ] && [ -f /usr/local/lib/vpn-sync/common.sh ] && [ -f /etc/vpn-sync.conf ]; then echo "TOOLS=installed"; else echo "TOOLS=none"; fi
command -v apt-get >/dev/null && echo "PKG=apt" || { command -v dnf >/dev/null && echo "PKG=dnf" || echo "PKG=unsupported"; }
echo "PUBLIC_IP=${'$'}(curl -4 -fsS -m 6 https://checkip.amazonaws.com 2>/dev/null | tr -d "[:space:]")"
"""

/** Where an installed VPN listens: "udp 1194". A VPN the probe found with no port it could read has none. */
data class Listen(val proto: String, val port: Int?) {
    val text: String get() = if (port == null) proto.uppercase() else "${proto.uppercase()} $port"
}

/** What the probe found on the server. */
data class SetupProbe(
    val os: String?,
    val openvpn: Listen?,
    val wireguard: Listen?,
    val reality: Listen?,
    /** VPN Sync's tools are all there. */
    val tools: Boolean,
    /** apt, dnf or unsupported. */
    val packages: String?,
    val publicIP: String?,
) {
    val hasOpenVPN: Boolean get() = openvpn != null
    val hasWireGuard: Boolean get() = wireguard != null
    val hasReality: Boolean get() = reality != null
    val supported: Boolean get() = packages == "apt" || packages == "dnf"
    /** No VPN is on it yet. */
    val fresh: Boolean get() = !hasOpenVPN && !hasWireGuard

    companion object {
        /** The probe's KEY=value lines. What isn't one is left out. */
        fun parse(text: String): SetupProbe? {
            val kv = text.lines().mapNotNull { l ->
                val i = l.indexOf('=')
                if (i <= 0) null else Pair(l.substring(0, i), l.substring(i + 1).trim())
            }.toMap()
            // (an answer with no system name isn't the probe's)
            val os = kv["OS"]?.takeIf { it.isNotEmpty() } ?: return null
            fun listen(key: String, udp: Boolean = false): Listen? {
                val v = kv[key] ?: return null
                if (v == "none") return null
                val f = v.split(" ").filter { it.isNotEmpty() }
                val proto = if (udp) "udp" else if (f.firstOrNull()?.startsWith("tcp") == true) "tcp" else "udp"
                val port = f.getOrNull(1)?.takeIf { f.size == 2 }?.toIntOrNull()?.takeIf { it in 1..65535 }
                return Listen(proto, port)
            }
            return SetupProbe(os, listen("OPENVPN"), listen("WIREGUARD", udp = true), listen("REALITY"),
                kv["TOOLS"] == "installed", kv["PKG"], kv["PUBLIC_IP"]?.takeIf { it.isNotEmpty() })
        }
    }
}

/** What to put on the server: the form's fields as typed (ports as text), and the checks the Mac's panel makes of them. */
data class SetupChoices(
    val openvpn: Boolean = true,
    val openvpnProto: String = "tcp",
    val openvpnPort: String = "443",
    val wireguard: Boolean = true,
    val wireguardPort: String = "443",
    val reality: Boolean = false,
    val realityPort: String = "443",
    /** The DNS menu's number (1-7, as the installer takes it). */
    val dns: Int = 3,
    /** It was picked in the menu: sent also when no VPN is installed (new devices get it). */
    val dnsChosen: Boolean = false,
    val client: String = "client",
) {
    companion object {
        val dnsChoices: List<Pair<Int, String>> get() = listOf(
            1 to tr("System resolvers"), 2 to "Google", 3 to "Cloudflare 1.1.1.1", 4 to "OpenDNS", 5 to "Quad9", 6 to "Gcore", 7 to "AdGuard")
        private val deviceName = Regex("^[A-Za-z0-9_][A-Za-z0-9_-]{0,14}$")
        private val portText = Regex("^[0-9]{1,5}$")

        /** A port as typed, when it is one (1-65535); "0443" is 443. */
        fun port(text: String): Int? = text.takeIf { portText.matches(it) }?.toInt()?.takeIf { it in 1..65535 }

        /**
         * What a server gets without anyone choosing: the VPNs it doesn't have, on the ports the Mac's panel starts with, and
         * on a server with no VPN yet Reality too (what still gets through where the other two are blocked).
         */
        fun defaults(p: SetupProbe): SetupChoices =
            SetupChoices(openvpn = !p.hasOpenVPN, wireguard = !p.hasWireGuard, reality = p.fresh && !p.hasReality).placed(p)
    }

    /**
     * Reality belongs on TCP 443, so OpenVPN leaves it that port and takes UDP 1194, unless its port was typed. (When an
     * installed OpenVPN is on TCP 443, Reality goes to 8443 until that one is moved.) Call it after the Reality tick changes.
     */
    fun placed(p: SetupProbe): SetupChoices {
        val o = p.openvpn
        return if (o != null) {
            if (realityPort == "443" || realityPort == "8443") copy(realityPort = if (o.proto == "tcp" && o.port == 443) "8443" else "443") else this
        } else if (reality && openvpnProto == "tcp" && openvpnPort == "443") copy(openvpnProto = "udp", openvpnPort = "1194")
        else if (!reality && openvpnProto == "udp" && openvpnPort == "1194") copy(openvpnProto = "tcp", openvpnPort = "443")
        else this
    }

    /** What OpenVPN will be on after setup: the installed one's, or the one asked for; null: none. */
    private fun finalOpenVPN(p: SetupProbe): Pair<String, String>? =
        if (p.hasOpenVPN) p.openvpn?.let { Pair(it.proto, it.port?.toString() ?: "") } else if (openvpn) Pair(openvpnProto, openvpnPort) else null
    private fun finalWireGuard(p: SetupProbe): String? =
        if (p.hasWireGuard) p.wireguard?.port?.toString() ?: "" else if (wireguard) wireguardPort else null

    /** Whether OpenVPN or WireGuard will be installed (so the first device is made). */
    fun installsVPN(p: SetupProbe): Boolean = (!p.hasOpenVPN && openvpn) || (!p.hasWireGuard && wireguard)
    fun installsReality(p: SetupProbe): Boolean = !p.hasReality && reality
    fun installsAnything(p: SetupProbe): Boolean = installsVPN(p) || installsReality(p)

    /** What is wrong with them, in the words of the Mac's panel; null when they can be installed. */
    fun problem(p: SetupProbe): String? {
        fun ok(s: String) = port(s) != null
        val o = finalOpenVPN(p)
        val w = finalWireGuard(p)
        // (an installed VPN's port is the server's own: only what is chosen here is checked)
        if (o != null && !(p.hasOpenVPN && o.second.isEmpty()) && !ok(o.second)) return tr("OpenVPN port must be 1–65535.")
        if (w != null && !(p.hasWireGuard && w.isEmpty()) && !ok(w)) return tr("WireGuard port must be 1–65535.")
        if (o != null && w != null && o.first == "udp" && ok(w) && port(o.second) == port(w)) return tr("OpenVPN (UDP) and WireGuard can't share a UDP port.")
        if (o != null && o.first == "tcp" && o.second == "22") return tr("TCP 22 is SSH's port.")
        if (installsReality(p)) {
            if (!ok(realityPort)) return tr("Reality port must be 1–65535.")
            if (port(realityPort) == 22) return tr("TCP 22 is SSH's port.")
            if (o != null && o.first == "tcp" && ok(o.second) && port(o.second) == port(realityPort)) return tr("OpenVPN already uses TCP %@; pick another Reality port.", realityPort)
        }
        if (installsVPN(p) && !deviceName.matches(client)) return tr("First device name: 1–15 letters, numbers, - or _.")
        if (!p.hasOpenVPN && !p.hasWireGuard && !openvpn && !wireguard) return tr("Choose at least one VPN to install.")
        return null
    }

    /**
     * The arguments of install.sh (server_install's, in the Mac panel's order): only what passed [problem], and only
     * checked words, numbers and one name, so none of it can be anything else on the server's command line. The DNS only
     * when a VPN is installed or it was picked (without it the server keeps its own choice), and the first device's name
     * only when a VPN is installed (nothing else makes one).
     */
    fun arguments(p: SetupProbe): List<String> {
        require(problem(p) == null) { "choices that can't be installed" }
        val a = mutableListOf<String>()
        if (installsVPN(p) || dnsChosen) a += listOf("--dns", dns.toString())
        if (installsVPN(p)) a += listOf("--client", client)
        if (!p.hasOpenVPN) {
            if (openvpn) a += listOf("--openvpn-proto", openvpnProto, "--openvpn-port", port(openvpnPort).toString()) else a += "--no-openvpn"
        }
        if (!p.hasWireGuard) {
            if (wireguard) a += listOf("--wireguard-port", port(wireguardPort).toString()) else a += "--no-wireguard"
        }
        if (installsReality(p)) a += listOf("--reality", "--reality-port", port(realityPort).toString())
        return a
    }

    /** The ports that must be open once it is installed, from the choices alone ("TCP 443 for Reality" and so on). */
    fun ports(p: SetupProbe): List<ServerPort> {
        val out = mutableListOf<ServerPort>()
        finalOpenVPN(p)?.let { o -> port(o.second)?.let { out += ServerPort("openvpn", o.first, it) } }
        finalWireGuard(p)?.let { w -> port(w)?.let { out += ServerPort("wireguard", "udp", it) } }
        if (p.hasReality) p.reality?.port?.let { out += ServerPort("reality", "tcp", it) }
        else if (installsReality(p)) port(realityPort)?.let { out += ServerPort("reality", "tcp", it) }
        return out
    }
}

/**
 * What the installer is run with, and how. `update tools` leaves the VPNs as they are.
 *
 * The installer runs on the server by itself, not over the app's connection: a phone that goes to the background, or a
 * network that drops, would otherwise end it halfway (it has no terminal, and a lost channel kills it). Each run has a
 * folder of its own under [BASE] that only root can read (its arguments and output may be private): the bundle, the
 * runner, its output (log) and, once it has ended, its exit code (rc). The app follows the log over SSH from the line it
 * got to, as often as it has to, until the exit code is there, or the runner is gone without one (the server restarted,
 * or it was ended). A run that is going, this app's or one of `vpn-sync server install` (/tmp/vpn-sync-bundle), keeps
 * another from starting.
 */
object SetupCommand {
    val toolsOnly: List<String> = listOf("--no-openvpn", "--no-wireguard")
    /** Where each run's folder is: root's only. */
    const val BASE = "/var/lib/vpn-sync-setup"

    private val word = Regex("^[A-Za-z0-9_./-]+$")
    private val runId = Regex("^[0-9a-f]{16}$")

    /** A new run's name: 16 hex digits. */
    fun newId(random: java.util.Random = java.security.SecureRandom()): String =
        (1..8).joinToString("") { "%02x".format(random.nextInt(256)) }

    /** A run's name, as this app makes them. */
    fun isRunId(id: String): Boolean = runId.matches(id)
    private fun checked(id: String): String = id.also { require(isRunId(it)) { "not a run's name" } }

    /** Where the bundle is unpacked as the login's user (mode 700; a folder of this run's own, never one that is there already). */
    fun upload(id: String): String = "mkdir -m 700 /tmp/vpn-sync-bundle-${checked(id)} && tar xzf - -C /tmp/vpn-sync-bundle-$id"

    /**
     * The script that starts a run, sent to `bash -s` as root: unless a run is going, it moves the upload into the run's
     * folder, writes the runner and the follower, and starts the runner in a session of its own (setsid, or nohup where
     * there is none). It says "STARTED <id>", "BUSY <id>" (another run of this app's, or "other": the command's), or
     * "NOUPLOAD". Runs of more than a week ago are taken away, and the bundles of runs that have ended.
     */
    fun start(id: String, arguments: List<String>): String {
        checked(id)
        // (only what the panel makes: a fixed word, a number, the device's name; anything else never reaches a server)
        require(arguments.all { word.matches(it) }) { "an argument that isn't a plain word" }
        val args = arguments.joinToString("") { " $it" }
        val d = "$BASE/$id"
        return """
set -u
base=$BASE d=$d up=/tmp/vpn-sync-bundle-$id
mkdir -p -m 700 "${'$'}base" && chown 0:0 "${'$'}base" && chmod 700 "${'$'}base" || exit 1
exec 9>"${'$'}base/lock"
if command -v flock >/dev/null; then flock -w 30 9 || { echo "BUSY lock"; exit 0; }; fi
busy=""
for f in /proc/[0-9]*/cmdline; do
  a=(); mapfile -d '' a < "${'$'}f" 2>/dev/null || continue
  c="${'$'}{a[*]:-}"
  case "${'$'}c" in
    "bash ${'$'}base/"*"/run") b=${'$'}{c#"bash ${'$'}base/"}; busy=${'$'}{b%/run} ;;
    "bash ${'$'}base/"*"/bundle/install.sh"*) b=${'$'}{c#"bash ${'$'}base/"}; busy=${'$'}{busy:-${'$'}{b%%/*}} ;;
    *"/tmp/vpn-sync-bundle/install.sh"*) busy=${'$'}{busy:-other} ;;
  esac
done
now=${'$'}(date +%s)
for o in "${'$'}base"/*/; do
  o=${'$'}{o%/}; [ -d "${'$'}o" ] || continue
  if [ ! -e "${'$'}o/rc" ] && [ -s "${'$'}o/started" ] && [ ${'$'}((now - ${'$'}(cat "${'$'}o/started"))) -lt 60 ]; then busy=${'$'}{busy:-${'$'}{o##*/}}; fi
done
if [ -n "${'$'}busy" ]; then rm -rf "${'$'}up"; echo "BUSY ${'$'}busy"; exit 0; fi
for o in "${'$'}base"/*/; do
  o=${'$'}{o%/}; [ -d "${'$'}o" ] || continue
  rm -rf "${'$'}o/bundle"
  if [ -n "${'$'}(find "${'$'}o" -maxdepth 0 -mtime +7)" ]; then rm -rf "${'$'}o"; fi
done
find /tmp -maxdepth 1 -name 'vpn-sync-bundle-*' -mmin +1440 -exec rm -rf {} + 2>/dev/null
[ -d "${'$'}up" ] || { echo "NOUPLOAD"; exit 0; }
mkdir -m 700 "${'$'}d" && mv "${'$'}up" "${'$'}d/bundle" && chown -R 0:0 "${'$'}d/bundle" || exit 1
cat > "${'$'}d/run" <<'RUN'
${runner(id, args)}
RUN
cat > "${'$'}d/follow" <<'FOLLOW'
${follower(id)}
FOLLOW
(umask 077; : > "${'$'}d/log"; date +%s > "${'$'}d/started")
cd /
# (without the lock: it is this script's only)
if command -v setsid >/dev/null; then setsid bash "${'$'}d/run" </dev/null >/dev/null 2>&1 9>&- &
else nohup bash "${'$'}d/run" </dev/null >/dev/null 2>&1 9>&- & fi
echo "STARTED $id"
""".trimStart()
    }

    /** The runner: the installer with its output in the log, the bundle taken away, then its exit code. */
    private fun runner(id: String, args: String): String = """
d=$BASE/$id
cd "${'$'}d" || exit 1
bash "${'$'}d/bundle/install.sh"$args </dev/null >>"${'$'}d/log" 2>&1
rc=${'$'}?
rm -rf "${'$'}d/bundle"
if [ -s "${'$'}d/log" ] && [ -n "${'$'}(tail -c 1 "${'$'}d/log")" ]; then echo >>"${'$'}d/log"; fi
echo "${'$'}rc" >"${'$'}d/rc.new" && mv "${'$'}d/rc.new" "${'$'}d/rc"
""".trim()

    /**
     * The follower: the log from line N on, each line as "|line", as it comes; then "=RC <code>" once the exit code is
     * there, or "=GONE" when neither the runner nor the installer is there any more and no exit code was left.
     */
    private fun follower(id: String): String = """
d=$BASE/$id
n=${'$'}{1:-0}
case "${'$'}n" in ''|*[!0-9]*) n=0 ;; esac
alive() {
  local f a
  for f in /proc/[0-9]*/cmdline; do
    a=(); mapfile -d '' a < "${'$'}f" 2>/dev/null || continue
    case "${'$'}{a[*]:-}" in "bash ${'$'}d/run"|"bash ${'$'}d/bundle/install.sh"*) return 0 ;; esac
  done
  return 1
}
quiet=0
while :; do
  fin=0; [ -e "${'$'}d/rc" ] && fin=1
  t=${'$'}(( ${'$'}(wc -l < "${'$'}d/log" 2>/dev/null || echo 0) ))
  if [ "${'$'}t" -gt "${'$'}n" ]; then sed -n "${'$'}((n + 1)),${'$'}{t}p" "${'$'}d/log" | sed 's/^/|/'; n=${'$'}t; quiet=0; fi
  if [ ${'$'}fin = 1 ]; then echo "=RC ${'$'}(cat "${'$'}d/rc")"; exit 0; fi
  quiet=${'$'}((quiet + 1))
  if [ ${'$'}quiet -ge 3 ]; then
    quiet=0
    if ! alive; then sleep 1; [ -e "${'$'}d/rc" ] && continue; echo "=GONE"; exit 0; fi
  fi
  sleep 1
done
""".trim()

    /** Follows a run's log from line [from] on (as root: the folder is root's). */
    fun follow(sudo: String, id: String, from: Int): String = "${sudo}bash $BASE/${checked(id)}/follow $from"

    /** Takes a run's folder away once its end is known here. */
    fun finish(id: String): String = "rm -rf $BASE/${checked(id)}"

    /** One line of the follower: a line of the installer's output, its exit code, or that it ended without one. */
    sealed class Followed {
        data class Line(val text: String) : Followed()
        data class Ended(val code: Int) : Followed()
        data object Gone : Followed()

        companion object {
            fun parse(line: String): Followed? = when {
                line.startsWith("|") -> Line(line.substring(1))
                line == "=GONE" -> Gone
                line.startsWith("=RC ") -> line.substring(4).trim().toIntOrNull()?.let { Ended(it) }
                else -> null
            }
        }
    }

    /** The server answered that its tools aren't there (sudo or the shell says so). */
    fun missingTools(e: Throwable): Boolean {
        if (e is SSHError.Command && e.code == 127) return true
        val m = e.message ?: return false
        return m.contains("command not found", ignoreCase = true) || m.contains("No such file", ignoreCase = true)
    }
}
