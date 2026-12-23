package local.vpnsync.probe

import java.io.IOException
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Proxy
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import local.vpnsync.model.Protection
import local.vpnsync.model.Protection.Resolver
import local.vpnsync.model.Protection.Resolver.Side
import okhttp3.Call
import okhttp3.Callback
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

// How "Am I protected?" finds out (shared/ProtectionCheck.swift): two public services over IPv4 and two over IPv6 say
// which address they see (the first answer counts), and the system says who its DNS servers are and which interface
// leads to them. Nothing is sent but the request itself, without cookies or the app's name. No address is logged.

/** A proxy that programs are told to use; [via] is the one to ask through (null: the HTTP client finds it, or can't). */
data class SystemProxy(val via: Proxy? = null)

/** What the system says about this device's way out. Each platform has its own; all of it may block. */
interface DeviceNet {
    /** Which way packets to this address leave; null when it can't be told. */
    fun side(address: String): Side?
    /** Whether what goes to the internet goes into a VPN's interface. */
    fun tunnelOn(): Boolean = side("1.1.1.1") == Side.inside
    fun proxy(): SystemProxy? = null
    /** The DNS servers the system asks, each on its side; empty when that isn't known. */
    fun resolvers(): List<Resolver> = emptyList()

    /** Knows nothing (tests). */
    object None : DeviceNet {
        override fun side(address: String): Side? = null
    }
}

/** Which way the system sends to an address. (Connecting a UDP socket sends nothing; it only picks the way.) */
object Route {
    /** This device's own address for packets to [address]; null when there is no way there. */
    fun local(address: String): InetAddress? = try {
        DatagramSocket().use { s ->
            s.connect(InetSocketAddress(InetAddress.getByName(address), 53))
            s.localAddress?.takeUnless { it.isAnyLocalAddress }
        }
    } catch (_: Exception) {
        null
    }

    /** [tunnel] says whether an interface is a VPN's. */
    fun side(address: String, tunnel: (NetworkInterface) -> Boolean): Side? {
        val mine = local(address) ?: return null
        if (mine.isLoopbackAddress) return Side.own
        val i = try { NetworkInterface.getByInetAddress(mine) } catch (_: Exception) { null } ?: return null
        return if (i.isLoopback) Side.own else if (tunnel(i)) Side.inside else Side.outside
    }

    /** The names Linux, Android and macOS give a VPN's interface. */
    fun tunnelName(name: String): Boolean = listOf("tun", "tap", "wg", "ppp", "utun", "ipsec").any { name.startsWith(it) }
}

object ProtectionCheck {
    // (by address where there is one, so that it also answers when DNS doesn't)
    val four = listOf("https://1.1.1.1/cdn-cgi/trace", "https://checkip.amazonaws.com")
    val six = listOf("https://[2606:4700:4700::1111]/cdn-cgi/trace", "https://api6.ipify.org")

    // (somewhere in China and somewhere else: a VPN that's told to leave some addresses out leaves out the first most often)
    val elsewhere = listOf("223.5.5.5", "114.114.114.114", "8.8.8.8", "151.101.1.140")

    suspend fun look(net: DeviceNet, ask: suspend (url: String, v6: Boolean, proxy: Proxy?) -> String? = ::ask): Protection.Seen =
        withContext(Dispatchers.IO) {
            val proxy = orElse<SystemProxy?>(null) { net.proxy() }
            val (v4, v6) = coroutineScope {
                val a = async { first(four) { ask(it, false, proxy?.via) } }
                val b = async { first(six) { ask(it, true, proxy?.via) } }
                a.await() to b.await()
            }
            val tunnel = orElse(false) { net.tunnelOn() }
            Protection.Seen(
                v4 = v4, v6 = v6,
                way = if (tunnel) Protection.Way.tunnel else if (proxy != null) Protection.Way.proxy else Protection.Way.open,
                v6Outside = v6 != null && orElse<Side?>(null) { net.side("2606:4700:4700::1111") } == Side.outside,
                resolvers = orElse(emptyList()) { net.resolvers() },
                split = tunnel && orElse(false) { elsewhere.any { net.side(it) == Side.outside } },
            )
        }

    /** What [block] says, or [other] when an odd system makes it fail. Cancellable. */
    private suspend fun <T> orElse(other: T, block: () -> T): T = runInterruptible {
        try { block() } catch (e: InterruptedException) { throw e } catch (_: Throwable) { other }
    }

    /** The first answer of the services asked; the others are cancelled. */
    suspend fun first(urls: List<String>, ask: suspend (String) -> String?): String? = coroutineScope {
        val answers = Channel<String?>(urls.size)
        val jobs = urls.map { u -> launch { answers.send(try { ask(u) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null }) } }
        var found: String? = null
        var left = urls.size
        while (found == null && left > 0) { found = answers.receive(); left -= 1 }
        jobs.forEach { it.cancel() }
        found
    }

    // MARK: which address is seen

    // (no cookies: OkHttp keeps none unless told to)
    private val client by lazy {
        OkHttpClient.Builder().callTimeout(8, TimeUnit.SECONDS).followRedirects(false).followSslRedirects(false).build()
    }

    fun request(url: String): Request =
        Request.Builder().url(url).header("User-Agent", "Mozilla/5.0").header("Accept-Language", "en").build()

    private suspend fun ask(url: String, v6: Boolean, proxy: Proxy?): String? = suspendCancellableCoroutine { done ->
        // (a connection from before the VPN went on or off would give the address from then, or none at all)
        val http = client.newBuilder().connectionPool(ConnectionPool(0, 1, TimeUnit.SECONDS)).apply { if (proxy != null) proxy(proxy) }.build()
        val call = http.newCall(request(url))
        done.invokeOnCancellation { call.cancel() }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) { done.resume(null) }
            override fun onResponse(call: Call, response: Response) {
                done.resume(try {
                    response.use { r ->
                        // (an answer is small; a page from a captive portal isn't read on)
                        val src = r.body.source()
                        if (r.code != 200 || src.request(5000)) null else address(src.readUtf8(), v6)
                    }
                } catch (_: Exception) {
                    null
                })
            }
        })
    }

    /** The address in a service's answer: the whole of it, or its "ip=" line. */
    fun address(text: String, v6: Boolean): String? {
        val lines = text.lines().map { it.trim() }.filter { it.isNotEmpty() }
        val a = lines.firstOrNull { it.startsWith("ip=") }?.drop(3) ?: lines.singleOrNull() ?: return null
        return a.takeIf { if (v6) Protection.isV6(a) else Protection.isV4(a) }
    }
}
