package local.vpnsync.model

import java.time.Instant

// Idle auto-stop: how long a server has been seen live and unused.
// It only counts time this Mac watched without a gap, so a night of sleep or a lost link
// never adds up to "idle"; the clock starts again instead. No I/O.

class IdleClock {
    /** Where idle time is counted from, per server */
    private val since = mutableMapOf<String, Instant>()
    /** When each server was last checked while live */
    private val seen = mutableMapOf<String, Instant>()

    /** The server isn't being watched live: nothing is known about it. */
    fun lost(s: String) { since.remove(s); seen.remove(s) }

    /**
     * Call at every check of a live server. `lastUse`: the last time the watcher saw use (null: never);
     * `liveSince`: when its live link began; `lastSnapshot`: when the last snapshot arrived (this Mac's clock).
     * Returns true when the server has had no use for `hours` of continuous observation
     * (the clock then starts over).
     */
    fun shouldStop(s: String, now: Instant, lastUse: Instant?, liveSince: Instant?, lastSnapshot: Instant?, hours: Int): Boolean {
        try {
            val fresh = lastSnapshot?.let { now.secondsSince(it) <= maxGap } ?: false
            val continuous = seen[s]?.let { now.secondsSince(it) <= maxGap && (liveSince ?: now) <= it } ?: false
            val start = since[s]
            if (!(fresh && continuous && start != null)) {
                since[s] = now       // a gap in watching: count from here
                return false
            }
            val idleFrom = if (lastUse != null && lastUse > start) lastUse else start
            since[s] = idleFrom
            if (now.secondsSince(idleFrom) >= hours.toDouble() * 3600) { since.remove(s); seen.remove(s); return true }
            return false
        } finally {
            seen[s] = now
        }
    }

    companion object {
        /** More than this between two checks (sleep, network change) and the clock starts over. */
        const val maxGap: Double = 600.0
        /**
         * Interface traffic above this many bytes per second between two snapshots counts as use
         * (the watch connection itself is about 1 KB/s).
         */
        const val useRate: Double = 10_000.0
    }
}
