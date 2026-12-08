package local.vpnsync.probe

import java.io.File
import kotlin.test.Test
import kotlinx.coroutines.runBlocking
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort
import local.vpnsync.model.check

/**
 * The handshakes against real servers (a kernel WireGuard peer, OpenVPN with tls-crypt, TLS, SSH) in a container.
 * Only runs with VPNSYNC_PROBE_TEST=1, as multiplatform/scripts/probe-test.sh sets it up.
 */
class LiveProbeTest : ModelTest() {
    private val on = System.getenv("VPNSYNC_PROBE_TEST") == "1"
    private val net = object : PhysicalNetwork { override val name = "Wi-Fi" }
    private fun port(name: String) = System.getenv("VPNSYNC_PROBE_PORTS").split(",").map { it.split("=") }.first { it[0] == name }[1].toInt()
    private fun keys() = ProbeKeys.parse(File(System.getenv("VPNSYNC_PROBE_INFO")).readText())

    @Test fun realServers() {
        if (!on) return
        val k = keys()
        check("the keys were read", listOf(k.tlsCrypt?.size, k.wgServer?.size, k.wgProbe?.size), listOf(256, 32, 32))
        val ports = listOf(
            ServerPort("ssh", "tcp", port("ssh")), ServerPort("openvpn", "udp", port("ovpn_udp")), ServerPort("openvpn", "tcp", port("ovpn_tcp")),
            ServerPort("wireguard", "udp", port("wg")), ServerPort("reality", "tcp", port("tls")),
        )
        val rep = runBlocking { Prober.run("127.0.0.1", ports, k) }
        println(rep.probes.joinToString("\n") { "${it.vpn}/${it.proto}/${it.port}: ${it.result}" })
        check("every port answers", rep.probes.map { it.result.ok }, listOf(true, true, true, true, true))
    }

    @Test fun wrongKeysAreNotAnswered() {
        if (!on) return
        val k = keys()
        val decoy = java.util.Base64.getDecoder().decode(File(System.getenv("VPNSYNC_PROBE_DECOY")).readText().trim())
        val wrongServer = ProbeKeys(wgServer = decoy, wgProbe = k.wgProbe)
        check("WireGuard ignores an initiation with a MAC1 for another key", runBlocking { Prober.probe("127.0.0.1", ServerPort("wireguard", "udp", port("wg")), wrongServer, net, 3.0) }, ProbeResult.NoAnswer)
        val wrongProbe = ProbeKeys(wgServer = k.wgServer, wgProbe = X25519.publicKey(k.wgProbe!!))
        check("and from a peer it doesn't know", runBlocking { Prober.probe("127.0.0.1", ServerPort("wireguard", "udp", port("wg")), wrongProbe, net, 3.0) }, ProbeResult.NoAnswer)
        val wrongTls = ProbeKeys(tlsCrypt = ByteArray(256) { it.toByte() })
        check("OpenVPN ignores a hard reset wrapped with another tls-crypt key", runBlocking { Prober.probe("127.0.0.1", ServerPort("openvpn", "udp", port("ovpn_udp")), wrongTls, net, 3.0) }, ProbeResult.NoAnswer)
    }
}
