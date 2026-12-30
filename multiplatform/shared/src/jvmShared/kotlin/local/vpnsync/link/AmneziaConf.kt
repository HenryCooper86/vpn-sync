package local.vpnsync.link

import java.util.Base64

/**
 * An AmneziaWG profile taken apart: WireGuard's parser refuses the disguise's lines, and the core takes them as settings
 * of its own (the names of the configuration protocol). Only what VPN Sync's server writes is taken (server/addons/
 * amneziawg.sh, its standard and stronger disguise, and version 2's before them), and within bounds: a profile can come
 * from someone else, and the core would make the junk packets or padding it is told to.
 */
object AmneziaConf {
    /** [plain] is the profile without the disguise's lines; [uapi] is those as "key=value", in the profile's order. */
    class Split(val plain: String, val uapi: List<String>) {
        /** Nothing of either: they hold keys. */
        override fun toString(): String = "Split"
    }

    /** [conf] taken apart, or null when it isn't a profile or its disguise is one the core can't or shouldn't be given. */
    fun split(conf: String): Split? {
        val lines = parse(conf) ?: return null
        val plain = mutableListOf<String>()
        val uapi = mutableListOf<String>()
        val numbers = mutableMapOf<String, Long>()
        // (a header nobody set is WireGuard's own, and the core counts it as taken)
        val headers = mutableMapOf("h1" to 1L..1L, "h2" to 2L..2L, "h3" to 3L..3L, "h4" to 4L..4L)
        val seen = mutableSetOf<String>()
        var protected = false
        for (l in lines) {
            val key = l.key
            if (key == null || key !in DISGUISE) { plain += l.raw; continue }
            if (l.section != "interface" || !seen.add(key)) return null
            val v = l.value
            when (key) {
                in BOUNDS -> {
                    val n = number(v, BOUNDS.getValue(key)) ?: return null
                    numbers[key] = n
                    uapi += "$key=$n"
                }
                in headers -> {
                    val ends = v.split('-')
                    if (ends.size > 2) return null
                    val from = number(ends.first(), HEADER) ?: return null
                    val to = number(ends.last(), HEADER) ?: return null
                    if (to < from) return null
                    headers[key] = from..to
                    uapi += if (from == to) "$key=$from" else "$key=$from-$to"
                }
                "headerprotectionkey" -> {
                    if (!KEY.matches(v)) return null
                    val bytes = Base64.getDecoder().decode(v)
                    // (all zeros is no key to the core: the headers would go out in the clear)
                    if (bytes.all { it == 0.toByte() }) return null
                    protected = true
                    uapi += "header_protection_key=" + bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }
                }
                "randomtrailers" -> uapi += "random_trailers=" + when (v.lowercase()) { "on" -> "true"; "off" -> "false"; else -> return null }
                // (I1-I5 and anything else the server doesn't write)
                else -> return null
            }
        }
        // what the core would refuse when it starts, said before the profile is kept
        if ((numbers["jmin"] ?: 0) > (numbers["jmax"] ?: 0)) return null
        val ranges = headers.values.sortedBy { it.first }
        if (ranges.zipWithNext().any { (a, b) -> b.first <= a.last }) return null
        // (the headers' cipher takes its nonce from the random bytes in front of them)
        if (protected && listOf("s1", "s2", "s3", "s4").any { (numbers[it] ?: 0) < NONCE }) return null
        return Split(plain.joinToString("\n"), uapi)
    }

    /** One line of a profile: its section and, unless it is the section's own line or an empty one, its key and value. */
    internal class Line(val section: String, val key: String?, val value: String, val raw: String)

    /** [conf] line by line, read as [local.vpnsync.tv.WireGuardConf] reads it; null when it isn't laid out as a profile. */
    internal fun parse(conf: String): List<Line>? {
        var section = ""
        return conf.lines().map { raw ->
            val l = raw.substringBefore('#').trim()
            when {
                l.isEmpty() -> Line(section, null, "", raw)
                l.startsWith("[") && l.endsWith("]") -> { section = l.drop(1).dropLast(1).trim().lowercase(); Line(section, null, l, raw) }
                '=' !in l || section.isEmpty() -> return null
                else -> Line(section, l.substringBefore('=').trim().lowercase(), l.substringAfter('=').trim(), raw)
            }
        }
    }

    private fun number(s: String, within: LongRange): Long? = if (DIGITS.matches(s)) s.toLong().takeIf { it in within } else null

    /** The keys that are AmneziaWG's and not WireGuard's, taken or not. */
    internal val DISGUISE = setOf("jc", "jmin", "jmax", "s1", "s2", "s3", "s4", "h1", "h2", "h3", "h4", "i1", "i2", "i3", "i4", "i5",
        "headerprotectionkey", "randomtrailers", "contentpaddingaddition", "rekeyaftertime", "rekeytimeout", "rejectaftertime",
        "keepalivetimeout", "maxhandshakeattempts", "disablecookies")
    /** How many junk packets, how long they are, and the random bytes in front of each packet: far above what the server picks. */
    private val BOUNDS = mapOf("jc" to 0L..128L, "jmin" to 0L..1280L, "jmax" to 0L..1280L,
        "s1" to 0L..1280L, "s2" to 0L..1280L, "s3" to 0L..1280L, "s4" to 0L..1280L)
    private val HEADER = 1L..0xffffffffL
    private const val NONCE = 12L
    private val DIGITS = Regex("[0-9]{1,10}")
    /** 32 bytes in base 64. */
    private val KEY = Regex("""[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=""")
}
