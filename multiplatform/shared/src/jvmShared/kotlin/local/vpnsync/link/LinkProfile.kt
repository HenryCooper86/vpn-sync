package local.vpnsync.link

/** A profile as WireGuard's Android library takes it, with what a person chose about the tunnel in it. */
object LinkProfile {
    /**
     * [conf] with the apps of [options]. An app that isn't there any more ([installed]) is left out: Android refuses the whole
     * tunnel for it. When none of the chosen ones is left, every app uses the VPN. Without a choice it's [conf] as it is.
     */
    fun withApps(conf: String, options: LinkOptions, installed: (String) -> Boolean): String {
        // (the library takes one or the other)
        val (key, chosen) = if (options.only.isNotEmpty()) INCLUDED to options.only else EXCLUDED to options.except
        if (chosen.isEmpty()) return conf
        val apps = chosen.filter { NAME.matches(it) && installed(it) }.sorted()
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
