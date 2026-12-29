package local.vpnsync.probe

import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.ServerSocket
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import local.vpnsync.model.ModelTest
import local.vpnsync.model.ServerPort
import local.vpnsync.model.check

/** The probes against servers on this machine: each VPN's answer and silence, the timeouts, cancelling. */
class ProberTest : ModelTest() {
    private val net = object : PhysicalNetwork { override val name = "Wi-Fi" }
    private val serverPrivate = bytes(32) { it + 1 }
    private val serverPublic = X25519.publicKey(serverPrivate)
    private val keys = ProbeKeys(tlsCrypt = bytes(256) { it }, wgServer = serverPublic, wgProbe = bytes(32) { 0x40 + it }, realitySNI = "example.com")

    private fun probe(port: ServerPort, k: ProbeKeys? = keys, timeout: Double = 4.0) =
        runBlocking { Prober.probe("127.0.0.1", port, k, net, timeout) }

    /** A TCP server on a free port that handles one connection with `handle`. */
    private fun tcpServer(handle: (java.net.Socket) -> Unit): Pair<ServerSocket, Int> {
        val s = ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1"))
        thread(isDaemon = true) { try { s.accept().use(handle) } catch (e: Exception) {} }
        return s to s.localPort
    }

    private fun udpServer(reply: (ByteArray) -> ByteArray?): Pair<DatagramSocket, Int> {
        val s = DatagramSocket(0, java.net.InetAddress.getByName("127.0.0.1"))
        thread(isDaemon = true) {
            try {
                while (true) {
                    val p = DatagramPacket(ByteArray(2048), 2048); s.receive(p)
                    reply(p.data.copyOf(p.length))?.let { s.send(DatagramPacket(it, it.size, p.socketAddress)) }
                }
            } catch (e: Exception) {}
        }
        return s to s.localPort
    }

    private fun freeTcpPort() = ServerSocket(0).use { it.localPort }

    @Test fun sshBanner() {
        val (s, port) = tcpServer { it.getOutputStream().apply { write("SSH-2.0-OpenSSH_9.6\r\n".toByteArray()); flush() }; Thread.sleep(200) }
        val r = probe(ServerPort("ssh", "tcp", port)); s.close()
        check("a banner answers", r.ok, true)
        val (s2, port2) = tcpServer { it.getOutputStream().apply { write("HTTP/1.1 400 Bad\r\n".toByteArray()); flush() }; Thread.sleep(200) }
        check("anything else doesn't", probe(ServerPort("ssh", "tcp", port2)), ProbeResult.NoAnswer); s2.close()
    }

    @Test fun refusedAndNoKey() {
        val port = freeTcpPort()
        check("a closed port refuses", probe(ServerPort("ssh", "tcp", port)), ProbeResult.Refused)
        check("without the tls-crypt key a TCP OpenVPN port is only connected to", probe(ServerPort("openvpn", "tcp", port), null), ProbeResult.Refused)
        check("a UDP one can't be checked", probe(ServerPort("openvpn", "udp", 1194), null), ProbeResult.Failed("no key"))
        check("WireGuard needs both keys", probe(ServerPort("wireguard", "udp", 51820), ProbeKeys(wgServer = serverPublic)), ProbeResult.Failed("no key"))
        check("and valid ones", probe(ServerPort("wireguard", "udp", 51820), ProbeKeys(wgServer = ByteArray(5), wgProbe = ByteArray(32))), ProbeResult.Failed("no key"))
        check("add-ons over UDP have no check", probe(ServerPort("hysteria2", "udp", 8443)), ProbeResult.Failed("no check for this VPN"))
        check("a bad port", probe(ServerPort("ssh", "tcp", 70000)), ProbeResult.Failed("port"))
    }

    @Test fun addOnsAreConnectedTo() {
        val (s, port) = tcpServer { Thread.sleep(300) }
        check("a TCP add-on answers when it accepts", probe(ServerPort("shadowsocks", "tcp", port)).ok, true); s.close()
    }

