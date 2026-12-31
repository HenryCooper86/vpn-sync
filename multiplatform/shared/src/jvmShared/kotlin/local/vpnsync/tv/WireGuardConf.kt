package local.vpnsync.tv

import local.vpnsync.model.ServerDisguise

/** What the TV looks at in a WireGuard profile before it's kept. The tunnel's library reads it whole when it connects. */
object WireGuardConf {
    /** ([NoPin] is a Hysteria2 link's, [local.vpnsync.link.ProfileCheck]: a TV answers with these names, whatever the type.) */
    enum class Problem { NotAProfile, Disguised, NotWhole, Programs, NoPin }

    /** Why [conf] can't be used on the TV, or null. */
    fun problem(conf: String): Problem? {
        val s = sections(conf) ?: return Problem.NotAProfile
        val i = s.filter { it.first == "interface" }.map { it.second }
        val p = s.filter { it.first == "peer" }.map { it.second }
        if (i.size != 1 || p.isEmpty()) return Problem.NotAProfile
        if (i[0].keys.any { it in DISGUISE } || ServerDisguise.isStronger(conf)) return Problem.Disguised
        // (a profile's own programs: the library doesn't run them, and one that has them isn't ours)
        if (i[0].keys.any { it in PROGRAMS }) return Problem.Programs
        if (!key(i[0]["privatekey"]) || i[0]["address"].isNullOrEmpty()) return Problem.NotWhole
        if (p.any { !key(it["publickey"]) || it["allowedips"].isNullOrEmpty() } || p.none { !it["endpoint"].isNullOrEmpty() }) return Problem.NotWhole
        return null
    }

    /** "203.0.113.7:443", for the screen. */
    fun endpoint(conf: String): String? = sections(conf)?.firstNotNullOfOrNull { it.second["endpoint"] }

    private val PROGRAMS = setOf("preup", "postup", "predown", "postdown")
    private val DISGUISE = setOf("jc", "jmin", "jmax", "s1", "s2", "s3", "s4", "h1", "h2", "h3", "h4", "i1", "i2", "i3", "i4", "i5")

    /** 32 bytes in base 64. */
    private fun key(s: String?): Boolean = s != null && Regex("""[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=""").matches(s)

    private fun sections(conf: String): List<Pair<String, Map<String, String>>>? {
        val out = mutableListOf<Pair<String, MutableMap<String, String>>>()
        for (raw in conf.lineSequence()) {
            val l = raw.substringBefore('#').trim()
            if (l.isEmpty()) continue
            if (l.startsWith("[") && l.endsWith("]")) { out.add(l.drop(1).dropLast(1).trim().lowercase() to mutableMapOf()); continue }
            if ('=' !in l) return null
            (out.lastOrNull() ?: return null).second[l.substringBefore('=').trim().lowercase()] = l.substringAfter('=').trim()
        }
        return out
    }
}
