package local.vpnsync.link

import local.vpnsync.tv.WireGuardConf
import java.util.Base64

/**
 * A device's OpenVPN profile as VPN Sync's server writes it: Nyr's openvpn-install (the commit server/install.sh pins),
 * with the lines vpn-openvpn-fallback, vpn-ipv6 and vpn-endpoint-sync add. A list of what is allowed, not a reader of
 * OpenVPN's format in general: a profile can come from someone else (a TV takes them), and the library is given the
 * text almost as it is ([forLibrary]). OpenVPN's files can run programs and reads much this server never writes, so any other line, any other
 * spelling of a line, or one written twice refuses the whole profile. Quotes, backslashes and comments at a line's end
 * mean something to the library, so none of them is taken; nor are other comments than the server's two, as some are
 * read as settings.
 */
object OpenVpnConf {
    /** A "remote" line: a name or an address (IPv6 without brackets), its port, and "udp" or "tcp". */
    data class Remote(val host: String, val port: Int, val proto: String) {
        /** "203.0.113.7:1194", for the screen. */
        val endpoint: String get() = if (':' in host) "[$host]:$port" else "$host:$port"
    }

    /**
     * What a profile that passed says, apart from its keys: the servers in the order they are tried, and after how many
     * seconds without an answer the library goes on to the next.
     */
    data class Profile(val remotes: List<Remote>, val wait: Int = USUAL_WAIT) {
        /**
         * How long connecting may take before it counts as no answer, in milliseconds: the library itself never gives up.
         * Each server gets its turn, with the 2 seconds the library waits in between, and the last one the time to answer.
         */
        val patience: Long get() = maxOf(LinkModel.PATIENCE_MS, (remotes.size * (wait + BETWEEN) + ANSWERS) * 1000L)
    }

    /** Whether [text] is meant as an OpenVPN profile, right or not: [problem] says which. */
    fun looksLike(text: String): Boolean {
        val lines = text.removePrefix("\uFEFF").lineSequence().map { it.trim() }.toList()
        return "client" in lines && lines.none { it.equals("[Interface]", ignoreCase = true) } &&
            lines.any { it.startsWith("remote ") || it == "<ca>" }
    }

    /** Why [text] can't be used, or null. */
    fun problem(text: String): WireGuardConf.Problem? = (read(text) as? Read.Bad)?.problem

    /** What [text] says, or null when it has a [problem]. */
    fun parse(text: String): Profile? = (read(text) as? Read.Good)?.profile

    /**
     * [text], which passed, as the library is given it: with each server's name looked up ([lookUp]; the library would do
     * it anew through a tunnel that is dead), and without the comments, some of which it reads as settings. All else
     * stays as it is. null when a name leads nowhere.
     */
    fun forLibrary(text: String, lookUp: (String) -> String?): String? {
        val found = mutableMapOf<String, String>()
        var inside = false
        val out = mutableListOf<String>()
        for (line in text.split('\n')) {
            if (line.startsWith("</")) inside = false else if (line.startsWith("<")) inside = true
            if (!inside && line.startsWith("#")) continue
            if (inside || !line.startsWith("remote ")) { out += line; continue }
            val words = line.split(' ')
            val address = found[words[1]] ?: lookUp(words[1])?.also { found[words[1]] = it } ?: return null
            out += (listOf(words[0], address) + words.drop(2)).joinToString(" ")
        }
        return out.joinToString("\n")
    }

    private sealed class Read {
        class Good(val profile: Profile) : Read()
        class Bad(val problem: WireGuardConf.Problem) : Read()
    }

    private val REFUSED = Read.Bad(WireGuardConf.Problem.NotAProfile)

