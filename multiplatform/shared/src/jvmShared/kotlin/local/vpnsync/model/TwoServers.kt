// Two servers in a row (vpn-relay on both): devices that go in through one and come out of the other. The first knows their
// address and passes sealed packets on; the second knows the sites and sees only the first. The same as shared/TwoServers.swift.
package local.vpnsync.model

import java.time.Instant
import local.vpnsync.tr
import local.vpnsync.ui.relative

data class TwoServers(val ways: List<Way> = emptyList()) {
    /** As the way out has it. gone: it doesn't know the device any more; moved: its address or port is another now; unknown: it couldn't be asked. */
    enum class State { ok, gone, moved, unknown }

    data class Way(val device: String, val entry: String, val exit: String, val state: State, val seen: Instant? = null) {
        /** It works no more until it's set up again. */
        val broken: Boolean get() = state == State.gone || state == State.moved

        fun say(now: Instant = Instant.now()): String = when (state) {
            State.gone -> tr("%@ doesn't have it any more. Set it up again.", exit)
            State.moved -> tr("%@ has a new address or port. Set it up again.", exit)
            State.unknown -> tr("%@ doesn't answer now", exit)
            State.ok -> when {
                seen == null -> tr("Send the setup link to finish")
                now.epochSecond - seen.epochSecond < 180 -> tr("Connected")
                else -> tr("Last seen %@", relative(seen, now))
            }
        }
    }

    fun way(device: String): Way? = ways.firstOrNull { it.device == device }

    companion object {
        private fun lines(out: String): List<List<String>> = out.lines().filter { it.isNotEmpty() }.map { it.split("\t") }
        private fun date(s: String): Instant? = s.toLongOrNull()?.takeIf { it > 0 }?.let { Instant.ofEpochSecond(it) }

        /**
         * From what each server says itself: vpn-relay status on [server], and vpn-relay where and status on each way out
         * that answered ([exits], by name).
         */
        fun join(out: String, server: String, exits: Map<String, String>): TwoServers {
            val mine = lines(out)
            val at = mine.filter { it[0] == "RELAY" && it.size >= 5 }.associate { it[4] to listOf(it[2], it[3]) }
            val ways = mine.filter { it[0] == "FIRST" && it.size >= 3 }.map { f ->
                val said = exits[f[2]]?.let { lines(it) } ?: return@map Way(f[1], server, f[2], State.unknown)
                val row = said.firstOrNull { it[0] == "SECOND" && it.size >= 7 && it[1] == f[1] }
                val place = said.firstOrNull { it[0] == "WHERE" && it.size >= 3 }
                val state = if (row == null) State.gone else if (place != null && place.subList(1, 3) == at[f[2]]) State.ok else State.moved
                Way(f[1], server, f[2], state, row?.let { date(it[6]) })
            }
            // the ones that come in through another server and out of this one
            val second = mine.filter { it[0] == "SECOND" && it.size >= 7 }.map { Way(it[1], it[2], server, State.ok, date(it[6])) }
            return TwoServers(ways + second)
        }

        /** The servers [out] says devices go on to: the ones to ask for [join]. */
        fun exits(out: String): List<String> = lines(out).filter { it[0] == "FIRST" && it.size >= 3 }.map { it[2] }.distinct().sorted()

        /** The way out to begin with: the first server in another country than the way in's, else the first other one. */
        fun suggested(entry: String, among: List<String>, country: (String) -> String? = { null }): String? {
            val others = among.filter { it != entry }
            val home = country(entry)
            return others.firstOrNull { home != null && country(it) != null && country(it) != home } ?: others.firstOrNull()
        }
    }
}
