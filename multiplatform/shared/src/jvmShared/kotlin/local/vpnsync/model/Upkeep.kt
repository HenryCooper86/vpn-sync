package local.vpnsync.model

import java.time.Instant
import local.vpnsync.tr

// A server's upkeep (vpn-update, vpn-ssh-port): whether it wants a restart, pending security updates,
// newer versions of Xray and sing-box, and the second SSH port.

data class ServerUpkeep(
    var reboot: Boolean = false,
    var security: Int? = null,               // null: the server can't say
    var uptime: Double? = null,
    var programs: List<Program> = emptyList(),
    /** Newer versions known; from the live stream, which doesn't name them. */
    var updates: Int = 0,
    /** The version of the server's tools; "" when they're from before they said, null when it wasn't asked. */
    var tools: String? = null,
    /** The server's memory and its swap, in bytes; null when its tools don't say (before 1.3.0). */
    var memory: Long? = null,
    var swap: Long? = null,
    /** How many of the newer versions fix a security hole. */
    var urgent: Int = 0,
) {
    data class Program(
        val id: String, val name: String,
        val installed: String?, val latest: String?,
        val newer: Boolean,
        /** The newer one fixes a security hole this one has (server tools from 1.12.0 on say so). */
        val urgent: Boolean = false,
    )

    /** The live stream's numbers, with what only a reading says: the programs, the uptime, the memory. */
    fun with(reading: ServerUpkeep?): ServerUpkeep =
        copy(programs = reading?.programs ?: emptyList(), uptime = reading?.uptime, memory = reading?.memory, swap = reading?.swap)

    val toolsState: ServerTools.State get() = tools?.let { ServerTools.state(it) } ?: ServerTools.State.current
    /**
     * A small server (512 MB or 1 GB) without swap: an update that needs more memory than there is stops it answering.
     * Advice, not something that's wrong now, so it isn't part of wantsAttention.
     */
    val shortOfMemory: Boolean get() = memory?.let { it > 0 && it < 1_200_000_000 } == true && swap == 0L
    /** "412 MB of memory and no swap: …"; null when there's enough, or swap. */
    val memoryText: String? get() {
        val m = memory
        if (!shortOfMemory || m == null) return null
        return tr("%@ of memory and no swap: an update can use it all up, and the server stops answering.", formatBytes(m))
    }
    val wantsAttention: Boolean get() = reboot || (security ?: 0) > 0 || updates > 0 || toolsState == ServerTools.State.older
    /** "Urgent update, restart needed, 3 security updates, 1 newer version"; null when there's nothing to do. */
    val summary: String? get() {
        val p = mutableListOf<String>()
        if (urgent > 0) p.add(tr("Urgent update"))
        val updates = updates - minOf(urgent, updates)
        if (reboot) p.add(tr("Restart needed"))
        security?.let { s -> if (s > 0) p.add(if (s == 1) tr("1 security update") else tr("%lld security updates", s)) }
        if (updates > 0) p.add(if (updates == 1) tr("1 newer version") else tr("%lld newer versions", updates))
        if (toolsState == ServerTools.State.older) p.add(tr("Server tools to update"))
        return if (p.isEmpty()) null else p.joinToString(clauseSep)
    }
    /** "Server tools 1.1.1, newest 1.2.0"; null when they're this version's. */
    val toolsText: String? get() {
        val t = tools ?: return null
        return when (toolsState) {
            ServerTools.State.current -> null
            ServerTools.State.older ->
                if (t.isEmpty()) tr("The server tools are from an earlier version.")
                else tr("Server tools %@, newest %@.", t, ServerTools.version)
            ServerTools.State.newer -> tr("The server tools (%@) are newer than this app (%@). Update VPN Sync.", t, ServerTools.version)
        }
    }

    /** A program `vpn-update apply` brought to a new version. */
    data class Updated(val id: String, val old: String, val new: String)

    companion object {
        /**
         * What to show: the live stream's numbers when they came after the last reading, or else the reading's. The stream
         * says them every few minutes, so right after an install or an update the reading knows better until then.
         * The times are System.nanoTime()'s; null: never.
         */
        fun newest(live: ServerUpkeep?, liveTime: Long?, reading: ServerUpkeep?, readTime: Long?): ServerUpkeep? =
            if (live != null && liveTime != null && (readTime == null || liveTime - readTime > 0)) live.with(reading) else reading ?: live

        /** "UPKEEP <reboot> <security|-> <updates> <tools|-> <urgent>" in the live stream (the last from 1.12.0 on). */
        fun live(f: List<String>): ServerUpkeep? {
            if (f.firstOrNull() != "UPKEEP" || f.size < 4) return null
            return ServerUpkeep(reboot = f[1] == "1", security = f[2].toIntOrNull(), updates = f[3].toIntOrNull() ?: 0,
                tools = f.getOrNull(4)?.let { if (it == "-") "" else it } ?: "", urgent = f.getOrNull(5)?.toIntOrNull() ?: 0)
        }

        /** What "vpn-update status" or "check" prints; null when there's none of it (older server tools). */
        fun parse(out: String): ServerUpkeep? {
            val u = ServerUpkeep()
            var seen = false
            for (line in out.split("\n").filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                fun v(i: Int): String? = f.getOrNull(i)?.let { if (it == "-" || it.isEmpty()) null else it }
                when (f.firstOrNull() ?: "") {
                    "REBOOT" -> { u.reboot = f.getOrNull(1) == "1"; u.tools = u.tools ?: ""; seen = true }
                    "TOOLS" -> u.tools = v(1) ?: ""
                    "SECURITY" -> { u.security = v(1)?.toIntOrNull(); seen = true }
                    "UPTIME" -> u.uptime = v(1)?.let { swiftDouble(it) }
                    "MEMORY" -> { u.memory = v(1)?.toLongOrNull(); u.swap = f.getOrNull(2)?.toLongOrNull() }
                    "UPDATE" -> if (f.size >= 6) {
                        u.programs = u.programs + Program(f[1], f[2], v(3), v(4), f[5] == "1", f[5] == "1" && f.getOrNull(6) == "urgent"); seen = true
                    }
                }
            }
            u.updates = u.programs.count { it.newer }
            u.urgent = u.programs.count { it.urgent }
            return if (seen) u else null
        }

        /** Parses `UPDATED <id> <old> <new>` lines from `vpn-update apply` (including CLI-prefixed lines like `server: UPDATED …`). */
        fun updatedPrograms(out: String): List<Updated> =
            out.split("\n").filter { it.isNotEmpty() }.mapNotNull { line ->
                val w = line.split(' ', '\t', ':').filter { it.isNotEmpty() }
                val i = w.indexOf("UPDATED")
                if (i < 0 || w.size <= i + 3) null else Updated(w[i + 1], w[i + 2], w[i + 3])
            }
    }
}

