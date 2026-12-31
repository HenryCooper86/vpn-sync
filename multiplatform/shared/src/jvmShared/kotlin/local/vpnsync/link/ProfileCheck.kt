package local.vpnsync.link

import local.vpnsync.tv.WireGuardConf

/**
 * What a profile's text is, and whether it can be kept. Only WireGuard and AmneziaWG are known yet: Reality, Hysteria2
 * and Shadowsocks links (Stage 2) and OpenVPN's files (Stage 3) each add their case to the three functions here.
 */
object ProfileCheck {
    /** The type [text] is, told from the text alone, or null when it is none that is known. */
    fun typeOf(text: String): LinkType? {
        val lines = AmneziaConf.parse(text) ?: return null
        // (Stage 2's links and Stage 3's files are told apart here, before the sections are looked for)
        if (lines.none { it.section == "interface" } || lines.none { it.section == "peer" }) return null
        return if (lines.any { it.section == "interface" && it.key in AmneziaConf.DISGUISE }) LinkType.AmneziaWG else LinkType.WireGuard
    }

    /** Why [p] can't be used, or null. */
    fun problem(p: TypedProfile): WireGuardConf.Problem? = when (p.type) {
        LinkType.WireGuard -> WireGuardConf.problem(p.text)
        LinkType.AmneziaWG -> amnezia(p.text)
        // (Stage 2 and Stage 3; until then nothing of these is kept)
        LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks, LinkType.OpenVPN -> WireGuardConf.Problem.NotAProfile
    }

    /**
     * [problem] for a profile that came from someone else over the home network (a TV takes one). A WireGuard one then has,
     * like a disguised one, only the keys the server writes: WireGuard's library takes more than that, among them which
     * apps use the VPN.
     */
    fun problemFromOutside(p: TypedProfile): WireGuardConf.Problem? = problem(p)
        ?: if (p.type == LinkType.WireGuard && AmneziaConf.parse(p.text)?.let(::strange) != false) WireGuardConf.Problem.NotAProfile else null

    /** "203.0.113.7:443", for the screen. */
    fun endpoint(p: TypedProfile): String? = when (p.type) {
        LinkType.WireGuard, LinkType.AmneziaWG -> WireGuardConf.endpoint(p.text)
        // (Stage 2 and Stage 3)
        LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks, LinkType.OpenVPN -> null
    }

    /** Only the keys the server writes; the rest of the look is WireGuard's own, on what is left without the disguise. */
    private fun amnezia(text: String): WireGuardConf.Problem? {
        val lines = AmneziaConf.parse(text) ?: return WireGuardConf.Problem.NotAProfile
        if (lines.any { it.key in PROGRAMS }) return WireGuardConf.Problem.Programs
        if (strange(lines)) return WireGuardConf.Problem.NotAProfile
        val split = AmneziaConf.split(text) ?: return WireGuardConf.Problem.NotAProfile
        return WireGuardConf.problem(split.plain)
    }

    /** Whether there's a section or a key in [lines] that the server doesn't write. */
    private fun strange(lines: List<AmneziaConf.Line>): Boolean = lines.any { l ->
        if (l.key == null) l.value.isNotEmpty() && l.section !in ALLOWED else l.key !in ALLOWED[l.section].orEmpty()
    }

    private val PROGRAMS = setOf("preup", "postup", "predown", "postdown")
    private val ALLOWED = mapOf(
        "interface" to setOf("privatekey", "address", "dns", "mtu", "jc", "jmin", "jmax", "s1", "s2", "s3", "s4",
            "h1", "h2", "h3", "h4", "headerprotectionkey", "randomtrailers"),
        "peer" to setOf("publickey", "presharedkey", "allowedips", "endpoint", "persistentkeepalive"),
    )
}
