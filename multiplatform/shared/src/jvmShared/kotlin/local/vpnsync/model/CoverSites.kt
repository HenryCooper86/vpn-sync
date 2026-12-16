package local.vpnsync.model

import local.vpnsync.tr

// What `vpn-reality sites` says: the site Reality is set to look like, and how each candidate did from the server.
//   CURRENT <host>
//   SITE <host> ok <ms> -
//   SITE <host> no <ms|-> <why>        why: tls13 | h2 | cert | x25519 | noanswer, or apple (one of Apple's: it would work, and servers that look
//                                  like them very easily get blocked)
// (Tab separated, the good ones first. Same words as ios/VPNSyncPhone/Model/CoverSites.swift.)

data class CoverSite(val host: String, val good: Boolean, val ms: Int?, val why: String) {
    /** Why a site isn't good, in words. */
    val reason: String get() = when (why) {
        "tls13" -> tr("No TLS 1.3")
        "h2" -> tr("No HTTP/2")
        "cert" -> tr("Certificate not valid")
        "x25519" -> tr("No X25519 key exchange")
        "noanswer", "-", "" -> tr("No answer")
        "apple" -> tr("Apple's sites get a server blocked")
        else -> why
    }
}

data class CoverSites(val current: String?, val sites: List<CoverSite>) {
    companion object {
        /** Null: nothing in it that is a site (an older tool's usage, or an error), so it can't be shown as an answer. */
        fun parse(text: String): CoverSites? {
            var current: String? = null
            val sites = mutableListOf<CoverSite>()
            for (line in text.split("\n")) {
                val f = line.trimEnd('\r').split("\t")
                when {
                    f[0] == "CURRENT" && f.size >= 2 && f[1].isNotEmpty() -> current = f[1]
                    f[0] == "SITE" && f.size >= 3 && f[1].isNotEmpty() ->
                        sites.add(CoverSite(f[1], f[2] == "ok", f.getOrNull(3)?.toIntOrNull(), f.getOrNull(4) ?: ""))
                }
            }
            if (current == null && sites.isEmpty()) return null
            return CoverSites(current, sites)
        }
    }
}
