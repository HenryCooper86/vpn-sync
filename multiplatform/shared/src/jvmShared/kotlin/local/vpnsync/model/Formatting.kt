package local.vpnsync.model

import java.math.BigDecimal
import java.math.RoundingMode
import java.text.Collator
import java.text.NumberFormat
import java.time.Instant
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale
import local.vpnsync.Strings
import local.vpnsync.tr

// Helpers the Swift code gets from Foundation, kept in one place: dates, the C-style number formats, natural
// ordering, and the two settings the model reads (the apps' Settings set them).

/** The Traffic tab's choice: "bytes" (MB/s) or "bits" (Mbit/s). */
var rateUnit: String = "bytes"
/** The early-warning level in percent (Settings → Limits); 0 turns it off. */
var usageWarnAt: Int = 80
/** The warning level as a fraction, or null when it's off. */
val usageWarnFraction: Double? get() = if (usageWarnAt > 0) usageWarnAt.toDouble() / 100 else null

/** A locale the tests fix; null follows the app's language. */
var fixedFormatLocale: Locale? = null

/**
 * The locale dates and numbers are written in: the system's, but Chinese when the app is in Chinese ("下午10:46", not
 * "10:46 PM"), and US English when the app is in English on a Chinese system.
 */
var formatLocale: Locale
    get() = fixedFormatLocale ?: when {
        local.vpnsync.Strings.chinese -> Locale.SIMPLIFIED_CHINESE
        Locale.getDefault().language == "zh" -> Locale.US
        else -> Locale.getDefault()
    }
    set(v) { fixedFormatLocale = v }

/** Seconds from `other` to this, as Swift's timeIntervalSince. */
fun Instant.secondsSince(other: Instant): Double = (toEpochMilli() - other.toEpochMilli()) / 1000.0
/** This moment `seconds` later (or earlier). */
fun Instant.plusSeconds(seconds: Double): Instant = Instant.ofEpochMilli(toEpochMilli() + Math.round(seconds * 1000))
/** Seconds since 1970 as a moment: Date(timeIntervalSince1970:). */
fun instantOf(seconds: Long): Instant = Instant.ofEpochSecond(seconds)
fun instantOf(seconds: Double): Instant = Instant.ofEpochMilli(Math.round(seconds * 1000))
val Instant.epochSecondsD: Double get() = toEpochMilli() / 1000.0

/** The device's time zone, looked at each time (as Calendar.current). */
internal fun zone(): ZoneId = ZoneId.systemDefault()
internal fun Instant.local(): ZonedDateTime = atZone(zone())

/** C's "%.Nf": the exact value of the number, ties to even. */
fun cFormat(d: Double, digits: Int): String = BigDecimal(d).setScale(digits, RoundingMode.HALF_EVEN).toPlainString()

private val swiftNumber = Regex("""[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?""")

/** Swift's Double(String): no spaces, no trailing letters; "nan" and "inf" are numbers. */
fun swiftDouble(s: String): Double? {
    if (swiftNumber.matches(s)) return s.toDoubleOrNull()
    return when (s.lowercase()) {
        "nan", "+nan", "-nan" -> Double.NaN
        "inf", "+inf", "infinity", "+infinity" -> Double.POSITIVE_INFINITY
        "-inf", "-infinity" -> Double.NEGATIVE_INFINITY
        else -> null
    }
}

/** Swift's String.trimmingCharacters(in: .whitespacesAndNewlines). */
fun String.trimSpaces(): String = trim { it.isWhitespace() || it == '\u0085' }

/** Swift's trimmingCharacters(in: .whitespaces): spaces and tabs, not line ends. */
fun String.trimBlanks(): String = trim { it == '\t' || Character.isSpaceChar(it) }

/** Times and dates as `formatted(date:time:)` writes them, in the device's time zone. */
fun shortTime(d: Instant): String =
    DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(formatLocale).format(d.local())
fun abbreviatedDate(d: Instant): String =
    DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(formatLocale).format(d.local())
fun abbreviatedDateTime(d: Instant): String =
    DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT).withLocale(formatLocale).format(d.local())

private fun groupedNumber(v: Double, digits: Int): String {
    val f = NumberFormat.getNumberInstance(formatLocale)
    f.maximumFractionDigits = digits; f.minimumFractionDigits = 0; f.roundingMode = RoundingMode.HALF_UP
    return f.format(BigDecimal(v))
}

private fun roundedHalfUp(v: Double, digits: Int): Double = BigDecimal(v).setScale(digits, RoundingMode.HALF_UP).toDouble()

/**
 * ByteCountFormatter in binary style: 1024 to a unit; no decimals for bytes and KB, one for MB, two above;
 * a number that rounds up to 1024 is given in the next unit. `top` is the biggest unit allowed (3: GB).
 */
private fun byteCount(b: Long, top: Int): String {
    val units = listOf("bytes", "KB", "MB", "GB", "TB", "PB", "EB")
    if (b < 1024) return if (b == 1L) "1 byte" else "${groupedNumber(b.toDouble(), 0)} bytes"
    fun digits(unit: Int) = if (unit <= 1) 0 else if (unit == 2) 1 else 2
    var u = 1
    var v = b.toDouble() / 1024
    while (u < top && v >= 1024) { v /= 1024; u++ }
    if (u < top && roundedHalfUp(v, digits(u)) >= 1024) { v /= 1024; u++ }
    return groupedNumber(v, digits(u)) + " " + units[u]
}

fun formatBytes(b: Long): String {
    if (b == 0L) return "0 B"                 // ByteCountFormatter says "Zero KB"
    return byteCount(b, 6)
}

