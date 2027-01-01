package local.vpnsync.link

import local.vpnsync.tv.WireGuardConf

/**
 * What a profile's text is, and whether it can be kept: WireGuard's and AmneziaWG's files, OpenVPN's ([OpenVpnConf]),
 * and the links of Reality, Hysteria2 and Shadowsocks ([ShareLink]).
 */
object ProfileCheck {
    /** The type [text] is, told from the text alone, or null when it is none that is known. */
    fun typeOf(text: String): LinkType? {
        // a link is one of its type only when it reads whole: what merely starts like one is nothing
        if (ShareLink.schemeOf(text) != null) return ShareLink.parse(text)?.type
        // (told apart before the sections are looked for; WireGuard's lines all have a "=", so it is never one of these)
        if (OpenVpnConf.looksLike(text)) return LinkType.OpenVPN
        val lines = AmneziaConf.parse(text) ?: return null
        if (lines.none { it.section == "interface" } || lines.none { it.section == "peer" }) return null
        return if (lines.any { it.section == "interface" && it.key in AmneziaConf.DISGUISE }) LinkType.AmneziaWG else LinkType.WireGuard
    }

    /** Why [p] can't be used, or null. */
    fun problem(p: TypedProfile): WireGuardConf.Problem? = when (p.type) {
        LinkType.WireGuard -> WireGuardConf.problem(p.text)
        LinkType.AmneziaWG -> amnezia(p.text)
        LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks -> link(p)
        LinkType.OpenVPN -> OpenVpnConf.problem(p.text)
    }

    /**
     * [problem] for a profile that came from someone else over the home network (a TV takes one). A WireGuard one then has,
     * like a disguised one, only the keys the server writes: WireGuard's library takes more than that, among them which
     * apps use the VPN. A link, and every server an OpenVPN profile names, must then lead out onto the internet, not to
     * this device or its own network. (One from this device's own server may: it can be a server at home.)
     */
    fun problemFromOutside(p: TypedProfile): WireGuardConf.Problem? = problem(p) ?: when (p.type) {
        LinkType.WireGuard -> if (AmneziaConf.parse(p.text)?.let(::strange) != false) WireGuardConf.Problem.NotAProfile else null
        LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks ->
            if (ShareLink.parse(p.text)?.let { ShareLink.isPublic(it.host) } != true) WireGuardConf.Problem.NotAProfile else null
        LinkType.OpenVPN ->
            if (OpenVpnConf.parse(p.text)?.remotes?.all { ShareLink.isPublic(it.host) } != true) WireGuardConf.Problem.NotAProfile else null
        LinkType.AmneziaWG -> null
    }

    /** "203.0.113.7:443", for the screen. */
    fun endpoint(p: TypedProfile): String? = when (p.type) {
        LinkType.WireGuard, LinkType.AmneziaWG -> WireGuardConf.endpoint(p.text)
        LinkType.Reality, LinkType.Hysteria2, LinkType.Shadowsocks -> ShareLink.parse(p.text)?.takeIf { it.type == p.type }?.endpoint
        // (the first server; the others are tried when it doesn't answer)
        LinkType.OpenVPN -> OpenVpnConf.parse(p.text)?.remotes?.first()?.endpoint
    }

    /** How long [p]'s server may take to answer at first before it counts as no answer. */
    fun patience(p: TypedProfile): Long = (if (p.type == LinkType.OpenVPN) OpenVpnConf.parse(p.text)?.patience else null) ?: LinkModel.PATIENCE_MS

    private fun link(p: TypedProfile): WireGuardConf.Problem? {
        val link = ShareLink.parse(p.text)?.takeIf { it.type == p.type } ?: return WireGuardConf.Problem.NotAProfile
        return if (link is ShareLink.Hysteria2 && link.pin == null) WireGuardConf.Problem.NoPin else null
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
