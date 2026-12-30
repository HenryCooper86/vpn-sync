package local.vpnsync.model

import local.vpnsync.tr

// Dynamic DNS (vpn-ddns; shared/DynamicDNS.swift): a name that follows the server's IP, in every profile and link
// instead of the IP. "DDNS on <provider> <name> <IP> <where the name leads|-> <last update> <problem|->" or "DDNS off".
// With a name of the owner's own the server moves nothing: it only says where the name leads.

data class DynamicDNS(
    val provider: String = "", val name: String = "", val ip: String = "", val leads: List<String> = emptyList(), val problem: String? = null,
) {
    val leadsHere: Boolean get() = ip in leads

    /** What `vpn-ddns status` said: [dns] is null when it's off. */
    data class Status(val dns: DynamicDNS?)

    enum class Provider(val raw: String) {
        duckdns("duckdns"), cloudflare("cloudflare"), own("own");

        // (read when shown, not when the enum is made: the language is set after the app starts)
        val label: String get() = when (this) { duckdns -> "DuckDNS"; cloudflare -> "Cloudflare"; own -> tr("Your own name") }
    }

    /** Nothing to look at. A name of the owner's own goes by where it leads alone: its "problem" only says that again. */
    val allGood: Boolean get() = leadsHere && (provider == Provider.own.raw || problem == null)

    /** Where it stands, in words: it leads here, doesn't yet, or the last update failed. */
    val statusText: String get() {
        if (provider == Provider.own.raw) return if (leadsHere) tr("It leads to %@, the server's IP.", ip)
            else tr("It doesn't lead to the server's IP %@. It's a name of your own: change its record where you keep your DNS.", ip)
        problem?.let { return tr("The last update failed: %@. It's tried again every 15 minutes.", it) }
        if (!leadsHere) return tr("It doesn't lead to the server's IP %@ yet. The server moves it by itself within 15 minutes.", ip)
        return tr("It leads to %@, the server's IP.", ip)
    }
    val providerName: String get() = Provider.entries.firstOrNull { it.raw == provider }?.label ?: provider

    companion object {
        /** What a name of the owner's own is: said when it's chosen, and under it once it's on. */
        val ownExplanation: String get() = tr("A name you keep pointed at this server yourself, at any DNS provider: give it an A record for the server's IP first. No token. The server never moves it, so it works best with a static IP, and it alerts you when the name leads elsewhere.")

        /** The name as the server keeps it: in small letters, and DuckDNS's with .duckdns.org. */
        fun fullName(name: String, p: Provider): String {
            val n = name.trim().lowercase()
            return if (p == Provider.duckdns) n.removeSuffix(".duckdns.org") + ".duckdns.org" else n.removeSuffix(".")
        }

        /**
         * Reads the name Pocket ID is on from its own settings, as root. (Not vpn-addon info: that makes a new sign-in link
         * while its admin has no passkey.)
         */
        const val pocketIDNameCommand = "sed -n 's/^name=/NAME=/p' /etc/vpn-sync/addons/pocketid/conf"

        /** The NAME= line of that. */
        fun pocketIDName(out: String): String? = out.split("\n").lastOrNull { it.startsWith("NAME=") && it.length > 5 }?.substring(5)?.trim()

        /** Said before dynamic DNS is turned off, or to another name, on a server with Pocket ID, which is on [name]. */
        fun pocketIDWarning(name: String): String =
            tr("Pocket ID is on %@. Its passkeys stop working when that name no longer leads to this server: everyone needs a new one.", name)

        /** Null: neither on nor off (older tools, or something else). */
        fun parse(out: String): Status? {
            for (line in out.split("\n").filter { it.isNotEmpty() }.reversed()) {
                val f = line.split("\t")
                if (f.first() != "DDNS") continue
                if (f.getOrNull(1) == "off") return Status(null)
                if (f.getOrNull(1) != "on" || f.size < 8) continue
                return Status(DynamicDNS(f[2], f[3], f[4], if (f[5] == "-" || f[5].isEmpty()) emptyList() else f[5].split(","),
                    if (f[7] == "-" || f[7].isEmpty()) null else f[7]))
            }
            return null
        }

        private val duckName = Regex("""[A-Za-z0-9-]+(\.duckdns\.org)?""")
        private val hostName = Regex("""[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+""")
        private val ipv4 = Regex("""([0-9]{1,3}\.){3}[0-9]{1,3}""")

        /** A name the provider can have: DuckDNS's own (with or without .duckdns.org); else a full host name, which isn't an IP address. */
        fun validName(name: String, p: Provider): Boolean {
            val n = name.trim()
            return when (p) {
                Provider.duckdns -> duckName.matches(n)
                Provider.cloudflare, Provider.own -> hostName.matches(n) && !ipv4.matches(n)
            }
        }

        /** The token as the server reads it from stdin: no spaces or breaks inside, one line. Null: none. */
        fun tokenInput(token: String): ByteArray? {
            val t = token.filter { !it.isWhitespace() }
            return if (t.isEmpty()) null else (t + "\n").encodeToByteArray()
        }

        /** What follows `vpn-ddns set`: "duckdns 'mytokyo'" (the name quoted for the server's shell; it's checked first). */
        fun setArguments(p: Provider, name: String): String = "${p.raw} " + shellQuoted(name.trim())
    }
}
