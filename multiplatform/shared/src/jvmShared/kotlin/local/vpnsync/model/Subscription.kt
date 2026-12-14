package local.vpnsync.model

import java.io.ByteArrayOutputStream
import java.time.Instant
import local.vpnsync.tr

// Subscriptions (vpn-sub on the server): one https address per device with its Reality, Hysteria2,
// Shadowsocks and TUIC servers, which a VPN app reads again by itself.

data class Subscription(
    val on: Boolean = false,
    /** null: it has no certificate */
    val certificateEnds: Instant? = null,
) {
    /** Apps refuse the address without a good certificate. The server renews it days ahead. */
    fun certificateProblem(now: Instant = Instant.now()): String? {
        if (!on) return null
        val end = certificateEnds
        if (end == null || !(end > now)) {
            return tr("The certificate has ended, so apps can't update from the address. The server tries again every 6 hours; TCP 80 has to be open.")
        }
        return if (end.secondsSince(now) < 86400) tr("The certificate ends within a day and hasn't been renewed. TCP 80 has to be open.") else null
    }

    companion object {
        private val shape = Regex("""https://([0-9.]+|[a-z0-9-]+(\.[a-z0-9-]+)+):[0-9]+/s/[A-Za-z0-9_-]{43}""")

        /** "SUB on <port> <ip> <certificate end epoch>" or "SUB off", among other lines. */
        fun parse(out: String): Subscription? {
            for (line in out.split("\n").filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                if (f.firstOrNull() != "SUB") continue
                if (f.getOrNull(1) != "on") return if (f.getOrNull(1) == "off") Subscription() else null
                val end = swiftDouble(f.getOrNull(4) ?: "") ?: 0.0
                return Subscription(true, if (end > 0) instantOf(end) else null)
            }
            return null
        }

        /**
         * A device's address in the output of "vpn-sub link" or "rotate". It's a secret: whoever has it
         * can use the VPN as that device.
         */
        fun address(out: String): String? =
            out.split(Regex("[\n\r\u000B\u000C\u0085\u2028\u2029]")).filter { it.isNotEmpty() }
                .map { it.trimBlanks() }
                .lastOrNull { shape.matches(it) }      // (a name: dynamic DNS)

        private val pageShape = Regex("""https://([0-9.]+|[a-z0-9-]+(\.[a-z0-9-]+)+):[0-9]+/u/[A-Za-z0-9_-]+""")

        /**
         * The device's own page in the output of "vpn-sub page": what it used and has left, for whoever uses it. Its secret
         * opens the page, not the VPN.
         */
        fun page(out: String): String? =
            out.split(Regex("[\n\r\u000B\u000C\u0085\u2028\u2029]")).filter { it.isNotEmpty() }
                .map { it.trimBlanks() }
                .lastOrNull { pageShape.matches(it) }

        /** vpn-sub link's exit code for a device with no link to put in it. */
        const val noLinks = 66
        fun noLinksText(device: String, server: String): String =
            tr("%@ has no Reality, Hysteria2, Shadowsocks or TUIC link on %@, so there's nothing to put in its address. Install one of them on %@ first.", device, server, server)

        val about: String get() = sentences(
            tr("One address with the device's Reality, Hysteria2, Shadowsocks and TUIC servers. Add it as a subscription in Shadowrocket, Stash, Hiddify, Streisand or V2Box: the app picks up new and changed servers by itself. The address has this server's IP in it, so a new IP means a new address."),
            tr("With dynamic DNS on, it has the name instead, and stays the same when the IP changes."))
        val secret: String get() = tr("Anyone with this address can use the VPN as this device. Send it only to whoever uses the device.")
    }
}

/**
 * What the owner tells everyone: a message at the top of each device's page and setup page, and where to ask them
 * (vpn-sub notice: NOTICE <set at> <until, 0: no end> <text, \n for a new line> and CONTACT <address>).
 */
