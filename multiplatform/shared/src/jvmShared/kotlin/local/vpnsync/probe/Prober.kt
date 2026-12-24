package local.vpnsync.probe

import java.io.Closeable
import java.io.IOException
import java.net.ConnectException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.NoRouteToHostException
import java.net.Socket
import java.net.SocketTimeoutException
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import local.vpnsync.model.ServerPort
import local.vpnsync.tr

/**
 * The network the probes go out on: the Wi-Fi, Ethernet or cellular connection in use (not a VPN's tunnel). The
 * platform gives the real one (on Android a ConnectivityManager network binds the sockets to itself); this
 * default only names what the computer's network interfaces suggest.
 */
interface PhysicalNetwork {
    /** "Wi-Fi", "Ethernet", "cellular" or "this network", in the app's language. */
    val name: String
    fun bind(socket: Socket) {}
    fun bind(socket: DatagramSocket) {}
}

/** What a computer's network interfaces say: the first one that is up, carries traffic and isn't a tunnel. */
object InterfaceNetwork : PhysicalNetwork {
    private val virtual = listOf("tun", "tap", "wg", "ppp", "vpn", "docker", "veth", "br-", "virbr", "vmnet", "vethernet", "vboxnet", "zt", "tailscale", "lo")

    override val name: String get() {
        val names = try {
            NetworkInterface.getNetworkInterfaces().toList().filter { n ->
                n.isUp && !n.isLoopback && !n.isPointToPoint && !n.isVirtual &&
                    n.inetAddresses.toList().any { !it.isLinkLocalAddress && !it.isLoopbackAddress } &&
                    virtual.none { n.name.lowercase().startsWith(it) || n.displayName.lowercase().contains("vethernet") }
            }.map { n -> (n.name + " " + n.displayName).lowercase() to n.name.lowercase() }
        } catch (e: IOException) { emptyList() }
        for ((full, short) in names) {
            return when {
                "wi-fi" in full || "wireless" in full || "wlan" in full || short.startsWith("wl") -> tr("Wi-Fi")
                "ethernet" in full || short.startsWith("eth") || short.startsWith("en") -> tr("Ethernet")
                short.startsWith("ww") || short.startsWith("rmnet") || "cellular" in full || "mobile broadband" in full -> tr("cellular")
                else -> continue
            }
        }
        return tr("this network")
    }
}

object Prober {
    /** Where the probes go out; the Android app sets its own. */
    @Volatile var physicalNetwork: () -> PhysicalNetwork = { InterfaceNetwork }

    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** Probes each port (SSH too) of a server at `host`. `ports` as the server reports them. */
    suspend fun run(host: String, ports: List<ServerPort>, keys: ProbeKeys?, timeout: Double = 4.0): ProbeReport = coroutineScope {
        val net = physicalNetwork()
        // the way in for the apps, hop ranges, and the ports that stay silent aren't probed
        val out = ports.filter { it.vpn != "ssh2" && !it.isRange && !it.silent }
            .map { p ->
                async(Dispatchers.IO) { PortProbe(p.vpn, p.proto, p.port, probe(host, p, keys, net, timeout)) }
            }.awaitAll()
        val order = listOf("ssh", "openvpn", "wireguard", "reality")
        val sorted = out.sortedWith(compareBy({ order.indexOf(it.vpn).let { i -> if (i < 0) 9 else i } }, { it.port }))
        ProbeReport(sorted, network = net.name)
    }

    suspend fun probe(host: String, port: ServerPort, keys: ProbeKeys?, net: PhysicalNetwork, timeout: Double): ProbeResult {
        val p = port
        when {
            p.vpn == "ssh" ->
                return tcp(host, p.port, net, timeout, send = null) { it.size >= 4 && String(it, 0, 4, Charsets.ISO_8859_1) == "SSH-" }
            p.vpn == "openvpn" -> {
                val k = keys?.tlsCrypt ?: run {
                    // without the key only the TCP connection itself can be checked
                    return if (p.proto == "tcp") tcp(host, p.port, net, timeout, send = null, connectOnly = true) { true }
                    else ProbeResult.Failed(tr("no key"))
                }
                if (p.proto == "tcp") {
                    val pkt = OpenVPNProbe.hardReset(k)
                    val framed = byteArrayOf((pkt.size shr 8).toByte(), (pkt.size and 0xff).toByte()) + pkt
                    return tcp(host, p.port, net, timeout, send = framed) { it.size >= 3 }
                }
                return udp(host, p.port, net, timeout, send = { OpenVPNProbe.hardReset(k) }) { it.isNotEmpty() }
            }
            p.vpn == "wireguard" -> {
                val s = keys?.wgServer
                val c = keys?.wgProbe
                if (s == null || c == null || runCatching { WireGuardProbe.initiation(s, c) }.isFailure) return ProbeResult.Failed(tr("no key"))
                // a new one each time: the server ignores an initiation it has seen
                return udp(host, p.port, net, timeout, send = { runCatching { WireGuardProbe.initiation(s, c) }.getOrNull() }) {
                    it.isNotEmpty() && (it[0].toInt() == 2 || it[0].toInt() == 3)
                }
            }
            p.vpn == "reality" ->
                // a handshake record, or an alert: refusing this hello is an answer too
                return tcp(host, p.port, net, timeout, send = TLSProbe.clientHello(keys?.realitySNI ?: "www.microsoft.com")) {
                    it.isNotEmpty() && (it[0].toInt() == 0x16 || it[0].toInt() == 0x15)
                }
            else ->
                // add-ons: TCP ones are checked by connecting; QUIC/UDP ones have no handshake check here
                return if (p.proto == "tcp") tcp(host, p.port, net, timeout, send = null, connectOnly = true) { true }
                else ProbeResult.Failed(tr("no check for this VPN"))
        }
    }

