package local.vpnsync.model

import java.time.Instant
import local.vpnsync.tr

// Made-up blocking checks for the demo's 24-hour report: OpenVPN was blocked for 50 minutes.

object DemoReport {
    fun checks(server: String, now: Instant = Instant.now()): List<ReachLog.Check> {
        if (DemoData.server(server) == null) return emptyList()
        val from = now.plusSeconds(-86_400.0)
        return (8 * 60 until 24 * 60 step 5).map { m ->
            val bad = server == "Tokyo" && m in 702..752
            ReachLog.Check(from.plusSeconds(m * 60.0), tr("Wi-Fi"), listOf(
                ReachPort("openvpn", "tcp", 443, if (bad) "silent" else "ok"),
                ReachPort("wireguard", "udp", 51820, "ok")))
        }
    }
}
