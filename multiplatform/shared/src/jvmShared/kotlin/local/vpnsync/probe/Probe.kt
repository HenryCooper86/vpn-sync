package local.vpnsync.probe

// Reachability probes: real handshakes to each VPN port, sent over the physical network (Wi-Fi, Ethernet or
// cellular), not through a VPN that's connected, so they show what this network lets through. A reply proves
// the path works both ways; a port that answers SSH but not the VPN is being blocked on the way (or the VPN
// isn't running).
//   OpenVPN    P_CONTROL_HARD_RESET_CLIENT_V2 wrapped in tls-crypt (the server only answers that)
//   WireGuard  a handshake initiation from VPN Sync's probe peer (vpn-probe-info), never a device's
//   SSH        the server's banner

import java.time.Instant
import java.util.Base64
import local.vpnsync.model.localizedStandardCompare

/** What vpn-probe-info printed: the keys the handshakes need. */
class ProbeKeys(
    /** The OpenVPN static key file's 256 bytes. */
    var tlsCrypt: ByteArray? = null,
    /** 32 bytes. */
    var wgServer: ByteArray? = null,
    /** The probe peer's private key, 32 bytes. */
    var wgProbe: ByteArray? = null,
    /** The site VLESS + Reality imitates. */
    var realitySNI: String? = null,
) {
    companion object {
        fun parse(text: String): ProbeKeys {
            val keys = ProbeKeys()
            for (line in text.split("\n")) {
                val l = line.trimStart(' ')
                val i = l.indexOf(' ')
                if (i <= 0 || i == l.length - 1) continue
                val key = l.substring(0, i)
                val value = l.substring(i + 1)
                when (key) {
                    "TLSCRYPT" -> keys.tlsCrypt = base64(value)?.let { staticKey(it) }
                    "WG_SERVER" -> keys.wgServer = base64(value)
                    "WG_PROBE" -> keys.wgProbe = base64(value)
                    "REALITY_SNI" -> keys.realitySNI = value
                }
            }
            return keys
        }

        private fun base64(s: String): ByteArray? = try { Base64.getDecoder().decode(s) } catch (e: IllegalArgumentException) { null }

        /** "-----BEGIN OpenVPN Static key V1-----" hex lines -> 256 bytes. */
        fun staticKey(file: ByteArray): ByteArray? {
            val text = try {
                Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(file)).toString()
            } catch (e: java.nio.charset.CharacterCodingException) { return null }
            val hex = text.split(Regex("\r\n|[\n\r\u000B\u000C\u0085  ]"))
                .map { it.trim { c -> c == ' ' || c == '\t' } }
                .filter { it.isNotEmpty() && !it.startsWith("#") && !it.startsWith("-----") }
                .joinToString("")
            val out = java.io.ByteArrayOutputStream()
            var i = 0
            while (i + 2 <= hex.length) {
                val pair = hex.substring(i, i + 2)
                if (!pair.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }) break
                out.write(pair.toInt(16))
                i += 2
            }
            return out.toByteArray().takeIf { it.size == 256 }
        }
    }

    override fun equals(other: Any?): Boolean = other is ProbeKeys &&
        tlsCrypt.contentEquals(other.tlsCrypt) && wgServer.contentEquals(other.wgServer) &&
        wgProbe.contentEquals(other.wgProbe) && realitySNI == other.realitySNI
    override fun hashCode(): Int = listOf(tlsCrypt?.contentHashCode(), wgServer?.contentHashCode(), wgProbe?.contentHashCode(), realitySNI).hashCode()
}

sealed class ProbeResult {
    data class Answered(val ms: Int) : ProbeResult()
    /** Sent, nothing came back. */
    data object NoAnswer : ProbeResult()
    /** TCP: the server (or something on the way) refused. */
    data object Refused : ProbeResult()
    /** Couldn't send: no network, bad keys… */
    data class Failed(val message: String) : ProbeResult()

    val ok: Boolean get() = this is Answered
}

data class PortProbe(
    /** openvpn, wireguard, reality, ssh or an add-on. */
    val vpn: String,
    /** tcp, udp. */
    val proto: String,
    val port: Int,
    val result: ProbeResult,
) {
    val id: String get() = "$vpn/$proto/$port"
}

data class ProbeReport(
    val probes: List<PortProbe>,
    /** "Wi-Fi", "Ethernet", "cellular". */
    val network: String,
    val time: Instant = Instant.now(),
) {
    /** Something on the server answered: it's up and its address isn't blocked from here. */
    val anyAnswered: Boolean get() = probes.any { it.result.ok }

    /**
     * VPN ports that didn't answer while another port did: blocked on the way, or that VPN is stopped. (A server
     * reached only through another one has no public SSH to compare with.)
     */
    val silent: List<PortProbe> get() =
        if (!anyAnswered) emptyList() else probes.filter { p ->
            if (p.vpn == "ssh") false
            else p.result == ProbeResult.NoAnswer || p.result == ProbeResult.Refused      // "not checked" isn't blocked
        }

    /** Lowest answered round-trip time in milliseconds (preferring VPN ports over SSH). */
    val bestLatencyMs: Int? get() {
        val vpnTimes = probes.mapNotNull { p -> (p.result as? ProbeResult.Answered)?.takeIf { p.vpn != "ssh" }?.ms }
        vpnTimes.minOrNull()?.let { return it }
        return probes.mapNotNull { (it.result as? ProbeResult.Answered)?.ms }.minOrNull()
    }

    /** Answered VPN probes (excluding SSH). */
    val openVPNCount: Int get() = probes.count { it.vpn != "ssh" && it.result.ok }
}

/**
 * Ranks servers for "Best Server Right Now" from live reachability probes:
 * reachable with open VPN ports first, fewest blocked ports, then lowest latency.
 */
data class ServerRank(
    val server: String,
    val latencyMs: Int?,
    val openVPNs: Int,
    val blocked: Int,
    val reachable: Boolean,
) {
    val id: String get() = server

    companion object {
        fun rank(reports: List<Pair<String, ProbeReport?>>): List<ServerRank> =
            reports.map { (server, r) ->
                if (r == null) ServerRank(server, null, 0, 0, false)
                else ServerRank(server, r.bestLatencyMs, r.openVPNCount, r.silent.size, r.anyAnswered)
            }.sortedWith { a, b ->
                if (a.reachable != b.reachable) return@sortedWith if (a.reachable) -1 else 1
                val aHasVPN = a.openVPNs > 0
                val bHasVPN = b.openVPNs > 0
                if (aHasVPN != bHasVPN) return@sortedWith if (aHasVPN) -1 else 1
                if (a.blocked != b.blocked) return@sortedWith a.blocked.compareTo(b.blocked)
                val al = a.latencyMs ?: Int.MAX_VALUE
                val bl = b.latencyMs ?: Int.MAX_VALUE
                if (al != bl) return@sortedWith al.compareTo(bl)
                localizedStandardCompare(a.server, b.server)
            }
    }
}
