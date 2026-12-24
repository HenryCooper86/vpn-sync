// Which sites use the VPN on one device (vpn-sub sites on the server): the choice, and where a site then goes. The same
// as shared/ServerSites.swift.
package local.vpnsync.model

import java.net.IDN
import local.vpnsync.tr

data class ServerSites(
    val mode: Mode = Mode.but,
    val groups: Set<Group> = emptySet(),
    /** The device's own sites, in the order they were added. */
    val own: List<String> = emptyList(),
    /** It chose for itself; otherwise this is what goes for every device of the server. */
    val chosen: Boolean = false,
    /** The sites of each group, as the server has them. */
    val known: Map<Group, List<String>> = emptyMap(),
) {
    enum class Mode {
        everything, but, only;

        val title: String get() = when (this) {
            everything -> tr("Everything")
            but -> tr("All but some")
            only -> tr("Only some")
        }
        val about: String get() = when (this) {
            everything -> tr("All sites use the VPN")
            but -> tr("Chosen sites go direct")
            only -> tr("The rest goes direct")
        }
    }

    enum class Group {
        cn, streaming, ai, social;

        val title: String get() = when (this) {
            cn -> tr("Sites in China")
            streaming -> tr("Streaming")
            ai -> tr("AI apps")
            social -> tr("Social")
        }
    }

    val pickTitle: String get() = if (mode == Mode.only) tr("Only these use the VPN") else tr("These go direct")

    /** All but nothing, or only nothing, isn't a choice. */
    val complete: Boolean get() = mode == Mode.everything || groups.isNotEmpty() || own.isNotEmpty()

    val words: List<String> get() = wordsWith("")
    /** The same for the server's own tool (every word is letters, digits, dots and dashes by now). */
    val toolWords: List<String> get() = wordsWith("@")

    private fun wordsWith(mark: String): List<String> =
        if (mode == Mode.everything) listOf(mode.name)
        else listOf(mode.name) + Group.entries.filter { it in groups }.map { mark + it.name } + own

    fun same(other: ServerSites): Boolean = mode == other.mode && (mode == Mode.everything || groups == other.groups && own == other.own)

    /** Whether a site goes through the VPN, by the same rule as the profile; null for what isn't a site. */
    fun throughVPN(typed: String): Boolean? {
        val q = site(typed) ?: return null
        if (mode == Mode.everything) return true
        fun under(d: String) = q == d || q.endsWith(".$d")
        val hit = own.any(::under) || groups.any { g -> known[g].orEmpty().any(::under) }
        return if (mode == Mode.only) hit else !hit
    }

    companion object {
        /** Sites of one's own; the server takes 300 in all. */
        const val most = 200

        private val shape = Regex("""([a-z0-9]([a-z0-9\-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9\-]{0,61}[a-z0-9]""")

        /** What was typed or copied from a browser, as the site it is: example.com. Null when it's none. */
        fun site(typed: String): String? {
            var s = typed.trim().lowercase()
            if ("://" in s) s = s.substringAfter("://")
            s = s.takeWhile { it !in "/?#:" }.removePrefix("www.").trimEnd('.')
            // (a name in another script, as the internet has it)
            if (s.any { it.code > 127 }) s = try { IDN.toASCII(s).lowercase() } catch (_: IllegalArgumentException) { return null }
            return s.takeIf { it.length <= 120 && shape.matches(it) }
        }

        /** vpn-sub sites: SITES <mode> <device|server>, SITE <@group|site>, SITEGROUP <group> <sites...> */
        fun parse(out: String): ServerSites? {
            var mode: Mode? = null
            var chosen = false
            val groups = mutableSetOf<Group>()
            val own = mutableListOf<String>()
            val known = mutableMapOf<Group, List<String>>()
            fun group(name: String) = Group.entries.firstOrNull { it.name == name }
            for (line in out.lines()) {
                val f = line.split("\t")
                when {
                    f[0] == "SITES" && f.size >= 3 -> {
                        mode = Mode.entries.firstOrNull { it.name == f[1] } ?: return null
                        chosen = f[2] == "device"
                    }
                    f[0] == "SITE" && f.size >= 2 ->
                        if (f[1].startsWith("@")) group(f[1].drop(1))?.let { groups += it }
                        else site(f[1])?.let { own += it }
                    f[0] == "SITEGROUP" && f.size >= 3 -> group(f[1])?.let { g -> known[g] = f[2].split(" ").filter { it.isNotEmpty() } }
                }
            }
            return mode?.let { ServerSites(it, groups, own, chosen, known) }
        }

        fun off(out: String): Boolean = "subscriptions are off" in out
    }
}