/** What "vpn-update security" answered: "SECURED <installed|-> <still waiting|->" and "REBOOT <0|1>". */
data class SecurityInstall(
    val installed: Int?,           // null: the server can't count them
    val left: Int?,
    val reboot: Boolean = false,
) {
    /** "3 security updates installed. The server needs a restart to finish." */
    val text: String get() {
        val p = mutableListOf<String>()
        val n = installed
        when {
            n == null -> p.add(tr("The security updates are installed."))
            n == 0 -> p.add(if ((left ?: 0) > 0) tr("No security update was installed.") else tr("No security updates to install."))
            n == 1 -> p.add(tr("1 security update installed."))
            else -> p.add(tr("%lld security updates installed.", n))
        }
        left?.let { l -> if (l > 0) p.add(if (l == 1) tr("1 still waits.") else tr("%lld still wait.", l)) }
        if (reboot) p.add(tr("The server needs a restart to finish."))
        return p.drop(1).fold(p[0]) { a, b -> sentences(a, b) }
    }

    companion object {
        /** null when there's no SECURED line (it didn't get that far). */
        fun parse(out: String): SecurityInstall? {
            var r: SecurityInstall? = null
            var boot = false
            for (line in out.split("\n").filter { it.isNotEmpty() }) {
                val f = line.split("\t").map { it.trimBlanks() }
                if (f.firstOrNull() == "SECURED" && f.size >= 3) r = SecurityInstall(f[1].toIntOrNull(), f[2].toIntOrNull())
                if (f.firstOrNull() == "REBOOT" && f.size >= 2) boot = f[1] == "1"
            }
            return r?.copy(reboot = boot)
        }
    }
}

/** What "SSHPORT on <port>" or "SSHPORT off" said: the second port, or none. */
data class SSHPortAnswer(val port: Int?)

/** "SSHPORT on <port>" or "SSHPORT off"; null: neither. */
object SSHPort {
    const val usual = 8447
    fun parse(out: String): SSHPortAnswer? {
        for (line in out.split("\n").filter { it.isNotEmpty() }) {
            val f = line.split("\t")
            if (f.firstOrNull() != "SSHPORT") continue
            if (f.getOrNull(1) == "off") return SSHPortAnswer(null)
            val p = f.getOrNull(2)?.toIntOrNull()
            if (f.getOrNull(1) == "on" && p != null) return SSHPortAnswer(p)
        }
        return null
    }
}

