// AmneziaWG's two disguises (vpn-addon strong on the server): which one each device uses, and whether it got there. The
// same as shared/ServerDisguise.swift.
package local.vpnsync.model

import java.time.Instant
import local.vpnsync.tr
import local.vpnsync.ui.relative

data class ServerDisguise(
    val devices: List<Device> = emptyList(),
    /** The stronger one's UDP port; null while nobody uses it. */
    val port: Int? = null,
    /** It was made with version 2's settings, which networks have learned to block: "strong renew" gives it 3.1's. */
    val old: Boolean = false,
) {
    data class Device(
        val name: String,
        val stronger: Boolean,
        /** When it was last there: on the one it uses, and on the standard one. */
        val seen: Instant? = null,
        val seenStandard: Instant? = null,
        /** Since when it's meant to use the stronger one. */
        val since: Instant? = null,
    ) {
        sealed class State {
            object Connected : State()
            data class Seen(val at: Instant) : State()
            object Send : State()
            object Old : State()
            object Never : State()
        }

        /** A connection says nothing for up to 3 minutes; a profile that isn't in use after a day may be for an app that can't read it. */
        fun state(now: Instant = Instant.now()): State {
            if (seen != null) return if (now.epochSecond - seen.epochSecond < 180) State.Connected else State.Seen(seen)
            if (!stronger) return State.Never
            return if (now.epochSecond - (since ?: now).epochSecond < 86_400) State.Send else State.Old
        }

        /** It needs something from its owner. */
        val waits: Boolean get() = stronger && seen == null

        fun say(now: Instant = Instant.now()): String = when (val s = state(now)) {
            State.Connected -> tr("Connected")
            is State.Seen -> tr("Last seen %@", relative(s.at, now))
            State.Send -> tr("Send the new profile to finish")
            State.Old -> tr("Not connected yet. Its app may be too old.")
            State.Never -> tr("Not connected yet")
        }
    }

    val stronger: Int get() = devices.count { it.stronger }
    /** Somebody uses the old one, so it's worth renewing. */
    val renewable: Boolean get() = old && stronger > 0

    /** The ones that wait for their new profile. */
    val pending: List<Device> get() = devices.filter { it.waits }

    companion object {
        /** The least app version that knows the stronger one. */
        const val app = "AmneziaVPN 5.0.1.5 or AmneziaWG 3.1"

        /** STRONG <port|off> [old], then DEVICE <name> <standard|stronger> <seen on standard> <seen on stronger> <since> */
        fun parse(out: String): ServerDisguise? {
            var found = false
            var port: Int? = null
            var old = false
            val devices = mutableListOf<Device>()
            fun at(s: String): Instant? = s.toLongOrNull()?.takeIf { it > 0 }?.let { Instant.ofEpochSecond(it) }
            for (line in out.lines()) {
                val f = line.split("\t")
                if (f[0] == "STRONG" && f.size >= 2) { found = true; port = f[1].toIntOrNull(); old = f.getOrNull(2) == "old" }
                if (f[0] != "DEVICE" || f.size < 6) continue
                val strong = f[2] == "stronger"
                devices += Device(f[1], strong, at(f[if (strong) 4 else 3]), at(f[3]), at(f[5]))
            }
            return if (found) ServerDisguise(devices, port, old) else null
        }

        /** The server has no AmneziaWG. */
        fun missing(out: String): Boolean = "AmneziaWG isn't installed" in out

        /** A profile for the stronger one: it has a setting the standard one doesn't. */
        fun isStronger(profile: String): Boolean = "\nS3 = " in profile

        /** One of version 2's: the packets' headers aren't encrypted. */
        fun isOld(profile: String): Boolean = isStronger(profile) && "\nHeaderProtectionKey = " !in profile
    }
}