    private fun read(text: String): Read {
        // (plain ASCII with the server's line ends: no BOM, tab, carriage return or other control character)
        if (text.length > MAX || text.any { it != '\n' && it !in ' '..'~' }) return REFUSED
        val seen = mutableSetOf<String>()
        val remotes = mutableListOf<Triple<String, Int, String?>>()
        var proto = ""
        var waits = 0
        var wait = USUAL_WAIT
        var block: String? = null
        val body = mutableListOf<String>()
        for (line in text.split('\n')) {
            if (line.length > MAX_LINE) return REFUSED
            val open = block
            if (open != null) {
                when {
                    line == "</$open>" -> { if (!wellFormed(open, body)) return REFUSED; block = null }
                    // (the library ends a block at its own tag; nothing that looks like one is taken inside)
                    line.trimStart().startsWith("<") -> return REFUSED
                    else -> body += line
                }
                continue
            }
            if (line.isEmpty()) continue
            if (line in MARKS) { if (!seen.add(line)) return REFUSED; continue }
            val tag = BLOCKS.firstOrNull { line == "<$it>" }
            if (tag != null) {
                if (!seen.add(line)) return REFUSED
                block = tag
                body.clear()
                continue
            }
            val words = line.split(' ')
            val name = words[0]
            val args = words.drop(1)
            if (name in PROGRAMS) return Read.Bad(WireGuardConf.Problem.Programs)
            if (name != "remote" && name != "server-poll-timeout" && !seen.add(name)) return REFUSED
            val fine = when (name) {
                "client", "nobind", "persist-key", "persist-tun" -> args.isEmpty()
                "dev" -> args == listOf("tun")
                "proto" -> args.size == 1 && args[0] in PROTOS && run { proto = args[0]; true }
                "resolv-retry" -> args == listOf("infinite")
                "remote-cert-tls" -> args == listOf("server")
                "auth" -> args == listOf("SHA512")
                "ignore-unknown-option" -> args == listOf("block-outside-dns")
                "verb" -> args.size == 1 && number(args[0], 0..6) != null
                "server-poll-timeout" -> args.size == 1 && number(args[0], 1..120)?.let { wait = it } != null && ++waits < MAX_REMOTES
                "remote" -> remote(args)?.let { remotes.add(it); remotes.size <= MAX_REMOTES } == true
                else -> false
            }
            if (!fine) return REFUSED
        }
        // what's missing: a profile cut off, or not all of one
        if (block != null || remotes.isEmpty() || REQUIRED.any { it !in seen }) return Read.Bad(WireGuardConf.Problem.NotWhole)
        // (a wait belongs to a second or third server)
        if (waits >= remotes.size) return REFUSED
        return Read.Good(Profile(remotes.map { (host, port, own) -> Remote(host, port, own ?: proto.removeSuffix("-client")) }, wait))
    }

    /** "HOST PORT [udp|tcp]": the host an address or a name as the server takes one. */
    private fun remote(args: List<String>): Triple<String, Int, String?>? {
        if (args.size !in 2..3) return null
        val host = args[0]
        if (!ShareLink.isAddress(host) && !ShareLink.NAME.matches(host)) return null
        val port = number(args[1], 1..65535) ?: return null
        val own = args.getOrNull(2)
        if (own != null && own != "udp" && own != "tcp") return null
        return Triple(host, port, own)
    }

    private fun number(s: String, within: IntRange): Int? = if (NUMBER.matches(s)) s.toInt().takeIf { it in within } else null

    /** One PEM block, or OpenVPN's static key, and nothing after it. */
    private fun wellFormed(tag: String, body: List<String>): Boolean {
        val label = LABELS.getValue(tag)
        val begin = body.indexOf("-----BEGIN $label-----")
        if (begin < 0 || body.last() != "-----END $label-----" || body.size < begin + 3) return false
        // Easy-RSA writes the certificate out in words in front of it; the others have nothing there
        val before = body.subList(0, begin)
        if (before.isNotEmpty() && (tag != "cert" || before[0] != "Certificate:" || before.drop(1).any { !it.startsWith("    ") })) return false
        val inside = body.subList(begin + 1, body.size - 1)
        if (tag == "tls-crypt") return inside.size == 16 && inside.all { HEX_LINE.matches(it) }
        if (inside.any { !BASE64_LINE.matches(it) }) return false
        val all = inside.joinToString("")
        return all.length % 4 == 0 && try { Base64.getDecoder().decode(all).isNotEmpty() } catch (_: IllegalArgumentException) { false }
    }

    /** The library's own, where the profile doesn't say; with two such lines it takes the later one. */
    private const val USUAL_WAIT = 10
    private const val BETWEEN = 2
    private const val ANSWERS = 3

    /** A real one is some 8 KB. */
    private const val MAX = 64 * 1024
    /** The library takes no line over 512 bytes, its end included. */
    private const val MAX_LINE = 500
    /** The first port, vpn-openvpn-fallback's and vpn-ipv6's. */
    private const val MAX_REMOTES = 3
    private val PROTOS = setOf("udp", "tcp", "tcp-client")
    /** vpn-openvpn-fallback's and vpn-ipv6's comments in front of what they add. */
    private val MARKS = setOf("# vpn-sync: second port", "# vpn-sync: IPv6")
    private val LABELS = mapOf("ca" to "CERTIFICATE", "cert" to "CERTIFICATE", "key" to "PRIVATE KEY", "tls-crypt" to "OpenVPN Static key V1")
    private val BLOCKS = LABELS.keys
    private val REQUIRED = listOf("client", "dev", "proto", "remote-cert-tls", "auth") + BLOCKS.map { "<$it>" }
    /** Refused like every other line the server doesn't write; only the sentence differs. */
    private val PROGRAMS = setOf("script-security", "up", "down", "route-up", "route-pre-down", "ipchange", "plugin",
        "tls-verify", "auth-user-pass-verify", "client-connect", "client-disconnect", "learn-address")
    private val NUMBER = Regex("0|[1-9][0-9]{0,4}")
    private val BASE64_LINE = Regex("[A-Za-z0-9+/=]{1,76}")
    private val HEX_LINE = Regex("[0-9a-f]{32}")
}
