package local.vpnsync.model

import java.time.Instant
import java.time.ZoneOffset
import local.vpnsync.tr

// The overage guard (vpn-usage guard; ServerGuard in shared/DataAllowance.swift): the server pauses every device but the ones
// kept when the month's data reaches 95% of the plan's allowance, by itself, also while this app is closed. The app passes
// on the provider's own number after each allowance reading while it's on.

data class ServerGuard(
    val on: Boolean = false,
    val allowance: Long = 0,
    /** Only data out counts. */
    val outOnly: Boolean = false,
    val used: Long = 0,
    /** The month it counts, in UTC ("2026-12"). */
    val month: String? = null,
    /** When the provider's own number was last passed on to it. */
    val told: Instant? = null,
    /** Devices it has paused this month. */
    val paused: Int = 0,
    /** Devices it never pauses. */
    val kept: List<String> = emptyList(),
) {
    /** "Never paused: mac, phone." or, with none kept, what that means. */
    val keptText: String get() =
        if (kept.isEmpty()) tr("No device is kept: it would pause all of them.") else tr("Never paused: %@.", kept.sorted().joinToString(listSep))
    /** "It has paused 3 devices until the next month."; null when none. */
    val pausedText: String? get() =
        if (paused == 0) null else if (paused == 1) tr("It has paused 1 device until the next month.") else tr("It has paused %lld devices until the next month.", paused)

    companion object {
        /** "GUARD on <allowance> <both|out> <used> <month> <told|0> <paused> <kept|->" or "GUARD off"; null: no such line (older tools). */
        fun parse(out: String): ServerGuard? {
            for (line in out.split("\n").filter { it.isNotEmpty() }.reversed()) {
                val f = line.split("\t")
                if (f[0] != "GUARD" || f.size < 2) continue
                if (f[1] != "on") return ServerGuard()
                val a = f.getOrNull(2)?.toLongOrNull()
                val u = f.getOrNull(4)?.toLongOrNull()
                if (f.size < 9 || a == null || u == null) return null
                return ServerGuard(true, a, f[3] == "out", u, if (f[5] == "-") null else f[5],
                    f[6].toLongOrNull()?.takeIf { it > 0 }?.let { Instant.ofEpochSecond(it) }, f[7].toIntOrNull() ?: 0,
                    if (f[8] == "-") emptyList() else f[8].split(",").filter { it.isNotEmpty() })
            }
            return null
        }

        private val keepableName = Regex("""[A-Za-z0-9_-]{1,15}""")

        /** The devices the server can be told to keep: its rule for a name (the ones it makes fit). */
        fun keepable(names: List<String>): List<String> = names.filter { keepableName.matches(it) }.sorted()

        /**
         * What follows `vpn-usage guard` to turn it on: the allowance as the provider says it, what counts, what is used now
         * (null: nothing, and the server keeps its own count), and the devices never paused.
         */
        fun onArguments(allowance: Long, outOnly: Boolean, used: Long?, keep: List<String>): String {
            val k = keepable(keep).distinct()
            return "on --allowance $allowance --counts ${if (outOnly) "out" else "both"}" + (if (used == null) "" else " --used $used") +
                (if (k.isEmpty()) "" else " --keep ${k.joinToString(",")}")
        }

        /** The month (UTC) a moment is in, as the server counts them: "2026-12". */
        fun month(t: Instant): String {
            val d = t.atZone(ZoneOffset.UTC)
            return "%04d-%02d".format(java.util.Locale.ROOT, d.year, d.monthValue)
        }

        /** What follows `vpn-usage guard` to pass on what the provider said is used in the month (UTC) it was read in, as the command does. */
        fun usedArguments(used: Long, readAt: Instant = Instant.now()): String = "used $used ${month(readAt)}"
    }
}