/** How long something has lasted, as a clock shows it: "4:05", "1:02:09". */
fun formatLasted(seconds: Long): String =
    if (seconds < 3600) "%d:%02d".format(seconds / 60, seconds % 60) else "%d:%02d:%02d".format(seconds / 3600, seconds / 60 % 60, seconds % 60)

/** A speed in bytes or bits per second, following the MB/s / Mbit/s choice in the Traffic tab. */
fun formatRate(bytesPerSec: Double): String {
    if (rateUnit == "bits") {
        val b = bytesPerSec * 8
        return when {
            b < 1_000 -> "${b.toLong()} bit/s"
            b < 1_000_000 -> cFormat(b / 1_000, 0) + " kbit/s"
            b < 1_000_000_000 -> cFormat(b / 1_000_000, if (b < 10_000_000) 1 else 0) + " Mbit/s"
            else -> cFormat(b / 1_000_000_000, 2) + " Gbit/s"
        }
    }
    if (bytesPerSec < 1024) return "${bytesPerSec.toLong()} B/s"
    return byteCount(bytesPerSec.toLong(), 3) + "/s"
}

/** Between items of a list of names shown to the user ("tv, laptop"): ", " in English, "、" in Chinese. */
val listSep: String get() = tr("list-separator").let { if (it == "list-separator") ", " else it }
/** Between clauses of a summary ("1 paused, 2 near a limit"): ", " in English, "，" in Chinese. */
val clauseSep: String get() = tr("clause-separator").let { if (it == "clause-separator") ", " else it }
/** Two sentences, one after the other, with a space between them where the language has one. */
fun sentences(a: String, b: String): String = a + (if (a.endsWith("。")) "" else " ") + b

/** Names in a sentence as ListFormatter writes them: "A and B", "A, B, and C" ("A、B和C" in Chinese). */
fun joinNames(items: List<String>): String {
    val zh = Strings.chinese
    return when (items.size) {
        0 -> ""
        1 -> items[0]
        2 -> items[0] + (if (zh) "和" else " and ") + items[1]
        else -> items.dropLast(1).joinToString(if (zh) "、" else ", ") + (if (zh) "和" else ", and ") + items.last()
    }
}

/** The platform an OpenVPN client reports (IV_PLAT), as people know it. */
fun clientPlatformName(p: String): String = when (p.lowercase()) {
    "win" -> "Windows"
    "mac" -> "macOS"
    "ios" -> "iOS"
    "android" -> "Android"
    "linux" -> "Linux"
    else -> p
}

/**
 * Splits typed device names on commas, spaces and newlines, including the Chinese
 * punctuation a Chinese keyboard types (，、；and the full-width space).
 */
fun parseNames(text: String): List<String> =
    text.split(*",;，、；　 \n\t".toCharArray()).filter { it.isNotEmpty() }

/** Finder's order: case and accents don't matter, and numbers count as numbers ("tv2" before "tv10"). */
fun localizedStandardCompare(a: String, b: String): Int {
    val collator = Collator.getInstance(formatLocale).apply { strength = Collator.PRIMARY }
    val chunk = Regex("""\d+|\D+""")
    val x = chunk.findAll(a).map { it.value }.toList()
    val y = chunk.findAll(b).map { it.value }.toList()
    for (i in 0 until minOf(x.size, y.size)) {
        val p = x[i]
        val q = y[i]
        val c = if (p[0].isDigit() && q[0].isDigit()) {
            val m = p.trimStart('0').ifEmpty { "0" }
            val n = q.trimStart('0').ifEmpty { "0" }
            if (m.length != n.length) m.length.compareTo(n.length) else m.compareTo(n)
        } else collator.compare(p, q)
        if (c != 0) return c
    }
    val c = x.size.compareTo(y.size)
    return if (c != 0) c else collator.compare(a, b)
}
val standardOrder: Comparator<String> = Comparator { a, b -> localizedStandardCompare(a, b) }

/**
 * Text that arrives in pieces (a pipe's reads): a character split between two pieces waits for its rest,
 * instead of turning into two � (a Chinese device name in a watcher's line, say).
 */
class UTF8Pieces {      // (synchronized: a pipe's last read and its end can overlap)
    private var held = ByteArray(0)
    @Synchronized fun next(d: ByteArray): String {
        val b = held + d
        var cut = b.size
        // the last character: from its first byte (not 10xxxxxx), at most 4 bytes back
        var i = b.size - 1
        while (i >= 0 && i >= b.size - 4) {
            val c = b[i].toInt() and 0xFF
            if (c and 0xC0 != 0x80) {
                val need = if (c >= 0xF0) 4 else if (c >= 0xE0) 3 else if (c >= 0xC0) 2 else 1
                if (b.size - i < need) cut = i
                break
            }
            i -= 1
        }
        held = b.copyOfRange(cut, b.size)
        return b.copyOfRange(0, cut).decodeToString()
    }
    /** What's still held at the end (a damaged last character). */
    @Synchronized fun rest(): String {
        val s = held.decodeToString()
        held = ByteArray(0)
        return s
    }
}

/** The characters of a string as people count them (a letter with its accent, an emoji with its modifiers). */
fun String.graphemes(): List<String> {
    val b = java.text.BreakIterator.getCharacterInstance()
    b.setText(this)
    val out = mutableListOf<String>()
    var start = b.first()
    var end = b.next()
    while (end != java.text.BreakIterator.DONE) { out.add(substring(start, end)); start = end; end = b.next() }
    return out
}