data class PageNotice(val text: String = "", val until: Instant? = null, val contact: String = "") {
    companion object {
        const val longest = 500

        fun parse(out: String): PageNotice {
            var r = PageNotice()
            for (line in out.split(Regex("[\n\r\u000B\u000C\u0085\u2028\u2029]")).filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                if (f[0] == "NOTICE" && f.size >= 4) {
                    val until = swiftDouble(f[2])?.takeIf { it > 0 }?.let { instantOf(it) }
                    val s = StringBuilder()
                    var slash = false
                    for (c in f[3]) {
                        if (slash) { s.append(if (c == 'n') '\n' else c); slash = false }
                        else if (c == '\\') slash = true
                        else s.append(c)
                    }
                    r = r.copy(text = s.toString(), until = until)
                } else if (f[0] == "CONTACT" && f.size >= 2) r = r.copy(contact = f[1])
            }
            return r
        }

        /** A contact as typed: https:// may be left out. null: neither a web nor a mail address. (The server looks closer.) */
        fun contact(typed: String): String? {
            val s = typed.trimSpaces()
            fun fits(p: Regex) = s.toByteArray().size <= 200 && p.matches(s)
            if (fits(web)) return s
            if (fits(mail)) return s
            if (fits(bare)) return "https://$s"
            return null
        }

        private val web = Regex("""https://[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(:[0-9]{1,5})?(/[!-~]*)?""")
        private val mail = Regex("""[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+""")
        private val bare = Regex("""[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(/[!-~]*)?""")

        val about: String get() = tr("Shown on every device's own page and on setup pages: “Moving to a new address on Sunday.” Whoever opens the page sees it.")
    }
}

/** Helpers for one-tap temporary guest passes (auto-named device + last day + optional data cap + setup link). */
object GuestPass {
    /** Picks the first unused `guest-1`, `guest-2`, … (case-insensitive, valid 1–15 char device name). */
    fun nextName(existing: List<String>, prefix: String = "guest"): String {
        val taken = existing.map { it.lowercase() }.toSet()
        val base = prefix.graphemes().take(11).joinToString("")
        for (i in 1..999) {
            val candidate = "$base-$i"
            if (candidate.lowercase() !in taken) return candidate
        }
        return "$base-${(100..999).random()}"
    }

    /** Inclusive last day `days` ahead of `now` (0 = today only, 7 = 7 days from today). */
    fun lastDay(days: Int, from: Instant = Instant.now()): String {
        val target = from.local().plusDays(maxOf(days, 0).toLong()).toInstant()
        return ServerDay.string(target)
    }

    /**
     * Combines per-server share URIs (`vless://`, `hysteria2://`, `ss://`, `tuic://`) into one
     * unified multi-server list, prefixing each link's `#fragment` with its server name.
     */
    fun combineLinks(perServer: List<Pair<String, List<String>>>): List<String> {
        val out = mutableListOf<String>()
        val seen = mutableSetOf<String>()
        for ((server, links) in perServer) {
            for (raw in links) {
                val trimmed = raw.trimSpaces()
                if (trimmed.isEmpty() || !trimmed.contains("://")) continue
                val idx = trimmed.indexOf('#')
                val base: String
                val frag: String
                if (idx >= 0) {
                    val rawFrag = trimmed.substring(idx + 1)
                    base = trimmed.substring(0, idx)
                    frag = percentDecode(rawFrag) ?: rawFrag
                } else { base = trimmed; frag = "" }
                val tag = if (frag.isEmpty()) server else (if (frag.startsWith(server)) frag else "$server · $frag")
                val line = "$base#${percentEncodeFragment(tag)}"
                if (seen.add(base)) out.add(line)
            }
        }
        return out
    }

    /** String.removingPercentEncoding: null when a % isn't followed by two hex digits or the bytes aren't UTF-8. */
    private fun percentDecode(s: String): String? {
        val bytes = ByteArrayOutputStream()
        var i = 0
        while (i < s.length) {
            if (s[i] == '%') {
                if (i + 3 > s.length) return null
                val hex = s.substring(i + 1, i + 3)
                if (!hex.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) return null
                val h = hex.toInt(16)
                bytes.write(h); i += 3
            } else {
                bytes.write(s[i].toString().toByteArray(Charsets.UTF_8)); i += 1
            }
        }
        val decoder = Charsets.UTF_8.newDecoder()
        return try { decoder.decode(java.nio.ByteBuffer.wrap(bytes.toByteArray())).toString() } catch (e: Exception) { null }
    }

    /** addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) */
    private fun percentEncodeFragment(s: String): String {
        val allowed = "-._~!\$&'()*+,;=:@/?"
        val b = StringBuilder()
        for (c in s.codePoints().toArray()) {
            if (c < 128 && (Character.isLetterOrDigit(c) || allowed.indexOf(c.toChar()) >= 0)) b.append(c.toChar())
            else for (x in String(Character.toChars(c)).toByteArray(Charsets.UTF_8)) b.append("%%%02X".format(x.toInt() and 0xFF))
        }
        return b.toString()
    }
}
