package local.vpnsync.model

/** The server tools that belong to these apps (server/lib/VERSION; a test compares them). */
object ServerTools {
    const val version = "1.16.3"
    enum class State { current, older, newer }

    /** `theirs` as the server says it; "": it doesn't, so they're from before 1.2.0. */
    fun state(theirs: String, mine: String = version): State {
        val a = parts(theirs)
        val b = parts(mine)
        for (i in 0 until maxOf(a.size, b.size)) {
            val x = if (i < a.size) a[i] else 0
            val y = if (i < b.size) b[i] else 0
            if (x != y) return if (x < y) State.older else State.newer
        }
        return State.current
    }
    private fun parts(s: String): List<Int> = s.split(".").filter { it.isNotEmpty() }.map { it.toIntOrNull() ?: 0 }
}