    // MARK: transport

    /**
     * Runs blocking socket code off the caller's thread, and closes the socket when the caller is cancelled
     * (which is what ends a read that is waiting).
     */
    private suspend fun <T> blocking(socket: Closeable, block: () -> T): T = suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { runCatching { socket.close() } }
        ioScope.launch {
            try { cont.resume(block()) } catch (e: Throwable) { cont.resumeWithException(e) } finally { runCatching { socket.close() } }
        }
    }

    private fun failure(e: Exception): ProbeResult {
        val m = (e.message ?: "").lowercase()
        return when {
            e is ConnectException && "refused" in m -> ProbeResult.Refused
            "network is unreachable" in m || "network is down" in m || "unreachable network" in m -> ProbeResult.Failed(tr("no network"))
            e is NoRouteToHostException || e is SocketTimeoutException -> ProbeResult.NoAnswer
            else -> ProbeResult.NoAnswer
        }
    }

    private fun ms(start: Long) = ((System.nanoTime() - start) / 1_000_000).toInt()

    private fun remaining(deadline: Long): Int = ((deadline - System.nanoTime()) / 1_000_000).coerceAtLeast(0).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()

    private suspend fun tcp(host: String, port: Int, net: PhysicalNetwork, timeout: Double, send: ByteArray?,
                            connectOnly: Boolean = false, accept: (ByteArray) -> Boolean): ProbeResult {
        if (port !in 1..65535) return ProbeResult.Failed("port")
        val socket = Socket()
        return blocking(socket) {
            val start = System.nanoTime()
            val deadline = start + (timeout * 1e9).toLong()
            try {
                net.bind(socket)
                socket.tcpNoDelay = true
                socket.connect(InetSocketAddress(host, port), maxOf(1, remaining(deadline)))
                if (connectOnly) return@blocking ProbeResult.Answered(ms(start))
                try {
                    if (send != null) socket.getOutputStream().apply { write(send); flush() }
                } catch (e: IOException) {
                    return@blocking ProbeResult.Failed(e.localizedMessage ?: e.toString())
                }
                var buf = ByteArray(0)
                val chunk = ByteArray(4096)
                val input = socket.getInputStream()
                while (true) {
                    val left = remaining(deadline)
                    if (left <= 0) return@blocking ProbeResult.NoAnswer
                    socket.soTimeout = left
                    val n = try { input.read(chunk) } catch (e: IOException) { return@blocking ProbeResult.NoAnswer }
                    if (n < 0) return@blocking ProbeResult.NoAnswer
                    if (n == 0) continue
                    buf += chunk.copyOf(n)
                    if (accept(buf)) return@blocking ProbeResult.Answered(ms(start))
                    if (buf.size >= 4096) return@blocking ProbeResult.NoAnswer
                }
                @Suppress("UNREACHABLE_CODE") ProbeResult.NoAnswer
            } catch (e: IOException) {
                failure(e)
            } catch (e: RuntimeException) {
                ProbeResult.NoAnswer            // (a name that doesn't resolve, a port the system refuses)
            }
        }
    }

    /** Sent again after 1 and 2 seconds: one lost packet isn't a blocked port. */
    private suspend fun udp(host: String, port: Int, net: PhysicalNetwork, timeout: Double, send: () -> ByteArray?,
                            accept: (ByteArray) -> Boolean): ProbeResult {
        if (port !in 1..65535) return ProbeResult.Failed("port")
        val socket = DatagramSocket(null)
        return blocking(socket) {
            var start = System.nanoTime()
            val deadline = start + (timeout * 1e9).toLong()
            val sendAt = listOf(0.0, 1.0, 2.0).map { start + (it * 1e9).toLong() }.filter { it < deadline || it == start }
            try {
                net.bind(socket)
                socket.connect(InetAddress.getByName(host), port)
                val chunk = ByteArray(4096)
                var next = 0
                while (true) {
                    if (next < sendAt.size && System.nanoTime() >= sendAt[next]) {
                        if (next > 0) start = System.nanoTime()
                        next++
                        val data = send()
                        if (data != null) {
                            try { socket.send(DatagramPacket(data, data.size)) }
                            catch (e: IOException) { return@blocking failure(e).let { r -> if (r is ProbeResult.Failed) r else ProbeResult.Failed(e.localizedMessage ?: e.toString()) } }
                        }
                        continue
                    }
                    val until = if (next < sendAt.size) minOf(sendAt[next], deadline) else deadline
                    val wait = remaining(until)
                    if (wait <= 0) {
                        if (System.nanoTime() >= deadline) return@blocking ProbeResult.NoAnswer
                        continue
                    }
                    socket.soTimeout = wait
                    val packet = DatagramPacket(chunk, chunk.size)
                    try { socket.receive(packet) } catch (e: SocketTimeoutException) { continue } catch (e: IOException) { return@blocking ProbeResult.NoAnswer }
                    if (packet.length == 0) continue
                    return@blocking if (accept(chunk.copyOf(packet.length))) ProbeResult.Answered(ms(start)) else ProbeResult.NoAnswer
                }
                @Suppress("UNREACHABLE_CODE") ProbeResult.NoAnswer
            } catch (e: IOException) {
                failure(e)
            } catch (e: RuntimeException) {
                ProbeResult.NoAnswer
            }
        }
    }
}