    @Test fun openVPNOverTcpGetsTheFramedHardReset() {
        var got = ByteArray(0)
        val (s, port) = tcpServer { c ->
            val buf = ByteArray(2 + 54); var n = 0
            while (n < buf.size) { val r = c.getInputStream().read(buf, n, buf.size - n); if (r < 0) break; n += r }
            got = buf.copyOf(n)
            c.getOutputStream().apply { write(byteArrayOf(0, 14, 0x40, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13)); flush() }
            Thread.sleep(200)
        }
        val r = probe(ServerPort("openvpn", "tcp", port)); s.close()
        check("three bytes or more answer", r.ok, true)
        check("two length bytes, then the 54-byte packet with opcode 7", listOf(got.size, got[0].toInt(), got[1].toInt(), got[2].toInt()), listOf(56, 0, 54, 7 shl 3))
    }

    @Test fun openVPNOverUdp() {
        val (s, port) = udpServer { if (it.size == 54 && it[0].toInt() == 7 shl 3) byteArrayOf(0x40, 1, 2) else null }
        check("any reply answers", probe(ServerPort("openvpn", "udp", port)).ok, true); s.close()
        val (s2, port2) = udpServer { null }
        val t = System.nanoTime()
        check("silence is no answer", probe(ServerPort("openvpn", "udp", port2), timeout = 1.5), ProbeResult.NoAnswer); s2.close()
        assertTrue((System.nanoTime() - t) / 1_000_000 in 1400..2500, "after the timeout")
    }

    @Test fun reality() {
        var hello = ByteArray(0)
        val (s, port) = tcpServer { c ->
            val buf = ByteArray(4096); val n = c.getInputStream().read(buf); hello = buf.copyOf(n)
            c.getOutputStream().apply { write(byteArrayOf(0x16, 3, 3, 0, 4, 2, 0, 0, 0)); flush() }; Thread.sleep(200)
        }
        check("a handshake record answers", probe(ServerPort("reality", "tcp", port)).ok, true); s.close()
        check("the hello names the site", String(hello, Charsets.ISO_8859_1).contains("example.com"), true)
        val (s2, port2) = tcpServer { c -> c.getInputStream().read(ByteArray(4096)); c.getOutputStream().apply { write(byteArrayOf(0x15, 3, 3, 0, 2, 2, 40)); flush() }; Thread.sleep(200) }
        check("an alert does too", probe(ServerPort("reality", "tcp", port2)).ok, true); s2.close()
        val (s3, port3) = tcpServer { c -> c.getInputStream().read(ByteArray(4096)); c.getOutputStream().apply { write("HTTP/1.1 400\r\n".toByteArray()); flush() }; Thread.sleep(200) }
        check("plain text doesn't", probe(ServerPort("reality", "tcp", port3)), ProbeResult.NoAnswer); s3.close()
        val (s4, port4) = tcpServer { c -> c.getInputStream().read(ByteArray(4096)) }
        check("a server that hangs up doesn't", probe(ServerPort("reality", "tcp", port4)), ProbeResult.NoAnswer); s4.close()
    }

    @Test fun wireGuardServerThatAnswers() {
        var seen = 0
        val (s, port) = udpServer { msg ->
            seen++
            val mac1 = BLAKE2s.hash(msg.copyOf(116), key = BLAKE2s.hash("mac1----".toByteArray() + serverPublic), outLen = 16)
            if (msg.size == 148 && msg[0].toInt() == 1 && mac1.contentEquals(msg.copyOfRange(116, 132))) byteArrayOf(2, 0, 0, 0, 9, 9, 9, 9) else null
        }
        val r = probe(ServerPort("wireguard", "udp", port)); s.close()
        check("a handshake response (type 2) answers", r.ok, true)
        check("after one initiation", seen, 1)
        val (s2, port2) = udpServer { byteArrayOf(3, 0, 0, 0) }
        check("so does a cookie reply (type 3)", probe(ServerPort("wireguard", "udp", port2)).ok, true); s2.close()
        val (s3, port3) = udpServer { byteArrayOf(4, 0, 0, 0) }
        check("a data packet doesn't", probe(ServerPort("wireguard", "udp", port3)), ProbeResult.NoAnswer); s3.close()
    }

