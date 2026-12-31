package local.vpnsync.link

/** A profile as WireGuard's Android library takes it, with what a person chose about the tunnel in it. */
object LinkProfile {
    /** Which apps use the VPN, as Android is to be told: only those, or all but those. One of the two is empty; both: all. */
    data class Apps(val only: List<String>, val except: List<String>) {
        /** Whether every app that [other] has use the VPN does so here too. */
        fun covers(other: Apps): Boolean = when {
            only.isNotEmpty() -> other.only.isNotEmpty() && only.containsAll(other.only)
            other.only.isNotEmpty() -> except.none { it in other.only }
            else -> other.except.containsAll(except)
        }
    }

    /**
     * The apps of [options], for whichever core; null without a choice. An app that isn't there any more ([installed]) is left
     * out: Android refuses the whole tunnel for it. When none of the chosen ones is left, every app uses the VPN. VPN Sync
     * itself ([own]) always uses the VPN: it reaches the servers and checks the protection through it.
     */
    fun chosenApps(options: LinkOptions, own: String? = null, installed: (String) -> Boolean): Apps? {
        // (Android takes one or the other)
        val only = options.only.isNotEmpty()
        val chosen = if (only) options.only else options.except
        if (chosen.isEmpty()) return null
        var apps = chosen.filter { it != own && NAME.matches(it) && installed(it) }
        if (apps.isNotEmpty() && only && own != null) apps = apps + own
        apps = apps.sorted()
        return if (only) Apps(apps, emptyList()) else Apps(emptyList(), apps)
    }

    /** [conf] with [chosenApps] in place of its own; without a choice it's [conf] as it is. */
    fun withApps(conf: String, options: LinkOptions, own: String? = null, installed: (String) -> Boolean): String {
        val chosen = chosenApps(options, own, installed) ?: return conf
        val key = if (chosen.only.isNotEmpty()) INCLUDED else EXCLUDED
        val apps = chosen.only + chosen.except
        val out = mutableListOf<String>()
        for (l in conf.lines()) {
            val name = l.substringBefore('#').substringBefore('=').trim()
            if (name.equals(INCLUDED, ignoreCase = true) || name.equals(EXCLUDED, ignoreCase = true)) continue
            out += l
            if (name.equals("[Interface]", ignoreCase = true) && apps.isNotEmpty()) out += "$key = ${apps.joinToString(", ")}"
        }
        return out.joinToString("\n")
    }

    private const val INCLUDED = "IncludedApplications"
    private const val EXCLUDED = "ExcludedApplications"
    /** Android's package names. */
    private val NAME = Regex("[A-Za-z0-9_.]+")
}