/** A device's one-time setup page (vpn-sub invite). The address is a secret. */
object SetupLink {
    /** An open setup link: when it ends, and when it was opened (if yet). */
    data class Invite(val ends: Instant, val opened: Instant?)

    private val shape = Regex("""https://([0-9.]+|[a-z0-9-]+(\.[a-z0-9-]+)+):[0-9]+/p/[A-Za-z0-9_-]{43}""")

    fun address(out: String): String? =
        out.split(Regex("[\n\r\u000B\u000C\u0085\u2028\u2029]")).filter { it.isNotEmpty() }.map { it.trimBlanks() }
            .lastOrNull { shape.matches(it) }

    /** Parses `INVITE <device> <ends> [opened]` lines from `vpn-sub invites` for one device. */
    fun invite(out: String, device: String): Invite? =
        out.split("\n").filter { it.isNotEmpty() }.mapNotNull { l ->
            val f = l.split("\t")
            val e = if (f.size >= 3) swiftDouble(f[2]) else null
            if (f.size < 3 || !f[0].endsWith("INVITE") || f[1] != device || e == null) return@mapNotNull null
            val o = swiftDouble(f.getOrNull(3) ?: "") ?: 0.0
            Invite(instantOf(e), if (o > 0) instantOf(o) else null)
        }.lastOrNull()

    val about: String get() = tr("A page with this device's profiles, QR codes and what to install. It can be opened once, within the time you choose, and stays for 15 minutes after that. Send the link only to whoever uses the device.")
}

/** What worked on each network in the last 7 days (vpn-report networks). */
data class NetworkHistory(
    val here: String? = null,
    val rows: List<Row> = emptyList(),
) {
    data class Row(
        val network: String, val vpn: String,
        val sessions: Int, val cut: Int,
        val online: Double,
        val last: Instant,
        val verdict: Verdict,
    ) {
        enum class Verdict { works, cuts, few }
        val id: String get() = "$network/$vpn"
        /** "connects, then goes silent (4 of 5 times)" */
        val text: String get() = when (verdict) {
            Verdict.works -> tr("works")
            Verdict.cuts -> tr("connects, then goes silent (%lld of %lld times)", cut, sessions)
            Verdict.few -> tr("too little to tell")
        }
    }

    /** One network and what is known about each VPN on it. */
    data class Network(val name: String, val rows: List<Row>)

    /** Networks, the newest first. */
    val networks: List<Network> get() {
        val order = mutableListOf<String>()
        for (r in rows.sortedByDescending { it.last }) if (r.network !in order) order.add(r.network)
        return order.map { n -> Network(n, rows.filter { it.network == n }) }
    }

    /** What to say about one network: which VPN it cuts, and what to use instead. null: nothing is wrong. */
    fun advice(network: String): String? {
        val mine = rows.filter { it.network == network }
        val cut = mine.filter { it.verdict == Row.Verdict.cuts }.map { portLabel(it.vpn) }
        val good = mine.filter { it.verdict == Row.Verdict.works }.map { portLabel(it.vpn) }
        if (cut.isEmpty()) return null
        val c = joinNames(cut)
        val g = joinNames(good)
        // two sentences, each "works" or "work" by how many it names
        val first = if (cut.size == 1) tr("%@ connects on this network and then goes silent: it's probably blocked here.", c)
                    else tr("%@ connect on this network and then go silent: they're probably blocked here.", c)
        val then = if (good.isEmpty()) tr("Try Reality or OpenVPN's second port.")
                   else if (good.size == 1) tr("%@ works.", g) else tr("%@ work.", g)
        return sentences(first, then)
    }

    companion object {
        /** null when it isn't an answer (older server tools). */
        fun parse(out: String): NetworkHistory? {
            var here: String? = null
            val rows = mutableListOf<Row>()
            var ended = false
            for (line in out.split("\n").filter { it.isNotEmpty() }) {
                val f = line.split("\t")
                when (f.firstOrNull() ?: "") {
                    "HERE" -> here = f.getOrNull(1)?.let { if (it == "-") null else it }
                    "NET" -> if (f.size >= 8) {
                        val v = Row.Verdict.entries.firstOrNull { it.name == f[7] } ?: continue
                        rows.add(Row(f[1], f[2], f[3].toIntOrNull() ?: 0, f[4].toIntOrNull() ?: 0, swiftDouble(f[5]) ?: 0.0,
                            instantOf(swiftDouble(f[6]) ?: 0.0), v))
                    }
                    "END" -> ended = true
                }
            }
            return if (ended) NetworkHistory(here, rows) else null
        }
    }
}