    @Test fun silenceIsSentAgainAfterOneAndTwoSeconds() {
        val times = mutableListOf<Long>(); val inits = mutableListOf<ByteArray>()
        val t0 = System.nanoTime()
        val (s, port) = udpServer { times += (System.nanoTime() - t0) / 1_000_000; inits += it; null }
        val r = probe(ServerPort("wireguard", "udp", port), timeout = 3.0); s.close()
        check("no answer", r, ProbeResult.NoAnswer)
        check("three sends", times.size, 3)
        assertTrue(times[1] in 900..1400 && times[2] in 1900..2500, "at 0, 1 and 2 seconds: $times")
        check("each a new initiation", inits.map { hex(it) }.toSet().size, 3)
    }

    @Test fun aLateAnswerKeepsItsOwnTimeFromTheLastSend() {
        var n = 0
        val (s, port) = udpServer { if (++n == 2) byteArrayOf(2, 0, 0, 0) else null }
        val r = probe(ServerPort("wireguard", "udp", port), timeout = 4.0); s.close()
        assertTrue(r is ProbeResult.Answered && r.ms < 500, "the time is counted from the send it answers: $r")
    }

    @Test fun portUnreachableOverUdpIsNoAnswer() {
        val port = DatagramSocket(0).use { it.localPort }
        check("nothing listens", probe(ServerPort("wireguard", "udp", port)), ProbeResult.NoAnswer)
    }

    @Test fun tcpTimeout() {
        val (s, port) = tcpServer { Thread.sleep(3000) }
        val t = System.nanoTime()
        check("a server that accepts and says nothing", probe(ServerPort("ssh", "tcp", port), timeout = 1.0), ProbeResult.NoAnswer); s.close()
        assertTrue((System.nanoTime() - t) / 1_000_000 in 900..1800, "waits the timeout")
    }

    @Test fun cancellingStopsTheProbe() = runBlocking {
        val (s, port) = tcpServer { Thread.sleep(5000) }
        val t = System.nanoTime()
        val job = async(start = CoroutineStart.UNDISPATCHED) { Prober.probe("127.0.0.1", ServerPort("ssh", "tcp", port), keys, net, 30.0) }
        delay(300)
        job.cancelAndJoin()
        s.close()
        assertTrue(job.isCancelled && (System.nanoTime() - t) / 1_000_000 < 3000, "cancelled at once")
    }

    @Test fun runProbesEveryPortAndSortsThem() {
        val (ssh, sshPort) = tcpServer { it.getOutputStream().apply { write("SSH-2.0-x\r\n".toByteArray()); flush() }; Thread.sleep(300) }
        val (wg, wgPort) = udpServer { byteArrayOf(2, 0, 0, 0) }
        val closed = freeTcpPort()
        val ports = listOf(ServerPort("reality", "tcp", closed), ServerPort("wireguard", "udp", wgPort), ServerPort("ssh2", "tcp", 2222),
            ServerPort("openvpn", "udp", 1194, 1200), ServerPort("ssh", "tcp", sshPort), ServerPort("openvpn", "tcp", closed), ServerPort("hysteria2", "udp", 1))
        Prober.physicalNetwork = { net }
        val rep = runBlocking { Prober.run("127.0.0.1", ports, keys) }
        ssh.close(); wg.close()
        check("ssh first, then the VPNs in order, add-ons last; ssh2 and ranges left out", rep.probes.map { "${it.vpn}/${it.port == closed}" },
            listOf("ssh/false", "openvpn/true", "wireguard/false", "reality/true", "hysteria2/false"))
        check("the verdicts", rep.probes.map { it.result::class.simpleName }, listOf("Answered", "Refused", "Answered", "Refused", "Failed"))
        check("and the network's name", rep.network, "Wi-Fi")
        check("the ports that were refused are silent while others answered", rep.silent.map { it.vpn }, listOf("openvpn", "reality"))
    }

    @Test fun pocketIDsPort80IsntProbed() {
        // something listens there only while its certificate is checked; the port stays in the list for the firewalls
        val ports = ServerPort.parse("PORT\tpocketid\ttcp\t8449\nPORT\tpocketid\ttcp\t80\n")
        check("both are ports", ports.map { it.port }, listOf(8449, 80))
        Prober.physicalNetwork = { net }
        val rep = runBlocking { Prober.run("127.0.0.1", ports, keys, 1.0) }
        check("only its own port is probed", rep.probes.map { "${it.vpn} ${it.port}" }, listOf("pocketid 8449"))
    }

    @Test fun interfaceNetworkNamesSomething() {
        assertTrue(InterfaceNetwork.name.isNotEmpty())
    }
}
