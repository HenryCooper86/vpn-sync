package local.vpnsync.tv

import java.net.Inet4Address
import java.net.InetAddress
import java.net.URI
import java.security.SecureRandom

/** The code on the TV's screen, with which a sender seals what it sends (docs/tv-app.md). */
object TvCode {
    /** Crockford's base 32: without I, L, O and U, which are taken for others. */
    private const val LETTERS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
    const val LENGTH = 12
    private val random = SecureRandom()

    fun make(): String = String(CharArray(LENGTH) { LETTERS[random.nextInt(LETTERS.length)] })

    /** As it's shown: "7K2M-9QXA-4TBE". */
    fun shown(code: String): String = code.chunked(4).joinToString("-")

    /** What was typed as a code, or null: small letters, spaces and dashes don't matter, nor O for 0 and I or L for 1. */
    fun read(typed: String): String? {
        val c = typed.uppercase().filterNot { it == '-' || it.isWhitespace() }.map { when (it) { 'O' -> '0'; 'I', 'L' -> '1'; else -> it } }.joinToString("")
        return c.takeIf { it.length == LENGTH && it.all { l -> l in LETTERS } }
    }
}

/** Where the TV listens, and its code: what its QR code says. */
data class TvAddress(val host: String, val port: Int, val code: String) {
    val at: String get() = "$host:$port"
    val link: String get() = "vpnsync://tv?at=$at&code=$code"

    companion object {
        /** The port the TV takes when it's free. */
        const val PORT = 47800

        fun parse(link: String): TvAddress? {
            val u = try { URI(link.trim()) } catch (_: Exception) { return null }
            if (u.scheme?.lowercase() != "vpnsync" || u.host != "tv") return null
            val q = (u.rawQuery ?: return null).split("&").associate { it.substringBefore('=') to it.substringAfter('=', "") }
            return of(q["at"] ?: return null, q["code"] ?: return null)
        }

        /** [at] ("192.168.1.20" or "192.168.1.20:47800") and [code] as typed. Only an address of a home network is taken. */
        fun of(at: String, code: String): TvAddress? {
            val m = Regex("""^(\d{1,3}(?:\.\d{1,3}){3})(?::(\d{1,5}))?$""").matchEntire(at.trim()) ?: return null
            if (m.groupValues[1].split(".").any { it.toInt() > 255 }) return null
            val ip = InetAddress.getByAddress(m.groupValues[1].split(".").map { it.toInt().toByte() }.toByteArray())
            if (!isHome(ip)) return null
            val port = m.groupValues[2].ifEmpty { "$PORT" }.toInt()
            return TvAddress(m.groupValues[1], port.takeIf { it in 1..65535 } ?: return null, TvCode.read(code) ?: return null)
        }

        /** An IPv4 address of a network at home: private, or what a device gives itself. */
        fun isHome(a: InetAddress): Boolean = a is Inet4Address && (a.isSiteLocalAddress || a.isLinkLocalAddress)
    }
}
