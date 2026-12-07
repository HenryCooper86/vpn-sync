package local.vpnsync.model

// What the server tools print, read into what the phone shows. Servers with older tools print less or
// something else, so each reader takes what it understands and leaves the rest.

/** A device on the server, from its profiles (vpn-export-profiles --list). */
data class DeviceInfo(val name: String) {
    val id: String get() = name

    companion object {
        /** `vpn-export-profiles --list`: one DEVICE line each. */
        fun parse(out: String): List<DeviceInfo> = out.split("\n").filter { it.isNotEmpty() }.mapNotNull { l ->
            val f = l.split("\t").filter { it.isNotEmpty() }
            if (f.size >= 5 && f[0] == "DEVICE") DeviceInfo(f[1]) else null
        }

        /**
         * Every device: its profiles, anyone connected, anyone with usage or a limit. Who's online comes
         * first, then by name.
         */
        fun all(devices: List<DeviceInfo>, online: Set<String>, usage: UsageState?): List<DeviceInfo> {
            val byName = devices.associateBy { it.name }.toMutableMap()
            val extra = online + (usage?.usage?.keys ?: emptySet()) + (usage?.limits?.keys ?: emptySet())
            for (n in extra) if (byName[n] == null) byName[n] = DeviceInfo(n)
            return byName.values.sortedWith { x, y ->
                val a = x.name in online
                val b = y.name in online
                if (a != b) (if (a) -1 else 1) else localizedStandardCompare(x.name, y.name)
            }
        }
    }
}

object ProfileCheck {
    /** What `vpn-endpoint-sync --dry-run` said. */
    data class Endpoint(val ip: String?, val host: String?, val ipv6: String?, val stale: Int)

    /**
     * `vpn-endpoint-sync --dry-run`: the server's public IP, the name the profiles have instead when dynamic DNS
     * is on, the IPv6 address when IPv6 is on, and how many profiles still use another address.
     */
    fun endpoint(out: String): Endpoint {
        var ip: String? = null
        var host: String? = null
        var ipv6: String? = null
        var stale = 0
        for (l in out.split("\n").filter { it.isNotEmpty() }) {
            if (l.startsWith("ENDPOINT=")) ip = l.drop(9)
            if (l.startsWith("HOST=")) host = l.drop(5)
            if (l.startsWith("IPV6=")) ipv6 = l.drop(5)
            if (l.startsWith("public IP is ")) {
                l.split(";").filter { it.isNotEmpty() }.lastOrNull()?.split(" ")?.firstOrNull { it.isNotEmpty() }?.toIntOrNull()?.let { stale = it }
            }
        }
        return Endpoint(ip, host, ipv6, stale)
    }

    /** `vpn-export-profiles --hashes`: device → VPN → fingerprint. */
    fun hashes(out: String): Map<String, Map<String, String>> {
        val now = linkedMapOf<String, MutableMap<String, String>>()
        for (l in out.split("\n").filter { it.isNotEmpty() }) {
            val f = l.split("\t").filter { it.isNotEmpty() }
            if (f.size != 4 || f[0] != "FILE") continue
            now.getOrPut(f[1]) { linkedMapOf() }[f[2]] = f[3]
        }
        return now
    }

    /** A device whose profiles changed, and the VPNs they changed for. */
    data class UpdatedDevice(val name: String, val vpns: List<String>)
    data class Changes(val added: List<String>, val removed: List<String>, val updated: List<UpdatedDevice>)

    /** What changed since the last check: devices added and removed, and the VPNs of the others whose profile changed. */
    fun changes(before: Map<String, Map<String, String>>, now: Map<String, Map<String, String>>): Changes {
        val updated = mutableListOf<UpdatedDevice>()
        for (n in now.keys.sortedWith(standardOrder)) {
            val b = before[n] ?: continue
            val a = now[n] ?: continue
            val vpns = (a.keys + b.keys).filter { a[it] != b[it] }.sorted().map { portLabel(it) }
            if (vpns.isNotEmpty()) updated.add(UpdatedDevice(n, vpns))
        }
        return Changes(now.keys.filter { before[it] == null }.sortedWith(standardOrder),
            before.keys.filter { now[it] == null }.sortedWith(standardOrder), updated)
    }
}

/** A program `vpn-update apply` updated, and the version it has now. */
data class UpdatedVersion(val id: String, val version: String)

/** `vpn-update apply`: the UPDATED lines, program and new version. */
fun updatedPrograms(out: String): List<UpdatedVersion> =
    ServerUpkeep.updatedPrograms(out).map { UpdatedVersion(it.id, it.new) }

/** The devices online in a `vpn-status` answer, by their labels, null when it holds no snapshot. */
fun onlineLabels(out: String, saved: Map<String, String>): List<String>? {
    val p = SnapshotParser()
    var snap: ServerSnapshot? = null
    for (l in (out + "\n").split("\n").filter { it.isNotEmpty() }) { p.feed(l)?.let { snap = it } }
    val s = snap ?: return null
    val state = LiveState()
    state.apply(s)
    val labels = s.usage?.labels ?: saved
    return state.onlineNames.map { labels[it] ?: it }.sortedWith(standardOrder)
}
