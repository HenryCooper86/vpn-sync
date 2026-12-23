package local.vpnsync.model

import local.vpnsync.tr

// The privacy switches of a server (vpn-privacy; shared/ServerPrivacy.swift): one tab-separated line per switch,
// "PRIVACY <apart|dns|logs|internals> <on|off> <choice|-> <problem|->".

data class ServerPrivacy(val switches: Map<Key, Switch> = emptyMap()) {
    enum class Key {
        apart, dns, logs, internals;

        val title: String get() = when (this) {
            apart -> tr("Keep devices apart")
            dns -> tr("Encrypted DNS")
            logs -> tr("Keep fewer logs")
            internals -> tr("Hide the server's internals")
        }

        /** What it does when it's on, in a sentence. */
        fun about(server: String): String = when (this) {
            apart -> tr("A guest's phone can't reach your other devices.")
            dns -> tr("The names of the sites you visit leave %@ encrypted.", server)
            logs -> tr("Connection logs on the server are deleted sooner.")
            internals -> tr("Devices can't ask the cloud provider for details about %@.", server)
        }
    }

    /** [choice]: same or all (who is let through), a DNS provider or adguard, how many days. */
    data class Switch(val on: Boolean = false, val choice: String? = null, val problem: String? = null)

    operator fun get(k: Key): Switch = switches[k] ?: Switch()

    fun with(k: Key, s: Switch): ServerPrivacy = ServerPrivacy(switches + (k to s))

    val onCount: Int get() = Key.entries.count { this[it].on }
    val allOn: Boolean get() = onCount == Key.entries.size
    /** Each of them is on and works. */
    val allGood: Boolean get() = allOn && Key.entries.none { this[it].problem != null }
    /** One person's devices still reach each other. */
    val samePerson: Boolean get() = this[Key.apart].choice != "all"
    /** AdGuard Home looks names up there: what it asks is set in its own panel. */
    val adGuard: Boolean get() = this[Key.dns].choice == "adguard"
    val provider: String get() = this[Key.dns].choice?.takeIf { c -> providers.any { it.first == c } } ?: "quad9"
    val days: Int get() = this[Key.logs].choice?.toIntOrNull() ?: 1

    val headline: String get() = when {
        allOn -> tr("Everything is on")
        onCount == 0 -> tr("Nothing is on yet")
        else -> tr("%lld of %lld on", onCount, Key.entries.size)
    }

    /** What is missing, the weightiest first; or that nothing is. */
    fun summary(server: String): String {
        Key.entries.firstOrNull { this[it].on && this[it].problem != null }?.let { return problem(it) ?: "" }
        return when (Key.entries.firstOrNull { !this[it].on }) {
            Key.apart -> tr("Any device can reach the others.")
            Key.dns -> tr("Site names leave %@ in the clear.", server)
            Key.logs -> tr("Logs stay until the server needs the space.")
            Key.internals -> tr("Devices can ask the cloud provider about %@.", server)
            null -> tr("Devices are kept apart, site names are encrypted, and logs don't stay long.")
        }
    }

    /** A switch's problem in the app's language (one it doesn't know: as the server put it). */
    fun problem(k: Key): String? {
        val p = this[k].problem ?: return null
        if (p.endsWith(" doesn't answer")) return tr("%@ doesn't answer right now, so sites may not open.", p.removeSuffix(" doesn't answer"))
        if (p == "AdGuard Home has stopped") return tr("AdGuard Home has stopped, so sites may not open.")
        if (p.startsWith("AdGuard Home doesn't take the names")) return tr("AdGuard Home doesn't answer Reality and the add-ons here, so their site names leave in the clear.")
        if (p == "AdGuard Home isn't running") return tr("AdGuard Home isn't running, so site names leave in the clear.")
        if (p == "the resolver isn't running") return tr("The server's DNS resolver isn't running, so sites may not open.")
        if (p.startsWith("its rules aren't in the firewall")) return tr("Its firewall rules are missing; the server puts them back within a minute.")
        if (p.startsWith("OpenVPN has client-to-client on")) return tr("OpenVPN's own client-to-client setting is on, so devices on OpenVPN still reach each other.")
        return p
    }

    companion object {
        val providers: List<Pair<String, String>>
            get() = listOf("quad9" to "Quad9", "cloudflare" to "Cloudflare", "mullvad" to "Mullvad", "alidns" to tr("AliDNS (China)"))
        val dayChoices = listOf(1, 3, 7, 14, 30)

        fun providerName(id: String): String = providers.firstOrNull { it.first == id }?.second ?: id

        fun after(days: Int): String = if (days == 1) tr("After 1 day") else tr("After %lld days", days)

        /** Why a change was refused, in the app's language; null: something else. */
        fun refusal(out: String): String? {
            val m = Regex("""(\w+) doesn't answer this server over TLS""").find(out) ?: return null
            return tr("%@ doesn't answer this server, so nothing was changed. Try another provider.", m.groupValues[1])
        }

        /** The words after "vpn-privacy" that turn a switch on or off; [choice]: a DNS provider or a number of days. */
        fun command(k: Key, on: Boolean, choice: String? = null, samePerson: Boolean? = null): List<String> = when (k) {
            Key.apart -> listOf("apart", if (on) "on" else "off") + (samePerson?.let { listOf("--same-person", if (it) "on" else "off") } ?: emptyList())
            Key.dns -> listOf("dns", if (on) choice ?: "quad9" else "off")
            Key.logs -> listOf("logs", if (on) choice ?: "1" else "off")
            Key.internals -> listOf("internals", if (on) "on" else "off")
        }

        /** null: none of the lines. */
        fun parse(out: String): ServerPrivacy? {
            fun field(s: String): String? = s.takeIf { it != "-" && it.isNotEmpty() }
            val found = mutableMapOf<Key, Switch>()
            for (line in out.split("\n")) {
                val f = line.split("\t")
                if (f.size < 5 || f[0] != "PRIVACY" || (f[2] != "on" && f[2] != "off")) continue
                val k = Key.entries.firstOrNull { it.name == f[1] } ?: continue
                found[k] = Switch(f[2] == "on", field(f[3]), field(f[4]))
            }
            return if (found.isEmpty()) null else ServerPrivacy(found)
        }
    }
}
