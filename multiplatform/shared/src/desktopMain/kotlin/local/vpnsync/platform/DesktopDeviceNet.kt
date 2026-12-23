package local.vpnsync.platform

import java.io.File
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Proxy
import local.vpnsync.model.Protection
import local.vpnsync.model.Protection.Resolver
import local.vpnsync.model.Protection.Resolver.Side
import local.vpnsync.probe.DeviceNet
import local.vpnsync.probe.Route
import local.vpnsync.probe.SystemProxy

/**
 * This computer's way out, for "Am I Protected?". Linux: the interfaces as /sys tells them, systemd-resolved's
 * `resolvectl` or /etc/resolv.conf, the proxy from the environment or GNOME's settings. Windows: the adapter's
 * description, `Get-DnsClientServerAddress` for the adapter traffic leaves by, the proxy from the registry. macOS
 * (for development): the interface names and /etc/resolv.conf. What can't be found is left unknown.
 */
class DesktopDeviceNet(
    private val os: String,
    private val env: Map<String, String> = System.getenv(),
    private val root: File = File("/"),
    /** A command's output, or null; the tests give their own. */
    private val command: (List<String>) -> String? = { DesktopNetwork.run(*it.toTypedArray(), timeoutMs = 6000) },
) : DeviceNet {
    override fun side(address: String): Side? = Route.side(address, ::isTunnel)

    private fun isTunnel(i: NetworkInterface): Boolean =
        if (os == "windows") windowsTunnel(i.displayName ?: i.name) else tunnelNamed(i.name)

    /** A VPN's interface by its name, and on Linux by what /sys says (wg-quick's and others are named freely). */
    fun tunnelNamed(name: String): Boolean {
        if (Route.tunnelName(name)) return true
        if (os != "linux" || name.contains('/') || name.startsWith(".")) return false
        val dir = File(root, "sys/class/net/$name")
        return File(dir, "tun_flags").exists() || read(File(dir, "uevent"))?.contains("DEVTYPE=wireguard") == true
    }

    override fun proxy(): SystemProxy? = when (os) {
        "windows" -> command(listOf("reg", "query", "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings"))?.let { windowsProxy(it) }
        "linux" -> envProxy(env) ?: gnomeProxy()
        else -> null
    }

    override fun resolvers(): List<Resolver> = when (os) {
        "windows" -> windowsResolvers()
        "linux" -> linuxResolvers()
        else -> sided(nameservers(read(File(root, "etc/resolv.conf")) ?: ""))
    }

    private fun sided(addresses: List<String>): List<Resolver> =
        addresses.distinct().mapNotNull { a -> side(a)?.let { Resolver(a.substringBefore('%'), it) } }

    private fun linuxResolvers(): List<Resolver> {
        val plain = nameservers(read(File(root, "etc/resolv.conf")) ?: "")
        if (plain.isEmpty() || plain.any { it != "127.0.0.53" && it != "127.0.0.54" }) return sided(plain)
        // systemd-resolved stands in between: it knows who is asked, link by link
        val dns = command(listOf("resolvectl", "dns"))
        if (dns != null) {
            val asked = asked(dns, command(listOf("resolvectl", "domain")) ?: "", command(listOf("resolvectl", "default-route")) ?: "")
            if (asked.isNotEmpty()) {
                return asked.mapNotNull { (link, a) ->
                    // (a link's server is asked over that link, whatever the routes say)
                    val side = if (link == null) side(a) else if (side(a) == Side.own) Side.own else if (tunnelNamed(link)) Side.inside else Side.outside
                    side?.let { Resolver(a.substringBefore('%'), it) }
                }.distinct()
            }
        }
        // Its list of servers doesn't say which are used: with some inside the VPN and some not, it isn't known.
        val all = sided(nameservers(read(File(root, "run/systemd/resolve/resolv.conf")) ?: ""))
        return if (all.any { it.side == Side.inside } && all.any { it.side == Side.outside }) emptyList() else all
    }

    private fun windowsResolvers(): List<Resolver> {
        val mine = Route.local("1.1.1.1")?.hostAddress?.takeIf { Protection.isV4(it) } ?: return emptyList()
        val out = command(listOf(
            "powershell", "-NoProfile", "-NonInteractive", "-Command",
            "\$i = (Get-NetIPAddress -IPAddress '$mine').InterfaceIndex; (Get-DnsClientServerAddress -InterfaceIndex \$i).ServerAddresses; '--'; " +
                "\$u = (Get-NetAdapter | Where-Object Status -eq 'Up').ifIndex; (Get-DnsClientServerAddress | Where-Object { \$_.InterfaceIndex -ne \$i -and \$u -contains \$_.InterfaceIndex }).ServerAddresses",
        )) ?: return emptyList()
        val adapter = try { NetworkInterface.getByInetAddress(java.net.InetAddress.getByName(mine))?.displayName } catch (_: Exception) { null }
        return windowsAsked(sided(windowsServers(out.substringBefore("--"))), sided(windowsServers(out.substringAfter("--", ""))), adapter ?: "")
    }

    private fun gnomeProxy(): SystemProxy? {
        fun get(vararg key: String) = command(listOf("gsettings", "get") + key)?.trim()?.trim('\'')
        return when (get("org.gnome.system.proxy", "mode")) {
            "auto" -> SystemProxy()
            "manual" -> listOf("https" to Proxy.Type.HTTP, "http" to Proxy.Type.HTTP, "socks" to Proxy.Type.SOCKS).firstNotNullOfOrNull { (kind, type) ->
                val host = get("org.gnome.system.proxy.$kind", "host")?.takeIf { it.isNotEmpty() }
                val port = get("org.gnome.system.proxy.$kind", "port")?.toIntOrNull()?.takeIf { it in 1..65535 }
                if (host != null && port != null) SystemProxy(Proxy(type, InetSocketAddress(host, port))) else null
            }
            else -> null
        }
    }

    private fun read(f: File): String? = try { f.takeIf { it.isFile && it.length() < 100_000 }?.readText() } catch (_: Exception) { null }

    companion object {
        /** The `nameserver` lines of a resolv.conf. */
        fun nameservers(text: String): List<String> =
            text.lines().map { it.trim().split(Regex("\\s+")) }.filter { it.size >= 2 && it[0] == "nameserver" }
                .map { it[1] }.filter { Protection.isV4(it) || Protection.isV6(it.substringBefore('%')) }

        /** `resolvectl dns|domain|default-route`: what stands after each link's colon; null is Global. */
        fun links(text: String): Map<String?, List<String>> {
            val out = LinkedHashMap<String?, List<String>>()
            var last: String? = null
            var any = false
            for (line in text.lines()) {
                if (line.isBlank()) continue
                val m = Regex("""^(?:Global|Link \d+ \(([^)]+)\)):(.*)$""").find(line)
                val words: String
                if (m != null) {
                    last = m.groups[1]?.value?.substringBefore('@'); any = true
                    words = m.groupValues[2]
                } else if (any && line.first().isWhitespace()) {
                    words = line          // (a long list goes on in the next line)
                } else continue
                out[last] = out[last].orEmpty() + words.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
            }
            return out
        }

        /**
         * The servers systemd-resolved asks for a public name, each with its link (null: the global ones): those of the
         * links that take every name ("~."), else the global ones and those of the links that are a default route.
         */
        fun asked(dns: String, domain: String, defaultRoute: String): List<Pair<String?, String>> {
            val servers = links(dns)
            val all = links(domain).filterValues { "~." in it }.keys
            val not = links(defaultRoute).filterValues { "no" in it }.keys
            val used = servers.keys.filter { if (all.isNotEmpty()) it in all else it == null || it !in not }
            return used.flatMap { link ->
                servers[link].orEmpty().map { it.substringBefore('#') }
                    .filter { Protection.isV4(it) || Protection.isV6(it.substringBefore('%')) }
                    .map { link to it }
            }
        }

        /** The addresses Get-DnsClientServerAddress printed, without the placeholders Windows shows where none is set. */
        fun windowsServers(out: String): List<String> =
            out.lines().map { it.trim() }.filter { Protection.isV4(it) || Protection.isV6(it.substringBefore('%')) }
                .filterNot { it.lowercase().startsWith("fec0:") }.distinct()

        /**
         * Windows may ask the other adapters' servers too, whichever answers first. WireGuard's app stops that; of another VPN
         * it can't be told, so with a server outside the VPN on one of them it isn't known who is asked.
         */
        fun windowsAsked(mine: List<Resolver>, others: List<Resolver>, adapter: String): List<Resolver> =
            if ("wireguard" !in adapter.lowercase() && mine.all { it.side == Side.inside } && others.any { it.side == Side.outside }) emptyList() else mine

        /** Whether a Windows adapter's description is a VPN's. (A PPPoE line isn't one.) */
        fun windowsTunnel(description: String): Boolean {
            val d = description.lowercase()
            if ("pppoe" in d) return false
            return listOf("wireguard", "wintun", "tap-windows", "tap-win32", "openvpn", "sing-tun", "tailscale", "vpn").any { it in d } ||
                Regex("""\b(tun|ppp)\d*\b""").containsMatchIn(d)
        }

        /** `reg query` of Internet Settings. */
        fun windowsProxy(out: String): SystemProxy? {
            val values = out.lines().mapNotNull { l ->
                val p = l.trim().split(Regex("\\s+"), limit = 3)
                if (p.size == 3 && p[1].startsWith("REG_")) p[0] to p[2] else null
            }.toMap()
            if (values["ProxyEnable"] == "0x1") {
                val server = values["ProxyServer"] ?: return SystemProxy()
                // "host:port", or "http=host:port;https=host:port;socks=host:port"
                if ('=' !in server) return SystemProxy(proxy(Proxy.Type.HTTP, server))
                val each = server.split(';').mapNotNull { e -> e.split('=', limit = 2).takeIf { it.size == 2 }?.let { it[0] to it[1] } }.toMap()
                val via = each["https"]?.let { proxy(Proxy.Type.HTTP, it) } ?: each["http"]?.let { proxy(Proxy.Type.HTTP, it) }
                    ?: each["socks"]?.let { proxy(Proxy.Type.SOCKS, it) }
                return SystemProxy(via)
            }
            return if (values["AutoConfigURL"].isNullOrBlank()) null else SystemProxy()
        }

        /** https_proxy, all_proxy, http_proxy, in either case. */
        fun envProxy(env: Map<String, String>): SystemProxy? {
            val v = listOf("https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY", "http_proxy", "HTTP_PROXY")
                .firstNotNullOfOrNull { env[it]?.takeIf { s -> s.isNotBlank() } } ?: return null
            val type = if (v.lowercase().startsWith("socks")) Proxy.Type.SOCKS else Proxy.Type.HTTP
            return SystemProxy(proxy(type, v.substringAfter("://").substringBefore('/').substringAfterLast('@')))
        }

        /** "host:port" (a scheme before it is left out); null when it isn't that. */
        private fun proxy(type: Proxy.Type, at: String): Proxy? {
            val a = at.substringAfter("://").trimEnd('/')
            val port = a.substringAfterLast(':', "").toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            val host = a.substringBeforeLast(':').trim('[', ']').takeIf { it.isNotEmpty() } ?: return null
            return Proxy(type, InetSocketAddress(host, port))
        }
    }
}
