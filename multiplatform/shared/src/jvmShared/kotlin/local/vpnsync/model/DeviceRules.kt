package local.vpnsync.model

import java.time.DayOfWeek
import java.time.format.TextStyle
import java.util.Locale
import local.vpnsync.tr

// A device's speed cap, internet hours and how many places at once (vpn-usage cap / hours / places).

/** kbit/s; 0: no cap in that direction. */
data class SpeedCap(val down: Int = 0, val up: Int = 0) {
    /** "20 Mbit/s down, 5 Mbit/s up" */
    val summary: String get() {
        val parts = listOf(
            if (down > 0) tr("%@ Mbit/s down", mbit(down)) else null,
            if (up > 0) tr("%@ Mbit/s up", mbit(up)) else null)
        return parts.filterNotNull().joinToString(clauseSep)
    }

    companion object {
        fun mbit(kbit: Int): String {
            val m = kbit.toDouble() / 1000
            return if (m == Math.floor(m)) m.toLong().toString() else cFormat(m, 1)
        }

        /** What's typed, as an argument for "--down" and "--up"; null when it isn't a speed. Empty: none. */
        fun argument(text: String): String? {
            val t = text.trim { it == ' ' || it == '\t' || (it.isWhitespace() && it != '\n' && it != '\r') }.replace(",", ".")
            if (t.isEmpty()) return "0"
            val d = swiftDouble(t)
            if (d == null || !(d >= 0.1 && d <= 10000)) return null
            return cFormat(d, 1).replace(".0", "")
        }
    }
}

/**
 * When a device has internet: "1-5 07:00-22:00;6-7 08:00-23:30" (1 = Monday). An end that isn't after its
 * start runs past midnight.
 */
data class InternetHours(val rules: List<Rule>) {
    data class Rule(
        val from: Int = 1, val to: Int = 7,                 // days
        val start: Int = 7 * 60, val end: Int = 22 * 60,    // minutes
    ) {
        val spec: String get() = (if (from == to) "$from" else "$from-$to") + " " + clock(start) + "-" + clock(end)
        companion object {
            fun clock(m: Int): String = "%02d:%02d".format(Locale.ROOT, m / 60, m % 60)
        }
    }

    val spec: String get() = rules.joinToString(";") { it.spec }

    /** "Mon–Fri 07:00–22:00, Sat–Sun 08:00–23:30" */
    val summary: String get() = rules.joinToString(clauseSep) { "${days(it)} ${Rule.clock(it.start)}–${Rule.clock(it.end)}" }

    companion object {
        const val most = 7
        private val shape = Regex("""[1-7](-[1-7])? [0-9]{2}:[0-9]{2}-[0-9]{2}:[0-9]{2}""")

        /** null when the spec isn't hours the server takes. */
        fun fromSpec(spec: String): InternetHours? {
            val out = mutableListOf<Rule>()
            for (part in spec.split(";")) {
                if (!shape.matches(part)) return null
                val halves = part.split(" ").filter { it.isNotEmpty() }
                val days = halves[0].split("-").filter { it.isNotEmpty() }.mapNotNull { it.toIntOrNull() }
                val t = halves[1].split(':', '-').filter { it.isNotEmpty() }.mapNotNull { it.toIntOrNull() }
                val from = days[0]
                val to = days.getOrNull(1) ?: days[0]
                val s = t[0] * 60 + t[1]
                val e = t[2] * 60 + t[3]
                if (!(from <= to && t[1] < 60 && t[3] < 60 && s < 1440 && e <= 1440)) return null
                out.add(Rule(from, to, s, e))
            }
            if (out.isEmpty() || out.size > most) return null
            return InternetHours(out)
        }

        /** Monday first, in the app's language. */
        fun day(d: Int): String =
            if (d < 0) "$d" else DayOfWeek.of(if (d % 7 == 0) 7 else d % 7).getDisplayName(TextStyle.SHORT, formatLocale)

        fun days(r: Rule): String =
            if (r.from == 1 && r.to == 7) tr("Every day") else if (r.from == r.to) day(r.from) else "${day(r.from)}–${day(r.to)}"
    }
}

/**
 * How many places at once a device may be in use from, or how many of a person's devices at once (vpn-usage places /
 * person-places). A place is a network, so people behind one router are one.
 */
data class PlacesLimit(
    val max: Int,
    val pauses: Boolean = false,            // false: tell only
) {
    /** "At most 2, pauses" */
    val summary: String get() = if (pauses) tr("At most %lld, pauses", max) else tr("At most %lld, tells you", max)

    companion object { const val most = 20 }
}

/** From how many places a device is in use now (two or more), and their networks (/24 or /48). */
data class InUse(val count: Int, val networks: List<String>) {
    /** "In use from 3 places" */
    val label: String get() = tr("In use from %lld places", count)
}

/** A label or a person's name as the server takes it: 1 to 40 characters on one line, not starting with - or @. */
object ServerText {
    fun clean(s: String): String? {
        val t = s.trimSpaces()
        if (t.isEmpty() || t.graphemes().size > 40 || t.startsWith("-") || t.startsWith("@") || t.lowercase() == "none") return null
        var i = 0
        while (i < t.length) {
            val cp = t.codePointAt(i)
            val type = Character.getType(cp)
            val newline = cp in 0x0A..0x0D || cp == 0x85 || cp == 0x2028 || cp == 0x2029
            if (type == Character.CONTROL.toInt() || type == Character.FORMAT.toInt() || newline) return null
            i += Character.charCount(cp)
        }
        return t
    }
}
